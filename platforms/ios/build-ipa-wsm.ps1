<#
.SYNOPSIS
    通过本机 WSM（Windows Subsystem for macOS）自动归档、签名并导出真机 Wooc.ipa。

.DESCRIPTION
    从 Windows 一键驱动本机 WSM 中的 macOS/Xcode 完成 iOS 真机（arm64）构建与手动签名：
    1. 检查 WSM 环境及仓库外签名目录（默认 %LOCALAPPDATA%\wooc\ios-signing\Wooc-iOS-Signing）。
       签名目录需包含：*.p12、p12.txt（仅含 .p12 导入密码）、Wooc.mobileprovision、
       WoocKeyboard.mobileprovision 与 ExportOptions.plist。
    2. 若 wsm-default 未运行，自动以 --headless 模式启动并在结束后自动关机（可用 -KeepVmRunning 保留运行）。
    3. 在 WSM 桌面用户会话（launchctl asuser 501）内创建临时钥匙串导入证书、安装描述文件，
       按描述文件元数据仅修改临时副本的 Bundle ID / Team / Profile，不改动工作区工程文件。
    4. 若 WSM 内 iPhoneOS SDK 低于 27.1，自动附加 WOOC_SDK_BELOW_27_1 跳过 iOS 27.1 的 reservedRegions API；
       若 SDK >= 27.1，则自动编入完整的 iPhone Duo 折叠区与摄像头遮挡避让逻辑。
    5. 执行 xcodebuild archive、xcodebuild -exportArchive 和 codesign --verify --deep --strict，
       将 Wooc.ipa 拉回 Windows 并输出 SHA-256，同时自动删除 WSM 中的临时钥匙串与私钥文件。

.PARAMETER SigningDir
    工作区外的签名目录路径。默认：%LOCALAPPDATA%\wooc\ios-signing\Wooc-iOS-Signing

.PARAMETER OutputIpa
    导出的 .ipa 输出路径。默认：<仓库根目录>\dist\ios\Wooc.ipa

.PARAMETER Configuration
    Xcode 构建配置（Release 或 Debug）。默认：Release

.PARAMETER KeepVmRunning
    构建结束后保持 wsm-default 运行，不自动关机（仅对本脚本启动的 VM 生效）。

.EXAMPLE
    ./platforms/ios/build-ipa-wsm.ps1
    使用默认签名目录构建 Release 版真机 IPA 并输出到 dist/ios/Wooc.ipa。

.EXAMPLE
    ./platforms/ios/build-ipa-wsm.ps1 -SigningDir "D:\private\Wooc-iOS-Signing" -OutputIpa "dist\ios\Wooc-dev.ipa" -KeepVmRunning
    指定自定义签名目录与输出路径，构建完成后保持 WSM 虚拟机运行。
#>
param(
    [string]$SigningDir = (Join-Path $env:LOCALAPPDATA "wooc\ios-signing\Wooc-iOS-Signing"),
    [string]$OutputIpa = "",
    [string]$Configuration = "Release",
    [switch]$KeepVmRunning
)

$ErrorActionPreference = "Stop"

$iosDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$repoRoot = (Resolve-Path (Join-Path $iosDir "..\..")).Path
if ([string]::IsNullOrWhiteSpace($OutputIpa)) {
    $OutputIpa = Join-Path $repoRoot "dist\ios\Wooc.ipa"
}

$wsmRoot = Join-Path $env:LOCALAPPDATA "Programs\WSM"
$reimsCtl = Join-Path $wsmRoot "cache\cargo\bin\reims-ctl.exe"
$sshKey = Join-Path $wsmRoot "runtime\config\guest\id_ed25519"

if (-not (Test-Path $reimsCtl)) { throw "WSM reims-ctl not found at $reimsCtl" }
if (-not (Test-Path $sshKey)) { throw "WSM guest SSH key not found at $sshKey" }
if (-not (Test-Path $SigningDir)) { throw "Signing directory not found at $SigningDir" }

$p12 = Get-ChildItem -Path $SigningDir -Filter "*.p12" | Select-Object -First 1
$p12PassFile = Join-Path $SigningDir "p12.txt"
$appProfile = Join-Path $SigningDir "Wooc.mobileprovision"
$kbProfile = Join-Path $SigningDir "WoocKeyboard.mobileprovision"
$exportPlist = Join-Path $SigningDir "ExportOptions.plist"

foreach ($f in @($p12.FullName, $p12PassFile, $appProfile, $kbProfile, $exportPlist)) {
    if (-not $f -or -not (Test-Path $f)) { throw "Missing required signing file in ${SigningDir}: $f" }
}

$env:REIMS_CTL_CONFIG_DIR = Join-Path $wsmRoot "runtime\config\reims-ctl"
$env:REIMS_CTL_DATA_DIR = Join-Path $wsmRoot "runtime\reims-ctl"

$sshOpts = @("-i", $sshKey, "-p", "2222", "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=NUL", "-o", "LogLevel=ERROR", "-o", "ConnectTimeout=5", "-o", "BatchMode=yes")
$scpOpts = @("-i", $sshKey, "-P", "2222", "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=NUL", "-o", "LogLevel=ERROR", "-o", "BatchMode=yes")

$startedHere = $false
$vmList = & $reimsCtl list 2>&1 | Out-String
if ($vmList -notmatch "wsm-default\s+running") {
    Write-Host "Starting WSM VM (headless)..."
    & $reimsCtl start wsm-default --headless
    if ($LASTEXITCODE -ne 0) { throw "Failed to start wsm-default" }
    $startedHere = $true
}

try {
    $ready = $false
    for ($i = 0; $i -lt 45; $i++) {
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        $probe = & ssh @sshOpts wsm@127.0.0.1 "echo READY" 2>$null
        $code = $LASTEXITCODE
        $ErrorActionPreference = $prevEap
        if ($code -eq 0 -and $probe -match "READY") { $ready = $true; break }
        Start-Sleep -Seconds 2
    }
    if (-not $ready) { throw "Timed out waiting for WSM SSH on 127.0.0.1:2222" }

    & ssh @sshOpts wsm@127.0.0.1 "rm -rf /tmp/wooc-ipa-build /tmp/Wooc.ipa && mkdir -p /tmp/wooc-ipa-build/signing && chmod 700 /tmp/wooc-ipa-build /tmp/wooc-ipa-build/signing"
    if ($LASTEXITCODE -ne 0) { throw "Failed to prepare remote staging directory" }

    & scp @scpOpts -r $iosDir "wsm@127.0.0.1:/tmp/wooc-ipa-build/ios"
    if ($LASTEXITCODE -ne 0) { throw "Failed to copy platforms/ios to WSM" }

    & scp @scpOpts $p12.FullName $p12PassFile $appProfile $kbProfile $exportPlist "wsm@127.0.0.1:/tmp/wooc-ipa-build/signing/"
    if ($LASTEXITCODE -ne 0) { throw "Failed to copy signing files to WSM" }

    $p12Name = $p12.Name
    $remoteScript = @"
#!/bin/bash
set -euo pipefail
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
WORK=/tmp/wooc-ipa-build
SIGN="`$WORK/signing"
KC="`$WORK/signing.keychain-db"
KC_PASS="`$(openssl rand -base64 24)"
ORIG_KEYCHAINS=()
while IFS= read -r line; do
  kc_path="`$(echo "`$line" | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//')"
  [ -n "`$kc_path" ] && ORIG_KEYCHAINS+=("`$kc_path")
done < <(security list-keychains -d user)

cleanup() {
  if [ `${#ORIG_KEYCHAINS[@]} -gt 0 ]; then
    security list-keychains -d user -s "`${ORIG_KEYCHAINS[@]}" 2>/dev/null || true
  fi
  security delete-keychain "`$KC" 2>/dev/null || true
  rm -rf "`$WORK"
}
trap cleanup EXIT

chmod 600 "`$SIGN/$p12Name" "`$SIGN/p12.txt"
security create-keychain -p "`$KC_PASS" "`$KC"
security set-keychain-settings -lut 3600 "`$KC"
security unlock-keychain -p "`$KC_PASS" "`$KC"
security list-keychains -d user -s "`$KC" "`${ORIG_KEYCHAINS[@]}"
P12_PASS="`$(tr -d '\r\n' < "`$SIGN/p12.txt")"
security import "`$SIGN/$p12Name" -k "`$KC" -P "`$P12_PASS" -T /usr/bin/codesign -T /usr/bin/security -T /usr/bin/productbuild
unset P12_PASS
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "`$KC_PASS" "`$KC" >/dev/null

PROFILE_DIR1="`$HOME/Library/MobileDevice/Provisioning Profiles"
PROFILE_DIR2="`$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
mkdir -p "`$PROFILE_DIR1" "`$PROFILE_DIR2"

python3 - <<'PY'
import plistlib, subprocess, shutil
from pathlib import Path

sign = Path("/tmp/wooc-ipa-build/signing")
d1 = Path.home() / "Library/MobileDevice/Provisioning Profiles"
d2 = Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles"
export_opts = plistlib.loads((sign / "ExportOptions.plist").read_bytes())
cert_name = export_opts.get("signingCertificate", "Apple Development")

def parse_profile(path: Path):
    xml = subprocess.check_output(["security", "cms", "-D", "-i", str(path)])
    data = plistlib.loads(xml)
    uuid = data["UUID"]
    name = data["Name"]
    team = data["TeamIdentifier"][0]
    app_id = data["Entitlements"]["application-identifier"]
    prefix = team + "."
    bundle_id = app_id[len(prefix):] if app_id.startswith(prefix) else app_id
    shutil.copy2(path, d1 / f"{uuid}.mobileprovision")
    shutil.copy2(path, d2 / f"{uuid}.mobileprovision")
    return {"uuid": uuid, "name": name, "team": team, "bundle_id": bundle_id}

app_p = parse_profile(sign / "Wooc.mobileprovision")
kb_p = parse_profile(sign / "WoocKeyboard.mobileprovision")

pbx_path = Path("/tmp/wooc-ipa-build/ios/Wooc.xcodeproj/project.pbxproj")
pbx = pbx_path.read_text()

def patch_target_block(text: str, old_bundle_id: str, info: dict) -> str:
    needle = f"PRODUCT_BUNDLE_IDENTIFIER = {old_bundle_id};"
    replacement = (
        f'CODE_SIGN_IDENTITY = "{cert_name}";\n'
        f'\t\t\t\tCODE_SIGN_STYLE = Manual;\n'
        f'\t\t\t\tDEVELOPMENT_TEAM = {info["team"]};\n'
        f'\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = {info["bundle_id"]};\n'
        f'\t\t\t\tPROVISIONING_PROFILE_SPECIFIER = "{info["name"]}";'
    )
    assert needle in text, f"Missing {needle}"
    return text.replace(needle, replacement)

pbx = patch_target_block(pbx, "org.wooc.iosdemo", app_p)
pbx = patch_target_block(pbx, "org.wooc.iosdemo.keyboard", kb_p)
pbx_path.write_text(pbx)
PY

SDK_VER="`$(xcrun --sdk iphoneos --show-sdk-version)"
EXTRA_SWIFT_FLAGS=()
if python3 -c "import sys; v=tuple(int(x) for x in sys.argv[1].split('.')); sys.exit(0 if v < (27,1) else 1)" "`$SDK_VER"; then
  EXTRA_SWIFT_FLAGS+=('SWIFT_ACTIVE_COMPILATION_CONDITIONS=`$(inherited) WOOC_SDK_BELOW_27_1')
fi

cd "`$WORK/ios"
xcodebuild -project Wooc.xcodeproj -scheme Wooc -configuration "$Configuration" \
  -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath "`$WORK/dd" \
  -archivePath "`$WORK/Wooc.xcarchive" \
  "`${EXTRA_SWIFT_FLAGS[@]}" \
  OTHER_CODE_SIGN_FLAGS="--keychain `$KC" \
  archive

xcodebuild -exportArchive \
  -archivePath "`$WORK/Wooc.xcarchive" \
  -exportPath "`$WORK/export" \
  -exportOptionsPlist "`$SIGN/ExportOptions.plist"

mkdir -p "`$WORK/verify"
unzip -q "`$WORK/export/Wooc.ipa" -d "`$WORK/verify"
codesign --verify --deep --strict "`$WORK/verify/Payload/Wooc.app"
cp "`$WORK/export/Wooc.ipa" /tmp/Wooc.ipa
"@ -replace "`r`n", "`n"

    $remoteScript | & ssh @sshOpts wsm@127.0.0.1 "tr -d '\r' > /tmp/wooc-ipa-build/run.sh && chmod +x /tmp/wooc-ipa-build/run.sh && sudo launchctl asuser 501 sudo -u wsm /tmp/wooc-ipa-build/run.sh"
    if ($LASTEXITCODE -ne 0) { throw "WSM archive/export failed" }

    $outDir = Split-Path -Parent $OutputIpa
    if ($outDir) { New-Item -ItemType Directory -Force -Path $outDir | Out-Null }
    & scp @scpOpts "wsm@127.0.0.1:/tmp/Wooc.ipa" $OutputIpa
    if ($LASTEXITCODE -ne 0) { throw "Failed to retrieve Wooc.ipa from WSM" }
    & ssh @sshOpts wsm@127.0.0.1 "rm -f /tmp/Wooc.ipa" 2>$null

    $hash = (Get-FileHash $OutputIpa -Algorithm SHA256).Hash
    Write-Host "Built signed IPA: $OutputIpa"
    Write-Host "SHA-256: $hash"
}
finally {
    if ($startedHere -and -not $KeepVmRunning) {
        Write-Host "Stopping WSM VM..."
        & $reimsCtl stop wsm-default | Out-Null
    }
}
