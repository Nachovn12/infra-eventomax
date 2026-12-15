[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$BackupDir,

    [ValidateSet("Build", "Bundle")]
    [string]$Mode = "Bundle",

    [string]$PortableDir,

    [string]$GraphJsonPath,

    [switch]$EnableGraph,

    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$scriptDir = if (-not [string]::IsNullOrWhiteSpace($PSScriptRoot)) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
if ([string]::IsNullOrWhiteSpace($PortableDir)) {
    $PortableDir = Split-Path -Parent $scriptDir
}

if ($EnableGraph -and [string]::IsNullOrWhiteSpace($GraphJsonPath)) {
    throw "Cannot enable Microsoft Graph (-EnableGraph) without providing a valid -GraphJsonPath."
}

function Set-OwnerOnlyAcl {
    param([string]$FilePath)
    $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
    & icacls.exe $FilePath /inheritance:r /grant:r "*$($sid.Value):(F)" | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to restrict ACL on '$FilePath' via icacls (exit=$LASTEXITCODE)."
    }
    $acl = Get-Acl -LiteralPath $FilePath
    foreach ($ace in @($acl.Access)) {
        try {
            $aceSid = $ace.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier])
            if ($aceSid.Value -ne $sid.Value) {
                & icacls.exe $FilePath /remove "*$($aceSid.Value)" | Out-Null
            }
        } catch {
            # Ignore unresolvable SIDs.
        }
    }
}

function New-SecureToken {
    param(
        [int]$Length = 32
    )
    $chars = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789"
    $bytes = New-Object byte[] $Length
    [System.Security.Cryptography.RandomNumberGenerator]::Fill($bytes)
    $sb = New-Object System.Text.StringBuilder
    foreach ($b in $bytes) {
        [void]$sb.Append($chars[$b % $chars.Length])
    }
    return $sb.ToString()
}

$resolvedBackup = (Resolve-Path -LiteralPath $BackupDir).Path
$verifyScript = Join-Path $scriptDir "verify-hashes.ps1"
& $verifyScript -BackupDir $resolvedBackup

$examplePath = Join-Path $PortableDir ".env.example"
$envPath = Join-Path $PortableDir ".env"

if (-not (Test-Path -LiteralPath $examplePath)) {
    throw "Template not found: $examplePath"
}

if ((Test-Path -LiteralPath $envPath) -and (-not $Force)) {
    throw "Private file '$envPath' already exists. Use -Force only if you explicitly want to regenerate local credentials."
}

$backupDockerPath = $resolvedBackup -replace '\\', '/'
$pullPolicy = if ($Mode -eq "Bundle") { "never" } else { "if_not_present" }

$replacements = @{
    "BACKUP_DIR"                           = $backupDockerPath
    "IMAGE_PULL_POLICY"                    = $pullPolicy
    "POSTGRES_PASSWORD"                    = (New-SecureToken -Length 28)
    "RABBITMQ_ERLANG_COOKIE"               = (New-SecureToken -Length 36)
    "RABBITMQ_ADMIN_PASSWORD"              = (New-SecureToken -Length 28)
    "RABBITMQ_APP_PASSWORD"                = (New-SecureToken -Length 28)
    "KAFKA_UI_PASSWORD"                    = (New-SecureToken -Length 24)
    "PRODUCTIONS_GRAPH_ENABLED"            = "false"
    "AUDIT_GRAPH_ENABLED"                  = "false"
    "EVENTOMAX_GRAPH_CLIENT_ID"            = ""
    "EVENTOMAX_GRAPH_CLIENT_SECRET"        = ""
    "EVENTOMAX_GRAPH_SERVICE_PRINCIPAL_ID" = ""
    "EVENTOMAX_GRAPH_ORGANIZER_ROLE_ID"    = ""
}

$outputLines = New-Object System.Collections.Generic.List[string]
foreach ($line in (Get-Content -LiteralPath $examplePath)) {
    $matched = $false
    foreach ($key in $replacements.Keys) {
        if ($line -match "^$([regex]::Escape($key))=") {
            $outputLines.Add("$key=$($replacements[$key])")
            $matched = $true
            break
        }
    }
    if (-not $matched) {
        $outputLines.Add($line)
    }
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllBytes($envPath, [byte[]]@())
Set-OwnerOnlyAcl -FilePath $envPath
[System.IO.File]::WriteAllLines($envPath, $outputLines, $utf8NoBom)

# Verify no CHANGE_ME placeholders remain in generated .env without printing values.
$remainingPlaceholders = @(Get-Content -LiteralPath $envPath | Where-Object { $_ -match 'CHANGE_ME_' })
if ($remainingPlaceholders.Count -gt 0) {
    throw "Unreplaced placeholders detected in $envPath ($($remainingPlaceholders.Count) lines)."
}

Write-Host "[prepare-env] Private configuration written to: $envPath (owner-only ACL)"
Write-Host "[prepare-env] Mode=$Mode | IMAGE_PULL_POLICY=$pullPolicy | BACKUP_DIR=$backupDockerPath"
Write-Host "[prepare-env] Fresh local credentials generated for: POSTGRES_PASSWORD, RABBITMQ_ERLANG_COOKIE, RABBITMQ_ADMIN_PASSWORD, RABBITMQ_APP_PASSWORD, KAFKA_UI_PASSWORD (values not printed)."
Write-Host "[prepare-env] Async flags remain in safe initial mode (false) until post-restore verification."

if (-not [string]::IsNullOrWhiteSpace($GraphJsonPath)) {
    $importGraphScript = Join-Path $scriptDir "import-graph-config.ps1"
    & $importGraphScript -GraphJsonPath $GraphJsonPath -PortableDir $PortableDir
} else {
    Write-Host "[prepare-env] Microsoft Graph remains DISABLED (no -GraphJsonPath supplied)."
}
