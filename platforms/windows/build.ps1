$ErrorActionPreference = 'Stop'
Push-Location (Join-Path $PSScriptRoot '../..')
try {
    cargo build --release --locked --bin wooc --target-dir target
    if ($LASTEXITCODE -ne 0) { throw 'Windows build failed' }
    New-Item -ItemType Directory -Force -Path dist/windows | Out-Null
    Copy-Item -LiteralPath target/release/wooc.exe -Destination dist/windows/wooc.exe -Force
} finally {
    Pop-Location
}
