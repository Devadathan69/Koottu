param([int]$Port=8031)
$ErrorActionPreference='Stop'
$projectRoot=(Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Push-Location $projectRoot
try {
    $pythonBin=if(Test-Path '.venv/Scripts/python.exe'){(Resolve-Path '.venv/Scripts/python.exe').Path}else{(Get-Command python -ErrorAction Stop).Source}
    if(-not (Test-Path 'apps/koottu_flutter/build/developer-web/index.html')){
        Push-Location apps/koottu_flutter
        try {
            flutter pub get
            if($LASTEXITCODE -ne 0){throw 'Flutter package resolution failed.'}
            & $pythonBin (Join-Path $projectRoot 'scripts/prepare_drift.py')
            if($LASTEXITCODE -ne 0){throw 'Drift web assets could not be prepared.'}
            flutter build web --output=build/developer-web --dart-define=KOOTTU_DEVELOPER_DEMO=true --release --no-web-resources-cdn
            if($LASTEXITCODE -ne 0){throw 'Flutter web build failed.'}
        } finally { Pop-Location }
    }
    & $pythonBin scripts/demo.py --port $Port
    exit $LASTEXITCODE
} finally { Pop-Location }

