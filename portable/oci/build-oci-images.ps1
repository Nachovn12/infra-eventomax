[CmdletBinding()]
param(
    [string]$RegistryPrefix = "docker.io/nachovn114",

    [string]$Tag = "1.0.0",

    [string]$InfraRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$scriptDir = if (-not [string]::IsNullOrWhiteSpace($PSScriptRoot)) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
if ([string]::IsNullOrWhiteSpace($InfraRoot)) {
    $InfraRoot = Split-Path -Parent (Split-Path -Parent $scriptDir)
}

# ==============================================================================
# EventoMax EFT — Local OCI Image Builder & Tagger (Dev Machine Only)
# ==============================================================================
# - Builds ONLY the 4 derived config/init images for linux/amd64.
# - Reuses the 9 existing EventoMax application images without rebuilding them.
# - Tags all 13 images under "<RegistryPrefix>/eventomax-<name>:<Tag>".
# - NEVER executes `docker push` or `docker compose publish`.
# - NOT required on destination/institutional computers.
# ==============================================================================

if ([string]::IsNullOrWhiteSpace($RegistryPrefix) -or $RegistryPrefix -notmatch '^[a-z0-9._/-]+$') {
    throw "Invalid RegistryPrefix '$RegistryPrefix'. Expected lowercase registry/namespace path."
}
if ([string]::IsNullOrWhiteSpace($Tag) -or $Tag -notmatch '^[A-Za-z0-9._-]+$') {
    throw "Invalid Tag '$Tag'."
}

$derivedBuilds = @(
    @{ Name = "eventomax-edge-proxy"; Dockerfile = "portable/oci/docker/edge-proxy/Dockerfile" },
    @{ Name = "eventomax-rabbitmq";   Dockerfile = "portable/oci/docker/rabbitmq/Dockerfile" },
    @{ Name = "eventomax-kafka-init"; Dockerfile = "portable/oci/docker/kafka-init/Dockerfile" },
    @{ Name = "eventomax-db-seed";    Dockerfile = "portable/oci/docker/db-seed/Dockerfile" }
)

$reusedApps = @(
    @{ Source = "eventomax/frontend:eft-portable";                  Target = "eventomax-frontend" },
    @{ Source = "eventomax/ms-eventomax-bff:eft-portable";          Target = "eventomax-bff" },
    @{ Source = "eventomax/ms-eventomax-productions:eft-portable";  Target = "eventomax-productions" },
    @{ Source = "eventomax/ms-eventomax-catalog:eft-portable";      Target = "eventomax-catalog" },
    @{ Source = "eventomax/ms-eventomax-notify:eft-enterprise-email"; Target = "eventomax-notify" },
    @{ Source = "eventomax/ms-eventomax-report:eft-portable";       Target = "eventomax-report" },
    @{ Source = "eventomax/ms-eventomax-audit:eft-portable";        Target = "eventomax-audit" },
    @{ Source = "eventomax/kafka-admin:eft-portable";               Target = "eventomax-kafka-admin" },
    @{ Source = "eventomax/rabbit-admin:eft-portable";              Target = "eventomax-rabbit-admin" }
)

Write-Host "[oci-build] Verifying 9 existing application images..."
foreach ($app in $reusedApps) {
    $imgId = & docker image inspect $app.Source --format "{{.Id}}" 2>$null
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($imgId)) {
        throw "Required local application image not found: $($app.Source)"
    }
}

Write-Host "[oci-build] Building 4 derived config/init images (linux/amd64) from $InfraRoot..."
foreach ($item in $derivedBuilds) {
    $targetRef = "${RegistryPrefix}/$($item.Name):${Tag}"
    $dockerfilePath = Join-Path $InfraRoot $item.Dockerfile
    if (-not (Test-Path -LiteralPath $dockerfilePath)) {
        throw "Missing Dockerfile: $dockerfilePath"
    }
    Write-Host "[oci-build] Building $targetRef ..."
    & docker build --platform linux/amd64 -f $dockerfilePath -t $targetRef $InfraRoot
    if ($LASTEXITCODE -ne 0) {
        throw "docker build failed for $targetRef (exit=$LASTEXITCODE)."
    }
}

Write-Host "[oci-build] Tagging 9 reused application images under ${RegistryPrefix}/*:${Tag}..."
foreach ($app in $reusedApps) {
    $targetRef = "${RegistryPrefix}/$($app.Target):${Tag}"
    & docker tag $app.Source $targetRef
    if ($LASTEXITCODE -ne 0) {
        throw "docker tag failed: $($app.Source) -> $targetRef"
    }
}

Write-Host "[oci-build] SUCCESS: All 13 OCI images are built/tagged locally (NO push executed)."
