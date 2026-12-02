$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Push-Location (Join-Path $root 'apps\taketos_desktop')
try {
    flutter build windows --release --target-platform windows-x64
    if ($LASTEXITCODE -ne 0) {
        throw "Flutter Windows build failed ($LASTEXITCODE)"
    }
    $release = (Resolve-Path -LiteralPath 'build\windows\x64\runner\Release').Path
    $dist = Join-Path $root 'dist'
    New-Item -ItemType Directory -Path $dist -Force | Out-Null
    $archive = Join-Path $dist 'TakeTOS-windows-x64.zip'
    Compress-Archive -Path (Join-Path $release '*') -DestinationPath $archive -Force
    Get-Item -LiteralPath $archive
} finally {
    Pop-Location
}
