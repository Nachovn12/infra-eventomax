[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$BundleDir,

    [Parameter(Mandatory = $true)]
    [string]$BackupDir,

    [string]$GraphJsonPath,

    [switch]$EnableGraph,

    [switch]$ForceEnv
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$resolvedBundle = (Resolve-Path -LiteralPath $BundleDir).Path
$resolvedBackup = (Resolve-Path -LiteralPath $BackupDir).Path
$portableDir = Join-Path $resolvedBundle "portable"
$manifestPath = Join-Path $portableDir "baseline-manifest.json"
$archivePath = Join-Path $resolvedBundle "eventomax-images-eft.tar"

if (-not (Test-Path -LiteralPath $manifestPath)) {
    throw "Invalid bundle directory: missing $manifestPath"
}
$manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json

# 1. Pre-flight Docker Desktop & host checks (read-only; never modifies .wslconfig or Docker settings).
Write-Host "[import-bundle] Checking Docker engine and local ports..."
$dockerMemRaw = (& docker info --format '{{.MemTotal}}' 2>$null)
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($dockerMemRaw)) {
    throw "Docker Engine is not reachable. Start Docker Desktop and retry."
}
$dockerMemGiB = [math]::Round(([double]$dockerMemRaw) / 1GB, 2)
Write-Host "[import-bundle] Docker Engine RAM available: $dockerMemGiB GiB"
if ($dockerMemGiB -lt 7.0) {
    Write-Warning "Docker Engine RAM ($dockerMemGiB GiB) is below 7.0 GiB. Startup stability for 21 services is not guaranteed; measure with docker stats."
}

$portsToCheck = @($manifest.ports.edgeProxy, $manifest.ports.mailpit, $manifest.ports.reservedFree)
$busyPorts = @(Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue | Where-Object { $_.LocalPort -in $portsToCheck })
if ($busyPorts.Count -gt 0) {
    $list = ($busyPorts | ForEach-Object { "$($_.LocalAddress):$($_.LocalPort)" } | Sort-Object -Unique) -join ", "
    throw "Required local port(s) already in use: $list"
}
Write-Host "[import-bundle] Ports $($portsToCheck -join ', ') are free."

# 2. Verify SHA-256 of both the private backup files and the Docker image archive.
$verifyScript = Join-Path $portableDir "scripts\verify-hashes.ps1"
& $verifyScript -BackupDir $resolvedBackup -BundleArchivePath $archivePath

# 3. Load all 16 Docker images from the verified archive.
Write-Host "[import-bundle] Loading Docker images from $archivePath..."
& docker load -i $archivePath
if ($LASTEXITCODE -ne 0) {
    throw "docker load failed."
}

# 4. Verify every expected image is now present locally.
$allImages = @($manifest.images.thirdParty) + @($manifest.images.built)
foreach ($img in $allImages) {
    & docker image inspect $img --format '{{.Id}}' 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Image missing after docker load: $img"
    }
}
Write-Host "[import-bundle] Verified all $($allImages.Count) required images loaded."

# 5. Prepare private local portable/.env (Modality B -> IMAGE_PULL_POLICY=never).
$prepareScript = Join-Path $portableDir "scripts\prepare-env.ps1"
$prepareParams = @{
    BackupDir   = $resolvedBackup
    Mode        = "Bundle"
    PortableDir = $portableDir
}
if ($ForceEnv) {
    $prepareParams["Force"] = $true
}
if (-not [string]::IsNullOrWhiteSpace($GraphJsonPath)) {
    $prepareParams["GraphJsonPath"] = $GraphJsonPath
}
if ($EnableGraph) {
    $prepareParams["EnableGraph"] = $true
}
& $prepareScript @prepareParams

Write-Host ""
Write-Host "[import-bundle] Import complete. To start the platform:"
Write-Host "  cd `"$portableDir`""
Write-Host "  docker compose up -d --wait"
