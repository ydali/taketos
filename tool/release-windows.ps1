param(
    [string]$FlutterSdk,
    [string]$MiSansDirectory
)

$ErrorActionPreference = 'Stop'
$flutterExecutable = if ($FlutterSdk) {
    (Resolve-Path -LiteralPath (Join-Path $FlutterSdk 'bin\flutter.bat')).Path
} else {
    (Get-Command flutter.bat -CommandType Application).Source
}

$root = Split-Path -Parent $PSScriptRoot
$app = 'apps\taketos_desktop'
$buildRoot = $root
$staging = $null
try {
    if ($MiSansDirectory) {
        $inputPath = (Resolve-Path -LiteralPath $MiSansDirectory).Path
        $fontFiles = @('MiSans-Regular.ttf', 'MiSans-Semibold.ttf', 'MiSans-License.pdf')
        foreach ($name in $fontFiles) {
            $file = Join-Path $inputPath $name
            if (!(Test-Path -LiteralPath $file -PathType Leaf) -or (Get-Item -LiteralPath $file).Length -eq 0) {
                throw "Missing or empty release input: $file"
            }
        }
        $pdf = [IO.File]::ReadAllBytes((Join-Path $inputPath 'MiSans-License.pdf'))
        if ($pdf.Length -lt 5 -or [Text.Encoding]::ASCII.GetString($pdf, 0, 5) -ne '%PDF-') {
            throw 'MiSans-License.pdf must be the official license PDF.'
        }

        # Build from the current commit in isolation so release assets and the
        # modified manifest never touch the source checkout.
        $tempRoot = [IO.DirectoryInfo]::new([IO.Path]::GetTempPath()).FullName
        $staging = Join-Path $tempRoot ("taketos-release-" + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $staging | Out-Null
        $snapshot = Join-Path $staging 'source.zip'
        git -C $root archive --format=zip "--output=$snapshot" HEAD
        if ($LASTEXITCODE -ne 0) { throw "Git archive failed ($LASTEXITCODE)" }
        $buildRoot = Join-Path $staging 'source'
        Expand-Archive -LiteralPath $snapshot -DestinationPath $buildRoot

        $assetDirectory = Join-Path $buildRoot "$app\assets\fonts"
        New-Item -ItemType Directory -Path $assetDirectory | Out-Null
        foreach ($name in $fontFiles) {
            Copy-Item -LiteralPath (Join-Path $inputPath $name) -Destination $assetDirectory
        }

        $manifestPath = Join-Path $buildRoot "$app\pubspec.yaml"
        $manifest = [IO.File]::ReadAllText($manifestPath)
        $marker = '  # The release script inserts optional MiSans assets here.'
        if (!$manifest.Contains($marker)) { throw 'MiSans asset marker is missing from pubspec.yaml.' }
        $miSansAssets = @'
    - assets/fonts/MiSans-License.pdf
  fonts:
    - family: MiSans
      fonts:
        - asset: assets/fonts/MiSans-Regular.ttf
          weight: 400
        - asset: assets/fonts/MiSans-Semibold.ttf
          weight: 600
'@
        [IO.File]::WriteAllText($manifestPath, $manifest.Replace($marker, $miSansAssets))
    }

    Push-Location (Join-Path $buildRoot $app)
    try {
        & $flutterExecutable build windows --release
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
} finally {
    if ($staging -and (Test-Path -LiteralPath $staging)) {
        $resolved = Get-Item -LiteralPath $staging
        if ($resolved.FullName -eq $staging -and $resolved.Parent.FullName -eq $tempRoot.TrimEnd('\')) {
            Remove-Item -LiteralPath $resolved.FullName -Recurse -Force
        }
    }
}
