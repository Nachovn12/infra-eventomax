[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$BackupDir,

    [string]$BundleArchivePath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Test-Sha256SumsFile {
    param(
        [string]$Directory,
        [string]$SumsFileName,
        [string[]]$RequiredFiles
    )

    $sumsPath = Join-Path $Directory $SumsFileName
    if (-not (Test-Path -LiteralPath $sumsPath)) {
        throw "Missing checksum file: $sumsPath"
    }

    $entries = @{}
    foreach ($line in (Get-Content -LiteralPath $sumsPath)) {
        $trimmed = $line.Trim()
        if ([string]::IsNullOrWhiteSpace($trimmed) -or $trimmed.StartsWith("#")) {
            continue
        }
        if ($trimmed -match '^([A-Fa-f0-9]{64})\s+\*?(.+)$') {
            $entries[$Matches[2].Trim()] = $Matches[1].ToLowerInvariant()
        } else {
            throw "Malformed line in ${sumsPath}: $trimmed"
        }
    }

    foreach ($file in $RequiredFiles) {
        if (-not $entries.ContainsKey($file)) {
            throw "Required entry '$file' not listed in $sumsPath"
        }
        $filePath = Join-Path $Directory $file
        if (-not (Test-Path -LiteralPath $filePath)) {
            throw "Required file missing: $filePath"
        }
        $actual = (Get-FileHash -LiteralPath $filePath -Algorithm SHA256).Hash.ToLowerInvariant()
        $expected = $entries[$file]
        if ($actual -ne $expected) {
            throw "SHA-256 mismatch for ${file}: expected $expected, got $actual"
        }
        $size = (Get-Item -LiteralPath $filePath).Length
        Write-Host "[verify-hashes] OK: $file ($size bytes, sha256=$actual)"
    }
}

Test-Sha256SumsFile -Directory $BackupDir -SumsFileName "SHA256SUMS" -RequiredFiles @("eventomax.dump", "notify-quotes.tar.gz")

if ($BundleArchivePath) {
    if (-not (Test-Path -LiteralPath $BundleArchivePath)) {
        throw "Bundle archive not found: $BundleArchivePath"
    }
    $bundleShaFile = "$BundleArchivePath.sha256"
    if (-not (Test-Path -LiteralPath $bundleShaFile)) {
        throw "Bundle checksum file not found: $bundleShaFile"
    }
    $bundleDir = Split-Path -Parent $BundleArchivePath
    $bundleName = Split-Path -Leaf $BundleArchivePath
    $sumsName = Split-Path -Leaf $bundleShaFile
    Test-Sha256SumsFile -Directory $bundleDir -SumsFileName $sumsName -RequiredFiles @($bundleName)
}

Write-Host "[verify-hashes] All SHA-256 verifications passed."
