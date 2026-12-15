#!/usr/bin/env bash
set -euo pipefail

release_sha="${1:-}"
if [[ ! "$release_sha" =~ ^[0-9a-f]{40}$ ]]; then
  echo "Pass a full lowercase commit SHA." >&2
  exit 2
fi

exec 9>/run/lock/koottu-deploy.lock
flock -w 30 9

deploy_env=/etc/koottu/deploy.env
compose_file=/home/ubuntu/koottu/infra/compose.field.yml
aws_bin=$(command -v aws || true)
if [[ -z "$aws_bin" && -x /snap/bin/aws ]]; then aws_bin=/snap/bin/aws; fi
if [[ -z "$aws_bin" ]]; then echo "AWS CLI is required." >&2; exit 1; fi
account=$("$aws_bin" sts get-caller-identity --region ap-south-1 --query Account --output text)
registry="$account.dkr.ecr.ap-south-1.amazonaws.com"
image="$registry/koottu-field:$release_sha"

if [[ $(grep -c '^RELEASE_TAG=' "$deploy_env") != 1 ]]; then
  echo "Expected one RELEASE_TAG in $deploy_env." >&2
  exit 1
fi

export RELEASE_TAG="$release_sha"
compose=(docker compose --env-file "$deploy_env" -f "$compose_file")
"${compose[@]}" config --quiet

docker_config=$(mktemp -d)
trap 'rm -f -- "$docker_config/config.json"; rmdir -- "$docker_config" || true' EXIT
"$aws_bin" ecr get-login-password --region ap-south-1 |
  docker --config "$docker_config" login --username AWS --password-stdin "$registry"
docker --config "$docker_config" pull "$image"
docker image tag "$image" "koottu-field:$release_sha"

"${compose[@]}" run --rm --no-deps --pull never migrate
"${compose[@]}" up -d --no-deps --no-build --pull never --wait --wait-timeout 240 api worker https

# Verify all configured addresses, including the previous app's API.
site_addresses=$("${compose[@]}" exec -T https printenv KOOTTU_HOST)
IFS=, read -ra addresses <<< "$site_addresses"
[[ ${#addresses[@]} -gt 0 ]]
for host in "${addresses[@]}"; do
  host=${host# }
  [[ "$host" =~ ^[[:alnum:]][[:alnum:].-]+[[:alnum:]]$ ]]
  ready_status=$(curl -fsS --retry 8 --retry-delay 5 --max-time 10 \
    --output /dev/null --write-out '%{http_code}' "https://$host/ready")
  if [[ "$ready_status" != 200 ]]; then
    echo "Readiness for $host returned HTTP $ready_status." >&2
    exit 1
  fi
done

sed -i "s/^RELEASE_TAG=.*/RELEASE_TAG=$release_sha/" "$deploy_env"
printf 'Koottu staging ready at %s\n' "$release_sha"
