# Building & Testing on Windows (Connect IQ SDK 9.2.0)

## Prerequisites
- Garmin Connect IQ SDK `9.2.0` installed under `%APPDATA%\Garmin\ConnectIQ\Sdks\`
- Developer signing key at `C:\Users\daves\developer_key`
- Node.js (for `tools/check_4x4.js`) and Python 3 + Pillow (only if regenerating `resources/fonts/icons24.*`)

## 1. Run Static Audit
```powershell
Set-Location C:\Garmin_HRM_4x4
node .\tools\check_4x4.js
```

## 2. Run Forerunner 965 Simulator Unit Tests
```powershell
Set-Location C:\Garmin_HRM_4x4
$sdkBin = (Get-ChildItem "$env:APPDATA\Garmin\ConnectIQ\Sdks\connectiq-sdk-win-9.2.0*\bin" | Select-Object -First 1).FullName
& "$sdkBin\monkeyc.bat" -f .\monkey-tests.jungle -d fr965 -o .\bin\Garmin_HRM_4x4_tests.prg -y C:\Users\daves\developer_key --unit-test -w
try {
    Start-Process "$sdkBin\simulator.exe" | Out-Null
    Start-Sleep -Seconds 3
    & "$sdkBin\monkeydo.bat" .\bin\Garmin_HRM_4x4_tests.prg fr965 /t
} finally {
    Get-Process -Name simulator -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
}
```

## 3. Compile Optimized Release `.prg`
```powershell
Set-Location C:\Garmin_HRM_4x4
$sdkBin = (Get-ChildItem "$env:APPDATA\Garmin\ConnectIQ\Sdks\connectiq-sdk-win-9.2.0*\bin" | Select-Object -First 1).FullName
New-Item -ItemType Directory -Force -Path .\bin | Out-Null
& "$sdkBin\monkeyc.bat" -f .\monkey.jungle -d fr965 -o .\bin\Garmin_HRM_4x4.prg -y C:\Users\daves\developer_key -r -O 2p -w
Copy-Item .\bin\Garmin_HRM_4x4.prg .\source\Garmin_HRM_4x4.prg -Force
node .\tools\check_4x4.js
Get-FileHash .\bin\Garmin_HRM_4x4.prg, .\source\Garmin_HRM_4x4.prg -Algorithm SHA256
```

## 4. Deploy to Forerunner 965
Connect the watch via USB and copy `bin\Garmin_HRM_4x4.prg` into `GARMIN\Apps\`.
