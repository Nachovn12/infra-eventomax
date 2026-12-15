[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$SrcRoot,

    [string]$PortableDir,

    [switch]$SkipPullThirdParty
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$scriptDir = if (-not [string]::IsNullOrWhiteSpace($PSScriptRoot)) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
if ([string]::IsNullOrWhiteSpace($PortableDir)) {
    $PortableDir = Split-Path -Parent $scriptDir
}

$manifestPath = Join-Path $PortableDir "baseline-manifest.json"
if (-not (Test-Path -LiteralPath $manifestPath)) {
    throw "Baseline manifest not found: $manifestPath"
}
$manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
$resolvedSrcRoot = (Resolve-Path -LiteralPath $SrcRoot).Path

# Verify all 8 repositories exist and the 6 backend microservices match pinned SHAs cleanly.
$backendRepos = @(
    "ms-eventomax-bff",
    "ms-eventomax-productions",
    "ms-eventomax-catalog",
    "ms-eventomax-notify",
    "ms-eventomax-report",
    "ms-eventomax-audit"
)

foreach ($repo in $manifest.repositories) {
    $repoPath = Join-Path $resolvedSrcRoot $repo.name
    if (-not (Test-Path -LiteralPath $repoPath)) {
        throw "Repository directory not found: $repoPath"
    }
    $head = (& git -C $repoPath rev-parse HEAD).Trim()
    if ($backendRepos -contains $repo.name) {
        if ($head -ne $repo.sha) {
            throw "Backend repository '$($repo.name)' HEAD ($head) does not match pinned SHA ($($repo.sha))."
        }
        $dirty = @(& git -C $repoPath status --porcelain)
        if ($dirty.Count -gt 0) {
            throw "Backend repository '$($repo.name)' has uncommitted changes; backend code must remain untouched."
        }
    }
    Write-Host "[build-images] Source OK: $($repo.name) @ $head"
}

if (-not $SkipPullThirdParty) {
    foreach ($img in $manifest.images.thirdParty) {
        Write-Host "[build-images] Pulling third-party image ($($manifest.targetPlatform)): $img"
        & docker pull --platform $manifest.targetPlatform $img
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to pull third-party image: $img"
        }
    }
}

$composeFile = Join-Path $PortableDir "compose.yaml"
$buildFile = Join-Path $PortableDir "compose.build.yaml"
$envExample = Join-Path $PortableDir ".env.example"

$outDir = Join-Path $PortableDir "out"
$logDir = Join-Path $outDir "build-logs"
New-Item -ItemType Directory -Path $logDir -Force | Out-Null

$buildServices = @(
    "frontend",
    "ms-eventomax-bff",
    "ms-eventomax-catalog",
    "ms-eventomax-productions",
    "ms-eventomax-notify",
    "ms-eventomax-report",
    "ms-eventomax-audit",
    "kafka-admin",
    "rabbit-admin"
)

$prevSrcRoot = $env:SRC_ROOT
$prevPlatform = $env:DOCKER_DEFAULT_PLATFORM
$prevParallel = $env:COMPOSE_PARALLEL_LIMIT
try {
    $env:SRC_ROOT = ($resolvedSrcRoot -replace '\\', '/')
    $env:DOCKER_DEFAULT_PLATFORM = $manifest.targetPlatform
    $env:COMPOSE_PARALLEL_LIMIT = "1"
    Write-Host "[build-images] Building the 9 EventoMax portable images sequentially (COMPOSE_PARALLEL_LIMIT=1)..."
    foreach ($svc in $buildServices) {
        $logFile = Join-Path $logDir "$svc.build.log"
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        Write-Host "[build-images] Building service '$svc'..."
        & docker compose -f $composeFile -f $buildFile --env-file $envExample build --progress=plain $svc *> $logFile
        $code = $LASTEXITCODE
        $sw.Stop()
        Write-Host ("[build-images] Service '{0}' exit={1} duration={2}s log={3}" -f $svc, $code, [math]::Round($sw.Elapsed.TotalSeconds, 1), $logFile)
        if ($code -ne 0) {
            throw "Docker Compose build failed for service '$svc' (exit=$code). Inspect log: $logFile"
        }
    }
} finally {
    $env:SRC_ROOT = $prevSrcRoot
    $env:DOCKER_DEFAULT_PLATFORM = $prevPlatform
    $env:COMPOSE_PARALLEL_LIMIT = $prevParallel
}

# Verify all 16 images exist locally and record exact Image IDs and RepoDigests.
$allImages = @($manifest.images.thirdParty) + @($manifest.images.built)
$records = New-Object System.Collections.Generic.List[object]

foreach ($img in $allImages) {
    $inspectJson = & docker image inspect $img --format '{{json .}}' 2>$null
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($inspectJson)) {
        throw "Expected image missing after build: $img"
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
    Write-Host "[build-images] Verified image: $img | id=$($meta.Id.Substring(0,19)) | arch=$($meta.Os)/$($meta.Architecture)"
}

$outDir = Join-Path $PortableDir "out"
New-Item -ItemType Directory -Path $outDir -Force | Out-Null
$digestsPath = Join-Path $outDir "image-digests.json"
$payload = [PSCustomObject]@{
    generatedAtUtc = (Get-Date).ToUniversalTime().ToString("o")
    project        = $manifest.project
    platform       = $manifest.targetPlatform
    imageCount     = $records.Count
    images         = $records
}
$payload | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $digestsPath -Encoding utf8
Write-Host "[build-images] All $($records.Count) images built/pulled and recorded in: $digestsPath"
