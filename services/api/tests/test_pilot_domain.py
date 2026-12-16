from pathlib import Path

import pytest

from scripts import activate_pilot_domain as pilot


def original():
    return (
        f"KOOTTU_HOST={pilot.PREVIOUS}\nRELEASE_TAG=same\n",
        f"KOOTTU_ENV=staging\nBUYER_PORTAL_BASE_URL=https://{pilot.PREVIOUS}\n"
        f"ALLOWED_ORIGINS=https://{pilot.PREVIOUS}\nMY_OTHER_SETTING=preserved\n",
        f"      KOOTTU_HOST: {pilot.HOST_TEMPLATE}\n",
    )


def test_both_names_must_resolve_to_the_same_instance(monkeypatch):
    answers = {pilot.PRIMARY: ["192.0.2.5"], pilot.PREVIOUS: ["192.0.2.5"]}
    monkeypatch.setattr(pilot.socket, "gethostbyname_ex", lambda h: (h, [], answers[h]))
    assert pilot.pilot_address() == "192.0.2.5"
    answers[pilot.PRIMARY] = ["192.0.2.6"]
    with pytest.raises(RuntimeError):
        pilot.pilot_address()


def test_pilot_update_is_repeatable_and_matches_compose():
    deploy, runtime, compose = pilot.plan(*original())
    assert pilot.plan(deploy, runtime, compose) == (deploy, runtime, compose)
    assert pilot.setting(deploy, "KOOTTU_HOST") == pilot.PRIMARY
    assert pilot.setting(deploy, "KOOTTU_LEGACY_HOST") == pilot.PREVIOUS
    assert pilot.setting(deploy, "RELEASE_TAG") == "same"
    assert pilot.setting(runtime, "MY_OTHER_SETTING") == "preserved"
    assert pilot.setting(runtime, "BUYER_PORTAL_BASE_URL") == f"https://{pilot.PRIMARY}"
    assert pilot.setting(runtime, "ALLOWED_ORIGINS") == (
        f"https://{pilot.PRIMARY},https://{pilot.PREVIOUS}"
    )
    assert compose.strip() in Path("infra/compose.field.yml").read_text()


@pytest.mark.parametrize("index,old,new", [
    (0, pilot.PREVIOUS, "another.example"),
    (0, "RELEASE_TAG", "KOOTTU_HOST"),
    (1, "staging\n", "production\n"),
    (1, "ALLOWED_ORIGINS=", "ALLOWED_ORIGINS=https://other.example,"),
    (2, "KOOTTU_HOST:", "SITE_NAME:"),
])
def test_pilot_refuses_unexpected_deployments(index, old, new):
    before = list(original())
    before[index] = before[index].replace(old, new)
    with pytest.raises(RuntimeError):
        pilot.plan(*before)


@pytest.mark.parametrize("failure", ["tls", "links", None])
def test_warm_up_https_before_new_links_and_roll_back_on_failure(tmp_path, monkeypatch, failure):
    files = tuple(tmp_path / f for f in ("deploy.env", "staging.env", "compose.yml"))
    before = original()
    after = pilot.plan(*before)
    for path, value in zip(files, before):
        path.write_text(value)
    calls = []

    def verify(host, app_links=True, **kwargs):
        calls.append((host, app_links))
        if host == pilot.PRIMARY and failure == ("links" if app_links else "tls"):
            raise RuntimeError("test failure")

    monkeypatch.setattr(pilot, "DEPLOY", files[0])
    monkeypatch.setattr(pilot, "verify", verify)
    monkeypatch.setattr(pilot, "replace_file", Path.write_text)
    monkeypatch.setattr(pilot, "compose", lambda *args: calls.append(args))
    monkeypatch.setattr(pilot, "up", lambda *args: calls.append(args))
    if failure:
        with pytest.raises(RuntimeError, match="test failure"):
            pilot.apply_changes(files, before, after)
        assert calls[-2:] == [("api", "worker", "https"), (pilot.PREVIOUS, True)]
        assert tuple(p.read_text() for p in files) == before
    else:
        pilot.apply_changes(files, before, after)
        assert tuple(p.read_text() for p in files) == after
        assert calls[-2:] == [(pilot.PRIMARY, True), (pilot.PREVIOUS, True)]
    assert calls[1:4] == [("https",), (pilot.PREVIOUS, True), (pilot.PRIMARY, False)]
    assert (("api", "worker") in calls) == (failure != "tls")


def test_resume_interrupted_switch_without_overwriting_backup(monkeypatch):
    calls = []
    monkeypatch.setattr(pilot, "compose", lambda *args: calls.append(args))
    monkeypatch.setattr(pilot, "verify", lambda host, **kwargs: calls.append(host))
    monkeypatch.setattr(pilot, "up", lambda *args: calls.append(args))
    target = pilot.plan(*original())
    pilot.apply_changes((), target, target)
    assert calls == [
        ("config", "--quiet"), ("https",), pilot.PREVIOUS, pilot.PRIMARY,
        ("api", "worker"), pilot.PRIMARY, pilot.PREVIOUS,
    ]


def test_android_verification_requires_direct_json_and_correct_relation(monkeypatch):
    entry = {
        "target": {"namespace": "android_app", "package_name": "in.koottu.koottu",
                   "sha256_cert_fingerprints": [pilot.CERT]},
        "relation": ["delegate_permission/common.handle_all_urls"],
    }
    assert pilot.associated([entry])
    assert not pilot.associated([{**entry, "relation": []}])
    assert not pilot.associated([{**entry, "target": {**entry["target"], "namespace": "web"}}])
    for status in (b"302\napplication/json", b"200\ntext/html"):
        monkeypatch.setattr(pilot.subprocess, "check_output", lambda *a, **kw: b"[]\n" + status)
        with pytest.raises(ValueError):
            pilot.fetch(pilot.PRIMARY, "/.well-known/assetlinks.json")
