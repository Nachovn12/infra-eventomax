[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$OutputDir,

    [string]$PortableDir,

    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$scriptDir = if (-not [string]::IsNullOrWhiteSpace($PSScriptRoot)) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
if ([string]::IsNullOrWhiteSpace($PortableDir)) {
    $PortableDir = Split-Path -Parent $scriptDir
}

$infraRoot = Split-Path -Parent $PortableDir
$manifestPath = Join-Path $PortableDir "baseline-manifest.json"
if (-not (Test-Path -LiteralPath $manifestPath)) {
    throw "Baseline manifest not found: $manifestPath"
}
$manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json

if (Test-Path -LiteralPath $OutputDir) {
    $existing = Get-ChildItem -LiteralPath $OutputDir -Force -ErrorAction SilentlyContinue
    if ($existing -and (-not $Force)) {
        throw "OutputDir '$OutputDir' already exists and is not empty. Pass -Force to replace technical bundle files."
    }
}
New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null

# Validate all 16 required images exist locally and capture exact IDs/digests.
$allImages = @($manifest.images.thirdParty) + @($manifest.images.built)
$records = New-Object System.Collections.Generic.List[object]

foreach ($img in $allImages) {
    $inspectJson = & docker image inspect $img --format '{{json .}}' 2>$null
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($inspectJson)) {
        throw "Cannot export bundle: required image '$img' is not present locally. Run build-images.ps1 first."
    }
    $meta = $inspectJson | ConvertFrom-Json
    $records.Add([PSCustomObject]@{
        image       = $img
        id          = $meta.Id
        repoDigests = @($meta.RepoDigests)
        arch        = $meta.Architecture
        os          = $meta.Os
        sizeBytes   = $meta.Size
        created     = $meta.Created
    })
}

# Copy ONLY technical runtime files (strictly excluding .env, backups, secrets, keys, and git history).
$copyMap = @(
    @{ Src = (Join-Path $PortableDir "compose.yaml");                 Dst = "portable\compose.yaml" },
    @{ Src = (Join-Path $PortableDir ".env.example");                 Dst = "portable\.env.example" },
    @{ Src = (Join-Path $PortableDir "README.md");                    Dst = "portable\README.md" },
    @{ Src = (Join-Path $PortableDir "baseline-manifest.json");       Dst = "portable\baseline-manifest.json" },
    @{ Src = (Join-Path $PortableDir "config\rabbitmq.portable.conf"); Dst = "portable\config\rabbitmq.portable.conf" },
    @{ Src = (Join-Path $infraRoot "proxy\nginx.conf.template");      Dst = "proxy\nginx.conf.template" },
    @{ Src = (Join-Path $infraRoot "mq\definitions.json");            Dst = "mq\definitions.json" },
    @{ Src = (Join-Path $infraRoot "kafka\init-topics.sh");           Dst = "kafka\init-topics.sh" }
)

foreach ($item in $copyMap) {
    if (-not (Test-Path -LiteralPath $item.Src)) {
        throw "Required technical file missing: $($item.Src)"
    }
    $dstPath = Join-Path $OutputDir $item.Dst
    New-Item -ItemType Directory -Path (Split-Path -Parent $dstPath) -Force | Out-Null
    Copy-Item -LiteralPath $item.Src -Destination $dstPath -Force
}

$scriptsSrcDir = Join-Path $PortableDir "scripts"
$scriptsDstDir = Join-Path $OutputDir "portable\scripts"
New-Item -ItemType Directory -Path $scriptsDstDir -Force | Out-Null
Get-ChildItem -LiteralPath $scriptsSrcDir -File | Where-Object {
    $_.Extension -in @(".ps1", ".sh")
} | ForEach-Object {
    Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $scriptsDstDir $_.Name) -Force
}

# Save image-digests.json inside the technical bundle.
$digestsPath = Join-Path $OutputDir "portable\image-digests.json"
[PSCustomObject]@{
    generatedAtUtc = (Get-Date).ToUniversalTime().ToString("o")
    project        = $manifest.project
    platform       = $manifest.targetPlatform
    imageCount     = $records.Count
    images         = $records
} | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $digestsPath -Encoding utf8

# Save all 16 images (including auxiliary job images) to a single tar archive + SHA-256 checksum.
$archiveName = "eventomax-images-eft.tar"
$archivePath = Join-Path $OutputDir $archiveName
Write-Host "[export-bundle] Saving $($allImages.Count) Docker images to $archivePath..."
& docker save -o $archivePath @allImages
if ($LASTEXITCODE -ne 0) {
    throw "docker save failed."
}

$hash = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash.ToLowerInvariant()
$shaPath = "$archivePath.sha256"
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($shaPath, "$hash  $archiveName`n", $utf8NoBom)

# Final safety scan: guarantee zero private backups, graph.json, smtp.json, .env, or key files entered the technical bundle.
$forbidden = @(Get-ChildItem -LiteralPath $OutputDir -Recurse -File | Where-Object {
    $_.Name -eq ".env" -or $_.Name -eq ".env.demo" -or $_.Name -like "*.env.demo" -or $_.Name -eq "graph.json" -or $_.Name -eq "smtp.json" -or $_.Name -eq "eventomax.dump" -or $_.Name -eq "notify-quotes.tar.gz" -or $_.Extension -in @(".pem", ".key", ".dump")
})
if ($forbidden.Count -gt 0) {
    throw "SAFETY ABORT: Forbidden private file(s) found in technical bundle output: $($forbidden.FullName -join ', ')"
}

$sizeMB = [math]::Round((Get-Item -LiteralPath $archivePath).Length / 1MB, 1)
Write-Host "[export-bundle] Technical portable bundle exported cleanly to: $OutputDir"
Write-Host "[export-bundle] Image archive: $archiveName ($sizeMB MB, sha256=$hash)"
Write-Host "[export-bundle] NOTE: Private backups (eventomax.dump, notify-quotes.tar.gz, SHA256SUMS) are intentionally excluded and must be delivered separately via authorized private channel."
