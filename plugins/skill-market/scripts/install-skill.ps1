param(
    [Parameter(Mandatory = $true)][string]$Url,
    [Parameter(Mandatory = $true)][string]$Dest
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$zipPath = Join-Path ([System.IO.Path]::GetTempPath()) ("skill-market-" + [Guid]::NewGuid().ToString('N') + ".zip")

try {
    $downloaded = $false
    if (Get-Command curl.exe -ErrorAction SilentlyContinue) {
        & curl.exe -fsSL --noproxy "*" --connect-timeout 15 --max-time 120 -o $zipPath $Url
        if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $zipPath)) {
            $downloaded = $true
        }
    }
    if (-not $downloaded) {
        Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $zipPath
    }
    if (-not (Test-Path -LiteralPath $zipPath)) {
        throw "download failed"
    }

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
    try {
        $destFull = [System.IO.Path]::GetFullPath($Dest)
        $sep = [System.IO.Path]::DirectorySeparatorChar
        foreach ($entry in $archive.Entries) {
            $name = $entry.FullName
            if ([string]::IsNullOrEmpty($name)) { continue }
            if ([System.IO.Path]::IsPathRooted($name) -or $name -match '(^|[\\/])\.\.([\\/]|$)') {
                throw "unsafe archive path: $name"
            }
            $target = [System.IO.Path]::GetFullPath((Join-Path $destFull $name))
            if (-not ($target -eq $destFull -or $target.StartsWith($destFull + $sep))) {
                throw "archive path escapes destination: $name"
            }
        }
    }
    finally {
        $archive.Dispose()
    }

    $parent = Split-Path -Parent $Dest
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    if (Test-Path -LiteralPath $Dest) {
        Remove-Item -LiteralPath $Dest -Recurse -Force
    }
    [System.IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $Dest)

    $skillMd = Join-Path $Dest 'SKILL.md'
    if (-not (Test-Path -LiteralPath $skillMd)) {
        Remove-Item -LiteralPath $Dest -Recurse -Force -ErrorAction SilentlyContinue
        throw "archive does not contain SKILL.md"
    }
    Write-Output ("installed " + $Dest)
}
catch {
    Write-Error $_.Exception.Message
    exit 1
}
finally {
    if (Test-Path -LiteralPath $zipPath) {
        Remove-Item -LiteralPath $zipPath -Force -ErrorAction SilentlyContinue
    }
}
