param(
    [Parameter(Mandatory)]
    [string]$Destination
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$fontUrl = 'https://hyperos.mi.com/font-download/MiSans.zip'
$licenseUrl = 'https://hyperos.mi.com/font-download/MiSans%E5%AD%97%E4%BD%93%E7%9F%A5%E8%AF%86%E4%BA%A7%E6%9D%83%E8%AE%B8%E5%8F%AF%E5%8D%8F%E8%AE%AE.pdf'
$download = Join-Path ([IO.Path]::GetTempPath()) ("misans-" + [Guid]::NewGuid().ToString('N') + '.zip')

try {
    Invoke-WebRequest -Uri $fontUrl -OutFile $download -TimeoutSec 180 -MaximumRetryCount 2
    New-Item -ItemType Directory -Path $Destination -Force | Out-Null
    $zip = [IO.Compression.ZipFile]::OpenRead($download)
    try {
        foreach ($name in @('MiSans-Regular.ttf', 'MiSans-Semibold.ttf')) {
            $entry = $zip.GetEntry("MiSans/ttf/$name")
            if (!$entry -or $entry.Length -eq 0) {
                throw "The official MiSans ZIP is missing $name."
            }
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, (Join-Path $Destination $name), $true)
        }
    } finally {
        $zip.Dispose()
    }
    Invoke-WebRequest -Uri $licenseUrl -OutFile (Join-Path $Destination 'MiSans-License.pdf') -TimeoutSec 60 -MaximumRetryCount 2
} finally {
    if (Test-Path -LiteralPath $download) {
        Remove-Item -LiteralPath $download
    }
}
