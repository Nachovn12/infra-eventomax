[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$TargetDir,

    [string]$ManifestPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$scriptDir = if (-not [string]::IsNullOrWhiteSpace($PSScriptRoot)) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
if ([string]::IsNullOrWhiteSpace($ManifestPath)) {
    $ManifestPath = Join-Path (Split-Path -Parent $scriptDir) "baseline-manifest.json"
}

if (-not (Test-Path -LiteralPath $ManifestPath)) {
    throw "Baseline manifest not found: $ManifestPath"
}

$manifest = Get-Content -LiteralPath $ManifestPath -Raw | ConvertFrom-Json

if (Test-Path -LiteralPath $TargetDir) {
    $existing = Get-ChildItem -LiteralPath $TargetDir -Force -ErrorAction SilentlyContinue
    if ($existing) {
        throw "TargetDir '$TargetDir' already exists and is not empty. Inspect it manually; refusing to overwrite."
    }
} else {
    New-Item -ItemType Directory -Path $TargetDir -Force | Out-Null
}

foreach ($repo in $manifest.repositories) {
    $name = $repo.name
    $expectedSha = $repo.sha
    $dest = Join-Path $TargetDir $name
    $url = "https://github.com/$($manifest.owner)/$name.git"

    Write-Host "[clone-baseline] Cloning $name from $url..."
    & git clone --branch main --single-branch $url $dest
    if ($LASTEXITCODE -ne 0) {
        throw "git clone failed for $name"
    }

    & git -C $dest checkout --detach $expectedSha
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to checkout pinned SHA $expectedSha for $name"
    }

    $actualSha = (& git -C $dest rev-parse HEAD).Trim()
    if ($actualSha -ne $expectedSha) {
        throw "SHA verification failed for ${name}: expected $expectedSha, got $actualSha"
    }

    Write-Host "[clone-baseline] OK: $name @ $actualSha"
}

Write-Host "[clone-baseline] All $($manifest.repositories.Count) repositories cloned and verified at pinned SHAs."
