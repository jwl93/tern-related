param(
    [Parameter(Mandatory = $true)][string]$DestRoot,
    [Parameter(ValueFromRemainingArguments = $true)][string[]]$Packages
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

if (-not $Packages -or $Packages.Count -eq 0) {
    Write-Error "no packages given"
    exit 1
}
if (-not (Test-Path -LiteralPath $DestRoot)) {
    New-Item -ItemType Directory -Path $DestRoot -Force | Out-Null
}
$destRootFull = [System.IO.Path]::GetFullPath($DestRoot)
$sep = [System.IO.Path]::DirectorySeparatorChar

foreach ($pkg in $Packages) {
    $parts = $pkg.Split('|')
    $id = $parts[0]
    if (-not $id -or $id -match '[/\\]' -or $id -match '\.\.') {
        throw "invalid skill id: $id"
    }
    if ($parts.Count -lt 2) {
        throw "no URLs for $id"
    }
    $urls = $parts[1..($parts.Count - 1)]
    $dest = Join-Path $destRootFull $id
    $zipPath = Join-Path ([System.IO.Path]::GetTempPath()) ("skill-market-" + [Guid]::NewGuid().ToString('N') + ".zip")
    try {
        $downloaded = $false
        foreach ($url in $urls) {
            Write-Output ("downloading " + $id)
            if (Get-Command curl.exe -ErrorAction SilentlyContinue) {
                & curl.exe -fsSL --noproxy "*" --connect-timeout 15 --max-time 180 -o $zipPath $url
                if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $zipPath)) {
                    $downloaded = $true
                    break
                }
            }
            try {
                Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $zipPath
                if (Test-Path -LiteralPath $zipPath) {
                    $downloaded = $true
                    break
                }
            }
            catch {
            }
        }
        if (-not $downloaded) {
            throw "download failed: $id"
        }

        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $archive = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
        try {
            foreach ($entry in $archive.Entries) {
                $name = $entry.FullName
                if ([string]::IsNullOrEmpty($name)) { continue }
                if ([System.IO.Path]::IsPathRooted($name) -or $name -match '(^|[\\/])\.\.([\\/]|$)') {
                    throw "unsafe archive path: $name"
                }
                $target = [System.IO.Path]::GetFullPath((Join-Path $dest $name))
                if (-not ($target -eq $dest -or $target.StartsWith($dest + $sep))) {
                    throw "archive path escapes destination: $name"
                }
            }
        }
        finally {
            $archive.Dispose()
        }

        if (Test-Path -LiteralPath $dest) {
            Remove-Item -LiteralPath $dest -Recurse -Force
        }
        [System.IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $dest)

        $skillMd = Join-Path $dest 'SKILL.md'
        if (-not (Test-Path -LiteralPath $skillMd)) {
            Remove-Item -LiteralPath $dest -Recurse -Force -ErrorAction SilentlyContinue
            throw "archive does not contain SKILL.md: $id"
        }
        Write-Output ("installed " + $id)
    }
    finally {
        if (Test-Path -LiteralPath $zipPath) {
            Remove-Item -LiteralPath $zipPath -Force -ErrorAction SilentlyContinue
        }
    }
}
