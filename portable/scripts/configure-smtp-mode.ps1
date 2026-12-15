[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("mailpit", "real")]
    [string]$Mode,

    [string]$SmtpJsonPath,

    [string]$AllowedRecipients,

    [switch]$AllowUnrestrictedRecipients,

    [string]$PortableDir
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$scriptDir = if (-not [string]::IsNullOrWhiteSpace($PSScriptRoot)) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
if ([string]::IsNullOrWhiteSpace($PortableDir)) {
    $PortableDir = Split-Path -Parent $scriptDir
}

# ==============================================================================
# Safe SMTP Mode Switcher for EventoMax Portable (.env)
# - Supports `-Mode mailpit` (default safe local rehearsal, zero external emails)
#   and `-Mode real -SmtpJsonPath <private smtp.json>` (Brevo SMTP + STARTTLS).
# - NEVER prints or logs SMTP credentials, passwords, or private addresses.
# - Preserves PostgreSQL, RabbitMQ, Kafka UI, Entra ID, Microsoft Graph,
#   BACKUP_DIR, and closure worker safety flags untouched.
# - Restricts temp/.env ACL to current user, validates via `docker compose config
#   --quiet` BEFORE and AFTER atomic replacement, and rolls back on any error.
# ==============================================================================

function Set-OwnerOnlyAcl {
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath
    )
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
            # Ignore unresolvable SIDs cleanly; explicit grant remains restricted to current user.
        }
    }
}

function Test-NoPlaceholderOrControlChars {
    param(
        [string]$KeyName,
        [string]$Value
    )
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

function Test-ValidPublicEmail {
    param(
        [string]$KeyName,
        [string]$Value
    )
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
        throw "Validation failed: '$KeyName' must use a real public domain in real SMTP mode."
    }
}

function Test-ValidPublicSmtpHost {
    param(
        [string]$HostValue
    )
    Test-NoPlaceholderOrControlChars -KeyName "SMTP_HOST" -Value $HostValue
    $h = $HostValue.Trim().ToLowerInvariant()
    if ($h -eq 'localhost' -or $h -eq 'mailpit' -or $h.EndsWith('.local') -or $h.EndsWith('.invalid') -or $h.EndsWith('.internal')) {
        throw "Validation failed: SMTP_HOST cannot point to a local/non-routable host in real mode."
    }
    if ($h -match '^[0-9.]+$' -or $h.Contains(':')) {
        throw "Validation failed: SMTP_HOST must be a DNS hostname (for TLS certificate validation), not an IP literal."
    }
    if ($h -notmatch '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,}$') {
        throw "Validation failed: SMTP_HOST is not a valid FQDN."
    }
}

function Format-ComposeDotEnvValue {
    param(
        [AllowEmptyString()]
        [string]$Value
    )
    if ([string]::IsNullOrEmpty($Value)) {
        return ""
    }
    if ($Value -match '^[A-Za-z0-9._:/@,-]+$') {
        return $Value
    }
    if (-not $Value.Contains("'")) {
        return "'$Value'"
    }
    $escaped = $Value.Replace('\', '\\').Replace('"', '\"').Replace('$', '$$')
    return "`"$escaped`""
}

$resolvedPortableDir = (Resolve-Path -LiteralPath $PortableDir).Path
$composePath = Join-Path $resolvedPortableDir "compose.yaml"
$envPath = Join-Path $resolvedPortableDir ".env"

if (-not (Test-Path -LiteralPath $composePath -PathType Leaf)) {
    throw "compose.yaml not found in PortableDir: $resolvedPortableDir"
}
if (-not (Test-Path -LiteralPath $envPath -PathType Leaf)) {
    throw "Existing portable .env not found at '$envPath'. Run prepare-env.ps1 first so local credentials are preserved."
}

$managedKeys = @(
    "EVENTOMAX_NOTIFY_EMAIL_PROVIDER",
    "SMTP_HOST",
    "SMTP_PORT",
    "SMTP_USERNAME",
    "SMTP_PASSWORD",
    "SMTP_AUTH",
    "SMTP_STARTTLS",
    "SMTP_STARTTLS_REQUIRED",
    "SMTP_TIMEOUT_MS",
    "NOTIFY_MAIL_FROM",
    "NOTIFY_MAIL_FROM_NAME",
    "NOTIFY_MAIL_ALLOWED_RECIPIENTS",
    "EVENTOMAX_DEFAULT_RECIPIENT_EMAIL"
)

$newSmtpLines = [ordered]@{}
$allowedCount = 0

if ($Mode -eq "mailpit") {
    if (-not [string]::IsNullOrWhiteSpace($SmtpJsonPath)) {
        Write-Warning "[configure-smtp] -SmtpJsonPath is ignored in '-Mode mailpit'."
    }
    $newSmtpLines["EVENTOMAX_NOTIFY_EMAIL_PROVIDER"]   = "smtp"
    $newSmtpLines["SMTP_HOST"]                         = "mailpit"
    $newSmtpLines["SMTP_PORT"]                         = "1025"
    $newSmtpLines["SMTP_USERNAME"]                     = ""
    $newSmtpLines["SMTP_PASSWORD"]                     = ""
    $newSmtpLines["SMTP_AUTH"]                         = "false"
    $newSmtpLines["SMTP_STARTTLS"]                     = "false"
    $newSmtpLines["SMTP_STARTTLS_REQUIRED"]            = "false"
    $newSmtpLines["SMTP_TIMEOUT_MS"]                   = "5000"
    $newSmtpLines["NOTIFY_MAIL_FROM"]                  = "no-reply@eventomax.local"
    $newSmtpLines["NOTIFY_MAIL_FROM_NAME"]             = (Format-ComposeDotEnvValue -Value "EventoMax Notificaciones (Local)")
    $newSmtpLines["NOTIFY_MAIL_ALLOWED_RECIPIENTS"]    = ""
    $newSmtpLines["EVENTOMAX_DEFAULT_RECIPIENT_EMAIL"] = ""
    Write-Host "[configure-smtp] Preparing safe LOCAL Mailpit mode (mailpit:1025, zero external emails)."
} else {
    if ([string]::IsNullOrWhiteSpace($SmtpJsonPath)) {
        throw "'-Mode real' requires '-SmtpJsonPath <path to private smtp.json>'."
    }
    if (-not (Test-Path -LiteralPath $SmtpJsonPath -PathType Leaf)) {
        throw "Private SMTP configuration file not found: $SmtpJsonPath"
    }

    try {
        $rawJson = [System.IO.File]::ReadAllText((Resolve-Path -LiteralPath $SmtpJsonPath).Path, [System.Text.Encoding]::UTF8)
        $smtpObj = $rawJson | ConvertFrom-Json
    } catch {
        throw "Failed to parse SMTP JSON file '$SmtpJsonPath': invalid JSON syntax."
    } finally {
        $rawJson = $null
    }

    if ($null -eq $smtpObj) {
        throw "Parsed SMTP JSON is empty."
    }

    $requiredKeys = @(
        "SMTP_HOST",
        "SMTP_PORT",
        "SMTP_USERNAME",
        "SMTP_PASSWORD",
        "NOTIFY_MAIL_FROM",
        "NOTIFY_MAIL_FROM_NAME"
    )
    $propNames = @($smtpObj.PSObject.Properties.Name)
    $vals = @{}

    foreach ($k in $requiredKeys) {
        if ($propNames -notcontains $k) {
            throw "Validation failed: required property '$k' is missing from SMTP JSON."
        }
        $rawVal = $smtpObj.$k
        if ($null -eq $rawVal) {
            throw "Validation failed: property '$k' is null."
        }
        if ($k -eq "SMTP_PORT") {
            $portStr = ([string]$rawVal).Trim()
            if ($portStr -notmatch '^\d+$') {
                throw "Validation failed: SMTP_PORT must be a numeric port."
            }
            $portNum = [int]$portStr
            if ($portNum -notin @(587, 2525)) {
                throw "Validation failed: SMTP_PORT must be 587 or 2525 (STARTTLS required by Notify; implicit SSL 465 and local 1025 are not allowed in real mode)."
            }
            $vals[$k] = [string]$portNum
        } else {
            if ($rawVal -isnot [string]) {
                throw "Validation failed: property '$k' must be a string."
            }
            $v = if ($k -eq "SMTP_PASSWORD") { $rawVal } else { $rawVal.Trim() }
            Test-NoPlaceholderOrControlChars -KeyName $k -Value $v
            $vals[$k] = $v
        }
    }

    Test-ValidPublicSmtpHost -HostValue $vals["SMTP_HOST"]
    Test-ValidPublicEmail -KeyName "NOTIFY_MAIL_FROM" -Value $vals["NOTIFY_MAIL_FROM"]
    if ($vals["SMTP_PASSWORD"].Length -lt 8) {
        throw "Validation failed: SMTP_PASSWORD length is unexpectedly short."
    }

    $normalizedAllowed = ""
    if ([string]::IsNullOrWhiteSpace($AllowedRecipients)) {
        if (-not $AllowUnrestrictedRecipients) {
            throw "Validation failed: '-Mode real' requires a non-empty '-AllowedRecipients' list for safe initial activation (or pass '-AllowUnrestrictedRecipients' explicitly for an authorized multi-user demo)."
        }
    } else {
        $entries = New-Object System.Collections.Generic.List[string]
        foreach ($part in ($AllowedRecipients -split ',')) {
            $clean = $part.Trim()
            if ([string]::IsNullOrWhiteSpace($clean)) { continue }
            Test-ValidPublicEmail -KeyName "AllowedRecipients" -Value $clean
            $lower = $clean.ToLowerInvariant()
            if (-not $entries.Contains($lower)) {
                $entries.Add($lower)
            }
        }
        if ($entries.Count -eq 0) {
            throw "Validation failed: -AllowedRecipients was provided but contained no valid email addresses."
        }
        $allowedCount = $entries.Count
        $normalizedAllowed = ($entries -join ",")
    }

    $newSmtpLines["EVENTOMAX_NOTIFY_EMAIL_PROVIDER"]   = "smtp"
    $newSmtpLines["SMTP_HOST"]                         = (Format-ComposeDotEnvValue -Value $vals["SMTP_HOST"].ToLowerInvariant())
    $newSmtpLines["SMTP_PORT"]                         = $vals["SMTP_PORT"]
    $newSmtpLines["SMTP_USERNAME"]                     = (Format-ComposeDotEnvValue -Value $vals["SMTP_USERNAME"])
    $newSmtpLines["SMTP_PASSWORD"]                     = (Format-ComposeDotEnvValue -Value $vals["SMTP_PASSWORD"])
    $newSmtpLines["SMTP_AUTH"]                         = "true"
    $newSmtpLines["SMTP_STARTTLS"]                     = "true"
    $newSmtpLines["SMTP_STARTTLS_REQUIRED"]            = "true"
    $newSmtpLines["SMTP_TIMEOUT_MS"]                   = "15000"
    $newSmtpLines["NOTIFY_MAIL_FROM"]                  = (Format-ComposeDotEnvValue -Value $vals["NOTIFY_MAIL_FROM"])
    $newSmtpLines["NOTIFY_MAIL_FROM_NAME"]             = (Format-ComposeDotEnvValue -Value $vals["NOTIFY_MAIL_FROM_NAME"])
    $newSmtpLines["NOTIFY_MAIL_ALLOWED_RECIPIENTS"]    = (Format-ComposeDotEnvValue -Value $normalizedAllowed)
    $newSmtpLines["EVENTOMAX_DEFAULT_RECIPIENT_EMAIL"] = ""

    Write-Host ("[configure-smtp] Validated all 6 required SMTP properties (host={0}, port={1}, STARTTLS=required; credentials & sender redacted)." -f $vals["SMTP_HOST"].ToLowerInvariant(), $vals["SMTP_PORT"])
    if ($allowedCount -gt 0) {
        Write-Host "[configure-smtp] Transport recipient allowlist active ($allowedCount authorized recipient(s); values redacted)."
    } else {
        Write-Warning "[configure-smtp] No -AllowedRecipients guard set; Notify will deliver to each production's verified organizer contact."
    }
    $vals.Clear()
}

$existingLines = [System.IO.File]::ReadAllLines($envPath, [System.Text.Encoding]::UTF8)
$mergedLines = New-Object System.Collections.Generic.List[string]
$insertedKeys = New-Object 'System.Collections.Generic.HashSet[string]'
$dedupCount = 0

foreach ($line in $existingLines) {
    $matchedKey = $null
    if ($line -match '^\s*([A-Za-z_][A-Za-z0-9_]*)=') {
        $candidateKey = $Matches[1]
        if ($managedKeys -contains $candidateKey) {
            $matchedKey = $candidateKey
        }
    }

    if ($null -ne $matchedKey) {
        if ($insertedKeys.Add($matchedKey)) {
            $mergedLines.Add("$matchedKey=$($newSmtpLines[$matchedKey])")
        } else {
            $dedupCount++
        }
    } else {
        $mergedLines.Add($line)
    }
}

$missingToAppend = @($managedKeys | Where-Object { -not $insertedKeys.Contains($_) })
if ($missingToAppend.Count -gt 0) {
    if ($mergedLines.Count -gt 0 -and -not [string]::IsNullOrWhiteSpace($mergedLines[$mergedLines.Count - 1])) {
        $mergedLines.Add("")
    }
    foreach ($k in $missingToAppend) {
        $mergedLines.Add("$k=$($newSmtpLines[$k])")
    }
}

$tmpPath = Join-Path $resolvedPortableDir (".env.smtp.tmp." + [guid]::NewGuid().ToString("N"))
$rollbackPath = Join-Path $resolvedPortableDir (".env.smtp.rollback." + [guid]::NewGuid().ToString("N"))
$bakPath = $null
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$replaced = $false

try {
    # Save locked rollback snapshot before touching live .env.
    [System.IO.File]::WriteAllBytes($rollbackPath, [byte[]]@())
    Set-OwnerOnlyAcl -FilePath $rollbackPath
    [System.IO.File]::Copy($envPath, $rollbackPath, $true)
    Set-OwnerOnlyAcl -FilePath $rollbackPath

    # Create locked temp file BEFORE writing candidate secrets.
    [System.IO.File]::WriteAllBytes($tmpPath, [byte[]]@())
    Set-OwnerOnlyAcl -FilePath $tmpPath
    [System.IO.File]::WriteAllLines($tmpPath, $mergedLines, $utf8NoBom)

    # Validate candidate .env via Docker Compose without printing rendered secrets.
    & docker compose -f $composePath --env-file $tmpPath config --quiet 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw "Docker Compose validation failed for candidate .env (exit=$LASTEXITCODE). Original .env was preserved untouched."
    }

    # Atomic replace (PowerShell 7+ and Windows PowerShell 5.1 compatible).
    if ($PSVersionTable.PSVersion.Major -ge 7) {
        [System.IO.File]::Move($tmpPath, $envPath, $true)
    } else {
        $bakPath = Join-Path $resolvedPortableDir (".env.smtp.bak." + [guid]::NewGuid().ToString("N"))
        [System.IO.File]::Replace($tmpPath, $envPath, $bakPath)
    }
    $replaced = $true
    Set-OwnerOnlyAcl -FilePath $envPath

    # Final quiet validation against live .env.
    & docker compose -f $composePath --env-file $envPath config --quiet 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw "Post-replace Docker Compose validation failed (exit=$LASTEXITCODE)."
    }
} catch {
    if ($replaced -and (Test-Path -LiteralPath $rollbackPath)) {
        try {
            [System.IO.File]::Copy($rollbackPath, $envPath, $true)
            Set-OwnerOnlyAcl -FilePath $envPath
            Write-Warning "[configure-smtp] Rolled back '$envPath' to previous state after error."
        } catch {
            Write-Warning "[configure-smtp] Rollback encountered an error; inspect .env integrity manually."
        }
    }
    throw
} finally {
    foreach ($cleanup in @($tmpPath, $rollbackPath, $bakPath)) {
        if ($null -ne $cleanup -and (Test-Path -LiteralPath $cleanup)) {
            Remove-Item -LiteralPath $cleanup -Force -ErrorAction SilentlyContinue
        }
    }
    $newSmtpLines.Clear()
    $mergedLines.Clear()
}

Write-Host "[configure-smtp] Mode '$Mode' applied atomically to '$envPath' with owner-only ACL (deduplicated=$dedupCount)."
Write-Host "[configure-smtp] Docker Compose validation passed (config --quiet exit=0). Zero secrets printed."
Write-Host "[configure-smtp] Preserved PostgreSQL, RabbitMQ, Kafka UI, Graph, BACKUP_DIR, and closure worker flags."
