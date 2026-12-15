[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$OutputPath,

    [ValidateSet("mailpit", "brevo")]
    [string]$SmtpMode = "brevo",

    [string]$SmtpJsonPath,

    [string]$AllowedRecipients,

    [string]$GraphJsonPath,

    [switch]$DisableGraph,

    [string]$SourceEnvPath,

    [switch]$GenerateFreshLocalSecrets,

    [bool]$EnableDemoClosures = $true,

    [string]$AuthorizedClosureIds = "6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25",

    [string]$EntraIssuerUri = "https://login.microsoftonline.com/f191bdc8-7926-4722-9ec0-cba663701940/v2.0",

    [string]$EntraAudience = "a1a87bcd-fed7-4d65-83c3-338389b80093",

    [string]$PortableDir
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$scriptDir = if (-not [string]::IsNullOrWhiteSpace($PSScriptRoot)) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
if ([string]::IsNullOrWhiteSpace($PortableDir)) {
    $PortableDir = Split-Path -Parent $scriptDir
}

# ==============================================================================
# EventoMax EFT — Safe Private .env.demo Generator for OCI Distribution
# ==============================================================================
# Generates a self-contained private `.env.demo` for consumption with:
#   docker compose --env-file "$HOME\Downloads\.env.demo" -p eventomax-eft \
#     -f oci://docker.io/nachovn114/eventomax-eft:1.0.0 up -d --wait --no-build
#
# Security Guarantees:
#   - Compatible with Windows PowerShell 5.1 and PowerShell 7+.
#   - NEVER prints secrets, passwords, Client Secrets, SMTP credentials, or emails.
#   - Refuses to write inside any Git repository working tree.
#   - Enforces non-empty validated `-AllowedRecipients` in Brevo mode (no wildcard).
#   - Enforces closure cohort IDs strictly >= 6 (protects seeded IDs 1..5).
#   - Restricts file ACL to current Windows user only via icacls.
#   - Validates generated file with `docker compose -f compose.oci.yaml --env-file ... config --quiet`
#     BEFORE atomic replacement, with rollback/cleanup on any failure.
# ==============================================================================

function Set-OwnerOnlyAcl {
    param([Parameter(Mandatory = $true)][string]$FilePath)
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
            # Ignore unresolvable SIDs cleanly; explicit grant remains owner-only.
        }
    }
}

function Assert-PathOutsideGitRepo {
    param([Parameter(Mandatory = $true)][string]$TargetPath)
    $full = [System.IO.Path]::GetFullPath($TargetPath)
    $dir = Split-Path -Parent $full
    while (-not [string]::IsNullOrWhiteSpace($dir)) {
        if (Test-Path -LiteralPath (Join-Path $dir ".git")) {
            throw "SAFETY ABORT: OutputPath '$full' is inside a Git repository ('$dir'). Write .env.demo ONLY to a private directory outside repositories."
        }
        $parent = Split-Path -Parent $dir
        if ($parent -eq $dir) { break }
        $dir = $parent
    }
}

function Test-NoPlaceholderOrControlChars {
    param([string]$KeyName, [string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) {
        throw "Validation failed: '$KeyName' is missing or empty."
    }
    if ($Value.IndexOfAny([char[]]@([char]0, [char]10, [char]13)) -ge 0) {
        throw "Validation failed: '$KeyName' contains disallowed control or newline characters."
    }
    if ($Value -match '(?i)(CHANGE_ME|REPLACE_ME|TODO|<[^>]+>|\bplaceholder\b)') {
        throw "Validation failed: '$KeyName' still contains a placeholder value."
    }
}

function Test-ValidGuid {
    param([string]$KeyName, [string]$Value)
    Test-NoPlaceholderOrControlChars -KeyName $KeyName -Value $Value
    $parsed = [Guid]::Empty
    if (-not [Guid]::TryParse($Value.Trim(), [ref]$parsed) -or $parsed -eq [Guid]::Empty) {
        throw "Validation failed: '$KeyName' is not a valid non-empty GUID."
    }
}

function Test-ValidPublicEmail {
    param([string]$KeyName, [string]$Value)
    Test-NoPlaceholderOrControlChars -KeyName $KeyName -Value $Value
    $trimmed = $Value.Trim()
    if ($trimmed.Length -gt 255) {
        throw "Validation failed: '$KeyName' exceeds 255 characters."
    }
    if ($trimmed.ToUpperInvariant().Contains("#EXT#")) {
        throw "Validation failed: '$KeyName' cannot be an external guest UPN (#EXT#)."
    }
    if ($trimmed -notmatch '^[A-Za-z0-9._%+-]+@([A-Za-z0-9-]+\.)+[A-Za-z]{2,}$') {
        throw "Validation failed: '$KeyName' is not a valid email address."
    }
    $domain = $trimmed.Split('@')[1].ToLowerInvariant()
    if ($domain -eq 'localhost' -or $domain.EndsWith('.local') -or $domain.EndsWith('.invalid') -or $domain.EndsWith('.internal')) {
        throw "Validation failed: '$KeyName' must use a real public domain in Brevo mode."
    }
}

function Test-ValidPublicSmtpHost {
    param([string]$HostValue)
    Test-NoPlaceholderOrControlChars -KeyName "SMTP_HOST" -Value $HostValue
    $h = $HostValue.Trim().ToLowerInvariant()
    if ($h -eq 'localhost' -or $h -eq 'mailpit' -or $h.EndsWith('.local') -or $h.EndsWith('.invalid') -or $h.EndsWith('.internal')) {
        throw "Validation failed: SMTP_HOST cannot point to a local/non-routable host in Brevo mode."
    }
    if ($h -match '^[0-9.]+$' -or $h.Contains(':')) {
        throw "Validation failed: SMTP_HOST must be a DNS FQDN (for TLS hostname verification), not an IP literal."
    }
    if ($h -notmatch '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,}$') {
        throw "Validation failed: SMTP_HOST is not a valid FQDN."
    }
}

function New-RandomSecret {
    param([int]$Length = 32)
    $chars = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
    $bytes = New-Object byte[] ($Length * 2)
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $rng.GetBytes($bytes)
    } finally {
        $rng.Dispose()
    }
    $sb = New-Object System.Text.StringBuilder
    for ($i = 0; $i -lt $bytes.Length -and $sb.Length -lt $Length; $i++) {
        $idx = $bytes[$i] % $chars.Length
        [void]$sb.Append($chars[$idx])
    }
    return $sb.ToString()
}

function Read-DotEnvMap {
    param([Parameter(Mandatory = $true)][string]$EnvFilePath)
    $map = @{}
    foreach ($rawLine in [System.IO.File]::ReadAllLines($EnvFilePath)) {
        $line = $rawLine.Trim()
        if ([string]::IsNullOrEmpty($line) -or $line.StartsWith("#")) { continue }
        $eq = $line.IndexOf("=")
        if ($eq -lt 1) { continue }
        $k = $line.Substring(0, $eq).Trim()
        $v = $line.Substring($eq + 1).Trim()
        if ($v.Length -ge 2) {
            if (($v.StartsWith("'") -and $v.EndsWith("'"))) {
                $v = $v.Substring(1, $v.Length - 2)
            } elseif ($v.StartsWith('"') -and $v.EndsWith('"')) {
                $v = $v.Substring(1, $v.Length - 2)
                $v = $v.Replace('\"', '"').Replace('\\', '\').Replace('$$', '$')
            }
        }
        $map[$k] = $v
    }
    return $map
}

function Format-ComposeEnvValue {
    param([AllowEmptyString()][string]$Value)
    if ([string]::IsNullOrEmpty($Value)) {
        return ""
    }
    if ($Value.IndexOfAny([char[]]@([char]0, [char]10, [char]13)) -ge 0) {
        throw "Cannot serialize value containing newline or NUL control characters."
    }
    if ($Value -match '^[A-Za-z0-9._/:,@+-]+$') {
        return $Value
    }
    if (-not $Value.Contains("'")) {
        return "'$Value'"
    }
    $escaped = $Value.Replace('\', '\\').Replace('"', '\"').Replace('$', '$$')
    return '"' + $escaped + '"'
}

function Format-AllowedRecipientsCsv {
    param([string]$Csv, [bool]$Required)
    if ([string]::IsNullOrWhiteSpace($Csv)) {
        if ($Required) {
            throw "Validation failed: -AllowedRecipients is MANDATORY and non-empty when -SmtpMode brevo is selected."
        }
        return ""
    }
    $items = @($Csv.Split(',') | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($items.Count -eq 0) {
        if ($Required) {
            throw "Validation failed: -AllowedRecipients did not contain any valid recipient email."
        }
        return ""
    }
    $seen = New-Object System.Collections.Generic.HashSet[string]
    $normalized = New-Object System.Collections.Generic.List[string]
    foreach ($addr in $items) {
        Test-ValidPublicEmail -KeyName "NOTIFY_MAIL_ALLOWED_RECIPIENTS" -Value $addr
        if ($seen.Add($addr)) {
            $normalized.Add($addr)
        }
    }
    return ($normalized -join ",")
}

function Format-AuthorizedClosureIds {
    param([string]$Csv, [bool]$Enabled)
    if (-not $Enabled) {
        return ""
    }
    if ([string]::IsNullOrWhiteSpace($Csv)) {
        throw "Validation failed: -AuthorizedClosureIds must be non-empty when -EnableDemoClosures is true."
    }
    $seen = New-Object System.Collections.Generic.HashSet[long]
    $ids = New-Object System.Collections.Generic.List[string]
    foreach ($raw in $Csv.Split(',')) {
        $tok = $raw.Trim()
        if ([string]::IsNullOrEmpty($tok)) { continue }
        [long]$num = 0
        if (-not [long]::TryParse($tok, [ref]$num)) {
            throw "Validation failed: AuthorizedClosureIds contains non-integer token '$tok'."
        }
        if ($num -lt 6) {
            throw "Validation failed: AuthorizedClosureIds must be >= 6 to protect OCI synthetic baseline productions 1..5 (got $num)."
        }
        if (-not $seen.Add($num)) {
            throw "Validation failed: Duplicate production ID in AuthorizedClosureIds ($num)."
        }
        $ids.Add($num.ToString())
    }
    if ($ids.Count -eq 0) {
        throw "Validation failed: AuthorizedClosureIds resolved to an empty list."
    }
    return ($ids -join ",")
}

# --- 1. Path & Precondition Validation ---
Assert-PathOutsideGitRepo -TargetPath $OutputPath
$resolvedOutputPath = [System.IO.Path]::GetFullPath($OutputPath)
$outputParentDir = Split-Path -Parent $resolvedOutputPath

$ociComposePath = Join-Path $PortableDir "oci\compose.oci.yaml"
if (-not (Test-Path -LiteralPath $ociComposePath)) {
    throw "OCI Compose file not found: $ociComposePath"
}

if ([string]::IsNullOrWhiteSpace($SourceEnvPath) -and (-not $GenerateFreshLocalSecrets)) {
    $defaultSourceEnv = Join-Path $PortableDir ".env"
    if (Test-Path -LiteralPath $defaultSourceEnv) {
        $SourceEnvPath = $defaultSourceEnv
    }
}

$sourceMap = @{}
$localSecretSource = "generated-fresh"
if (-not [string]::IsNullOrWhiteSpace($SourceEnvPath)) {
    if (-not (Test-Path -LiteralPath $SourceEnvPath)) {
        throw "SourceEnvPath not found: $SourceEnvPath"
    }
    $sourceMap = Read-DotEnvMap -EnvFilePath $SourceEnvPath
    $localSecretSource = "reused-local-env"
}

function Get-LocalCredential {
    param([string]$Key, [int]$RandomLen = 32, [string]$FallbackDefault = "")
    if ((-not $GenerateFreshLocalSecrets) -and $sourceMap.ContainsKey($Key) -and (-not [string]::IsNullOrWhiteSpace($sourceMap[$Key]))) {
        $candidate = $sourceMap[$Key]
        if ($candidate -notmatch '(?i)(CHANGE_ME|REPLACE_ME)') {
            return $candidate
        }
    }
    if (-not [string]::IsNullOrEmpty($FallbackDefault)) {
        return $FallbackDefault
    }
    return (New-RandomSecret -Length $RandomLen)
}

$pgDb = "eventomax"
$pgUser = Get-LocalCredential -Key "POSTGRES_USER" -FallbackDefault "eventomax_local"
$pgPass = Get-LocalCredential -Key "POSTGRES_PASSWORD" -RandomLen 32
$rmqCookie = Get-LocalCredential -Key "RABBITMQ_ERLANG_COOKIE" -RandomLen 40
$rmqAdminUser = Get-LocalCredential -Key "RABBITMQ_ADMIN_USER" -FallbackDefault "eventomax_admin"
$rmqAdminPass = Get-LocalCredential -Key "RABBITMQ_ADMIN_PASSWORD" -RandomLen 32
$rmqAppUser = Get-LocalCredential -Key "RABBITMQ_APP_USER" -FallbackDefault "eventomax_app"
$rmqAppPass = Get-LocalCredential -Key "RABBITMQ_APP_PASSWORD" -RandomLen 32
$kafkaUiUser = Get-LocalCredential -Key "KAFKA_UI_USER" -FallbackDefault "eventomax_admin"
$kafkaUiPass = Get-LocalCredential -Key "KAFKA_UI_PASSWORD" -RandomLen 32

if ($sourceMap.ContainsKey("ENTRA_ISSUER_URI") -and (-not [string]::IsNullOrWhiteSpace($sourceMap["ENTRA_ISSUER_URI"]))) {
    $EntraIssuerUri = $sourceMap["ENTRA_ISSUER_URI"]
}
if ($sourceMap.ContainsKey("ENTRA_AUDIENCE") -and (-not [string]::IsNullOrWhiteSpace($sourceMap["ENTRA_AUDIENCE"]))) {
    $EntraAudience = $sourceMap["ENTRA_AUDIENCE"]
}
Test-NoPlaceholderOrControlChars -KeyName "ENTRA_ISSUER_URI" -Value $EntraIssuerUri
Test-ValidGuid -KeyName "ENTRA_AUDIENCE" -Value $EntraAudience

# --- 2. Microsoft Graph Validation ---
$graphEnabled = "false"
$graphTenantId = ""
$graphClientId = ""
$graphClientSecret = ""
$graphSpId = ""
$graphOrgRoleId = ""

if (-not $DisableGraph) {
    if ([string]::IsNullOrWhiteSpace($GraphJsonPath)) {
        throw "Provide -GraphJsonPath <private graph.json> to enable Microsoft Graph, or pass -DisableGraph explicitly."
    }
    if (-not (Test-Path -LiteralPath $GraphJsonPath)) {
        throw "GraphJsonPath not found: $GraphJsonPath"
    }
    $graphObj = Get-Content -LiteralPath $GraphJsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $reqGraph = @(
        "EVENTOMAX_GRAPH_TENANT_ID",
        "EVENTOMAX_GRAPH_CLIENT_ID",
        "EVENTOMAX_GRAPH_CLIENT_SECRET",
        "EVENTOMAX_GRAPH_SERVICE_PRINCIPAL_ID",
        "EVENTOMAX_GRAPH_ORGANIZER_ROLE_ID"
    )
    foreach ($k in $reqGraph) {
        if (-not ($graphObj.PSObject.Properties.Name -contains $k)) {
            throw "Validation failed: Graph JSON missing required property '$k'."
        }
    }
    $graphTenantId = [string]$graphObj.EVENTOMAX_GRAPH_TENANT_ID
    $graphClientId = [string]$graphObj.EVENTOMAX_GRAPH_CLIENT_ID
    $graphClientSecret = [string]$graphObj.EVENTOMAX_GRAPH_CLIENT_SECRET
    $graphSpId = [string]$graphObj.EVENTOMAX_GRAPH_SERVICE_PRINCIPAL_ID
    $graphOrgRoleId = [string]$graphObj.EVENTOMAX_GRAPH_ORGANIZER_ROLE_ID

    Test-ValidGuid -KeyName "EVENTOMAX_GRAPH_TENANT_ID" -Value $graphTenantId
    Test-ValidGuid -KeyName "EVENTOMAX_GRAPH_CLIENT_ID" -Value $graphClientId
    Test-NoPlaceholderOrControlChars -KeyName "EVENTOMAX_GRAPH_CLIENT_SECRET" -Value $graphClientSecret
    Test-ValidGuid -KeyName "EVENTOMAX_GRAPH_SERVICE_PRINCIPAL_ID" -Value $graphSpId
    Test-ValidGuid -KeyName "EVENTOMAX_GRAPH_ORGANIZER_ROLE_ID" -Value $graphOrgRoleId

    if ($EntraIssuerUri -notmatch [regex]::Escape($graphTenantId.Trim())) {
        throw "Validation failed: EVENTOMAX_GRAPH_TENANT_ID does not match ENTRA_ISSUER_URI tenant."
    }
    $graphEnabled = "true"
}

# --- 3. SMTP Mode Validation (Brevo vs Mailpit) ---
$smtpHost = "mailpit"
$smtpPort = "1025"
$smtpUser = ""
$smtpPass = ""
$smtpAuth = "false"
$smtpStartTls = "false"
$smtpStartTlsReq = "false"
$smtpTimeoutMs = "5000"
$mailFrom = "no-reply@eventomax.local"
$mailFromName = "EventoMax Notificaciones (Local)"
$normalizedAllowed = ""

if ($SmtpMode -eq "brevo") {
    if ([string]::IsNullOrWhiteSpace($SmtpJsonPath)) {
        throw "Provide -SmtpJsonPath <private smtp.json> when -SmtpMode brevo is selected."
    }
    if (-not (Test-Path -LiteralPath $SmtpJsonPath)) {
        throw "SmtpJsonPath not found: $SmtpJsonPath"
    }
    $smtpObj = Get-Content -LiteralPath $SmtpJsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $reqSmtp = @("SMTP_HOST", "SMTP_PORT", "SMTP_USERNAME", "SMTP_PASSWORD", "NOTIFY_MAIL_FROM", "NOTIFY_MAIL_FROM_NAME")
    foreach ($k in $reqSmtp) {
        if (-not ($smtpObj.PSObject.Properties.Name -contains $k)) {
            throw "Validation failed: SMTP JSON missing required property '$k'."
        }
    }
    $smtpHost = ([string]$smtpObj.SMTP_HOST).Trim()
    $smtpPortRaw = ([string]$smtpObj.SMTP_PORT).Trim()
    $smtpUser = ([string]$smtpObj.SMTP_USERNAME).Trim()
    $smtpPass = [string]$smtpObj.SMTP_PASSWORD
    $mailFrom = ([string]$smtpObj.NOTIFY_MAIL_FROM).Trim()
    $mailFromName = ([string]$smtpObj.NOTIFY_MAIL_FROM_NAME).Trim()

    Test-ValidPublicSmtpHost -HostValue $smtpHost
    [int]$portNum = 0
    if (-not [int]::TryParse($smtpPortRaw, [ref]$portNum) -or ($portNum -ne 587 -and $portNum -ne 2525)) {
        throw "Validation failed: SMTP_PORT must be 587 or 2525 (STARTTLS submission port) in Brevo mode."
    }
    $smtpPort = $portNum.ToString()
    Test-NoPlaceholderOrControlChars -KeyName "SMTP_USERNAME" -Value $smtpUser
    Test-NoPlaceholderOrControlChars -KeyName "SMTP_PASSWORD" -Value $smtpPass
    Test-ValidPublicEmail -KeyName "NOTIFY_MAIL_FROM" -Value $mailFrom
    Test-NoPlaceholderOrControlChars -KeyName "NOTIFY_MAIL_FROM_NAME" -Value $mailFromName

    $smtpAuth = "true"
    $smtpStartTls = "true"
    $smtpStartTlsReq = "true"
    $smtpTimeoutMs = "15000"
    $normalizedAllowed = Format-AllowedRecipientsCsv -Csv $AllowedRecipients -Required $true
} else {
    $normalizedAllowed = Format-AllowedRecipientsCsv -Csv $AllowedRecipients -Required $false
}

# --- 4. Closure Worker Cohort Validation ---
$normalizedCohort = Format-AuthorizedClosureIds -Csv $AuthorizedClosureIds -Enabled $EnableDemoClosures
$closureWorkerEnabled = if ($EnableDemoClosures) { "true" } else { "false" }
$closureDispatchEnabled = if ($EnableDemoClosures) { "true" } else { "false" }

# --- 5. Assemble Private .env.demo (ZERO secrets ever printed) ---
$envLines = @(
    "# ==============================================================================",
    "# EventoMax EFT — Private Demo Environment File (.env.demo)",
    "# CONFIDENTIAL: Never commit to Git, never publish inside OCI artifacts.",
    "# ==============================================================================",
    "",
    "# --- PostgreSQL 16 (Local Container) ---",
    "POSTGRES_DB=$(Format-ComposeEnvValue $pgDb)",
    "POSTGRES_USER=$(Format-ComposeEnvValue $pgUser)",
    "POSTGRES_PASSWORD=$(Format-ComposeEnvValue $pgPass)",
    "DB_USER=$(Format-ComposeEnvValue $pgUser)",
    "DB_PASSWORD=$(Format-ComposeEnvValue $pgPass)",
    "",
    "# --- RabbitMQ 2-Node Cluster (Local Containers) ---",
    "RABBITMQ_ERLANG_COOKIE=$(Format-ComposeEnvValue $rmqCookie)",
    "RABBITMQ_ADMIN_USER=$(Format-ComposeEnvValue $rmqAdminUser)",
    "RABBITMQ_ADMIN_PASSWORD=$(Format-ComposeEnvValue $rmqAdminPass)",
    "RABBITMQ_APP_USER=$(Format-ComposeEnvValue $rmqAppUser)",
    "RABBITMQ_APP_PASSWORD=$(Format-ComposeEnvValue $rmqAppPass)",
    "RABBITMQ_USERNAME=$(Format-ComposeEnvValue $rmqAppUser)",
    "RABBITMQ_PASSWORD=$(Format-ComposeEnvValue $rmqAppPass)",
    "",
    "# --- Kafka UI (Local LOGIN_FORM) ---",
    "SPRING_SECURITY_USER_NAME=$(Format-ComposeEnvValue $kafkaUiUser)",
    "SPRING_SECURITY_USER_PASSWORD=$(Format-ComposeEnvValue $kafkaUiPass)",
    "",
    "# --- Microsoft Entra ID (Real JWT Validation) ---",
    "ENTRA_ISSUER_URI=$(Format-ComposeEnvValue $EntraIssuerUri)",
    "ENTRA_AUDIENCE=$(Format-ComposeEnvValue $EntraAudience)",
    "",
    "# --- Microsoft Graph (Read-Only Directory Resolution) ---",
    "EVENTOMAX_GRAPH_ENABLED=$graphEnabled",
    "EVENTOMAX_GRAPH_TENANT_ID=$(Format-ComposeEnvValue $graphTenantId)",
    "EVENTOMAX_GRAPH_CLIENT_ID=$(Format-ComposeEnvValue $graphClientId)",
    "EVENTOMAX_GRAPH_CLIENT_SECRET=$(Format-ComposeEnvValue $graphClientSecret)",
    "EVENTOMAX_GRAPH_SERVICE_PRINCIPAL_ID=$(Format-ComposeEnvValue $graphSpId)",
    "EVENTOMAX_GRAPH_ORGANIZER_ROLE_ID=$(Format-ComposeEnvValue $graphOrgRoleId)",
    "",
    "# --- Async Messaging & Durable Closure Policy (OCI Synthetic Baseline 1..5 Protected) ---",
    "KAFKA_OUTBOX_RELAY_ENABLED=true",
    "SPRING_RABBITMQ_LISTENER_SIMPLE_AUTO_STARTUP=true",
    "NOTIFY_CLOSURE_WORKER_ENABLED=$closureWorkerEnabled",
    "NOTIFY_CLOSURE_GENERATION_ENABLED=true",
    "NOTIFY_CLOSURE_DISPATCH_ENABLED=$closureDispatchEnabled",
    "NOTIFY_CLOSURE_AUTHORIZED_PRODUCTIONS=$(Format-ComposeEnvValue $normalizedCohort)",
    "",
    "# --- Notify Email Transport ($SmtpMode) ---",
    "SMTP_HOST=$(Format-ComposeEnvValue $smtpHost)",
    "SMTP_PORT=$smtpPort",
    "SMTP_USERNAME=$(Format-ComposeEnvValue $smtpUser)",
    "SMTP_PASSWORD=$(Format-ComposeEnvValue $smtpPass)",
    "SMTP_AUTH=$smtpAuth",
    "SMTP_STARTTLS=$smtpStartTls",
    "SMTP_STARTTLS_REQUIRED=$smtpStartTlsReq",
    "SMTP_TIMEOUT_MS=$smtpTimeoutMs",
    "NOTIFY_MAIL_FROM=$(Format-ComposeEnvValue $mailFrom)",
    "NOTIFY_MAIL_FROM_NAME=$(Format-ComposeEnvValue $mailFromName)",
    "NOTIFY_MAIL_ALLOWED_RECIPIENTS=$(Format-ComposeEnvValue $normalizedAllowed)"
)

if (-not (Test-Path -LiteralPath $outputParentDir)) {
    New-Item -ItemType Directory -Path $outputParentDir -Force | Out-Null
}

$tmpPath = Join-Path $outputParentDir (".env.demo.tmp." + [Guid]::NewGuid().ToString("N"))
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

try {
    [System.IO.File]::WriteAllText($tmpPath, (($envLines -join "`n") + "`n"), $utf8NoBom)
    Set-OwnerOnlyAcl -FilePath $tmpPath

    # Validate generated file against compose.oci.yaml BEFORE committing atomic replace.
    & docker compose --env-file $tmpPath -f $ociComposePath config --quiet
    if ($LASTEXITCODE -ne 0) {
        throw "Docker Compose validation failed against '$ociComposePath' (exit=$LASTEXITCODE)."
    }

    Move-Item -LiteralPath $tmpPath -Destination $resolvedOutputPath -Force
    Set-OwnerOnlyAcl -FilePath $resolvedOutputPath
} finally {
    if (Test-Path -LiteralPath $tmpPath) {
        Remove-Item -LiteralPath $tmpPath -Force -ErrorAction SilentlyContinue
    }
}

$recipientCount = if ([string]::IsNullOrWhiteSpace($normalizedAllowed)) { 0 } else { $normalizedAllowed.Split(',').Count }
$cohortCount = if ([string]::IsNullOrWhiteSpace($normalizedCohort)) { 0 } else { $normalizedCohort.Split(',').Count }

Write-Host "[generate-demo-env] SUCCESS: Generated private .env.demo atomically with owner-only ACL."
Write-Host "[generate-demo-env] OutputPath              : $resolvedOutputPath"
Write-Host "[generate-demo-env] LocalCredentialsSource  : $localSecretSource"
Write-Host "[generate-demo-env] MicrosoftGraphEnabled   : $graphEnabled"
Write-Host "[generate-demo-env] SmtpMode                : $SmtpMode (host=$smtpHost, port=$smtpPort, starttls_required=$smtpStartTlsReq)"
Write-Host "[generate-demo-env] AllowedRecipientsCount  : $recipientCount (values redacted)"
Write-Host "[generate-demo-env] DemoClosuresEnabled     : $closureWorkerEnabled (cohort_ids_count=$cohortCount, min_id>=6)"
Write-Host "[generate-demo-env] ComposeValidation       : PASS (compose.oci.yaml config --quiet exit=0)"
Write-Host "[generate-demo-env] SecretsPrinted          : 0"
