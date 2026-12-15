[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$GraphJsonPath,

    [string]$PortableDir,

    [string]$ExpectedTenantId = "f191bdc8-7926-4722-9ec0-cba663701940"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$scriptDir = if (-not [string]::IsNullOrWhiteSpace($PSScriptRoot)) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
if ([string]::IsNullOrWhiteSpace($PortableDir)) {
    $PortableDir = Split-Path -Parent $scriptDir
}

# ==============================================================================
# Safe Private Microsoft Graph Importer for EventoMax Portable (.env)
# - Reads private graph.json internally; NEVER prints or logs any secret values.
# - Validates all 5 required keys, GUID formats, expected Tenant ID, no placeholders.
# - Preserves all existing .env local passwords, backup paths, and flags.
# - Deduplicates Graph keys, escapes special chars per Docker Compose dotenv rules.
# - Restricts file ACL to current user BEFORE writing secrets, validates via
#   `docker compose config --quiet` BEFORE atomic replacement, and removes temp files.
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

function Format-ComposeDotEnvValue {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Value
    )
    if ($Value -match '^[A-Za-z0-9._:/@-]+$') {
        return $Value
    }
    if (-not $Value.Contains("'")) {
        return "'$Value'"
    }
    $escaped = $Value.Replace('\', '\\').Replace('"', '\"').Replace('$', '\$')
    return "`"$escaped`""
}

# 1. Verify private graph.json exists.
if (-not (Test-Path -LiteralPath $GraphJsonPath -PathType Leaf)) {
    throw "Private Graph configuration file not found: $GraphJsonPath"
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

# 2. Parse graph.json privately without echoing any content.
try {
    $rawJson = [System.IO.File]::ReadAllText((Resolve-Path -LiteralPath $GraphJsonPath).Path, [System.Text.Encoding]::UTF8)
    $graphObj = $rawJson | ConvertFrom-Json
} catch {
    throw "Failed to parse JSON file '$GraphJsonPath': invalid JSON syntax."
} finally {
    $rawJson = $null
}

if ($null -eq $graphObj) {
    throw "Parsed Graph JSON is empty."
}

# 3. Validate all 5 required keys, GUID formats, non-placeholder values, and expected Tenant ID.
$requiredKeys = @(
    "EVENTOMAX_GRAPH_TENANT_ID",
    "EVENTOMAX_GRAPH_CLIENT_ID",
    "EVENTOMAX_GRAPH_CLIENT_SECRET",
    "EVENTOMAX_GRAPH_SERVICE_PRINCIPAL_ID",
    "EVENTOMAX_GRAPH_ORGANIZER_ROLE_ID"
)
$guidKeys = @(
    "EVENTOMAX_GRAPH_TENANT_ID",
    "EVENTOMAX_GRAPH_CLIENT_ID",
    "EVENTOMAX_GRAPH_SERVICE_PRINCIPAL_ID",
    "EVENTOMAX_GRAPH_ORGANIZER_ROLE_ID"
)
$guidPattern = '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'

$validatedValues = @{}
$propNames = @($graphObj.PSObject.Properties.Name)

foreach ($key in $requiredKeys) {
    if ($propNames -notcontains $key) {
        throw "Validation failed: required property '$key' is missing from Graph JSON."
    }
    $valObj = $graphObj.$key
    if ($null -eq $valObj -or ($valObj -isnot [string])) {
        throw "Validation failed: property '$key' must be a non-empty string."
    }
    $val = if ($key -eq "EVENTOMAX_GRAPH_CLIENT_SECRET") { $valObj } else { $valObj.Trim() }
    Test-NoPlaceholderOrControlChars -KeyName $key -Value $val

    if ($guidKeys -contains $key) {
        if ($val -notmatch $guidPattern) {
            throw "Validation failed: property '$key' is not a valid GUID."
        }
        $val = $val.ToLowerInvariant()
    } else {
        if ($val.Length -lt 8) {
            throw "Validation failed: '$key' length is unexpectedly short."
        }
    }
    $validatedValues[$key] = $val
}

if ($validatedValues["EVENTOMAX_GRAPH_TENANT_ID"] -ne $ExpectedTenantId.ToLowerInvariant()) {
    throw "Validation failed: EVENTOMAX_GRAPH_TENANT_ID does not match the expected EventoMax tenant."
}

Write-Host "[import-graph] Validated all 5 required Microsoft Graph properties (GUIDs and Tenant ID verified; values redacted)."

# 4. Build merged .env lines preserving ALL existing non-Graph keys and deduplicating Graph keys.
$managedKeys = @(
    "PRODUCTIONS_GRAPH_ENABLED",
    "AUDIT_GRAPH_ENABLED",
    "EVENTOMAX_GRAPH_TENANT_ID",
    "EVENTOMAX_GRAPH_CLIENT_ID",
    "EVENTOMAX_GRAPH_CLIENT_SECRET",
    "EVENTOMAX_GRAPH_SERVICE_PRINCIPAL_ID",
    "EVENTOMAX_GRAPH_ORGANIZER_ROLE_ID"
)

$newGraphLines = [ordered]@{
    "PRODUCTIONS_GRAPH_ENABLED"            = "true"
    "AUDIT_GRAPH_ENABLED"                  = "true"
    "EVENTOMAX_GRAPH_TENANT_ID"            = (Format-ComposeDotEnvValue -Value $validatedValues["EVENTOMAX_GRAPH_TENANT_ID"])
    "EVENTOMAX_GRAPH_CLIENT_ID"            = (Format-ComposeDotEnvValue -Value $validatedValues["EVENTOMAX_GRAPH_CLIENT_ID"])
    "EVENTOMAX_GRAPH_CLIENT_SECRET"        = (Format-ComposeDotEnvValue -Value $validatedValues["EVENTOMAX_GRAPH_CLIENT_SECRET"])
    "EVENTOMAX_GRAPH_SERVICE_PRINCIPAL_ID" = (Format-ComposeDotEnvValue -Value $validatedValues["EVENTOMAX_GRAPH_SERVICE_PRINCIPAL_ID"])
    "EVENTOMAX_GRAPH_ORGANIZER_ROLE_ID"    = (Format-ComposeDotEnvValue -Value $validatedValues["EVENTOMAX_GRAPH_ORGANIZER_ROLE_ID"])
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
            $mergedLines.Add("$matchedKey=$($newGraphLines[$matchedKey])")
        } else {
            $dedupCount++
        }
    } else {
        $mergedLines.Add($line)
    }
}

# Append any managed Graph keys that were not present in the existing .env.
$missingToAppend = @($managedKeys | Where-Object { -not $insertedKeys.Contains($_) })
if ($missingToAppend.Count -gt 0) {
    if ($mergedLines.Count -gt 0 -and -not [string]::IsNullOrWhiteSpace($mergedLines[$mergedLines.Count - 1])) {
        $mergedLines.Add("")
    }
    foreach ($k in $missingToAppend) {
        $mergedLines.Add("$k=$($newGraphLines[$k])")
    }
}

# 5. Create locked temp file, write merged content, validate via `docker compose config --quiet`
#    BEFORE atomically replacing .env. Original .env stays untouched if validation fails.
$tmpPath = Join-Path $resolvedPortableDir (".env.tmp." + [guid]::NewGuid().ToString("N"))
$bakPath = $null
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

try {
    # Create empty file and lock ACL to current user BEFORE writing secrets.
    [System.IO.File]::WriteAllBytes($tmpPath, [byte[]]@())
    Set-OwnerOnlyAcl -FilePath $tmpPath
    [System.IO.File]::WriteAllLines($tmpPath, $mergedLines, $utf8NoBom)

    # Validate candidate .env with Docker Compose without printing any rendered output.
    & docker compose -f $composePath --env-file $tmpPath config --quiet 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw "Docker Compose validation failed for candidate .env (exit=$LASTEXITCODE). Original .env was preserved untouched."
    }

    # Atomic replace (compatible with both PowerShell 7+ and Windows PowerShell 5.1).
    if ($PSVersionTable.PSVersion.Major -ge 7) {
        [System.IO.File]::Move($tmpPath, $envPath, $true)
    } else {
        $bakPath = Join-Path $resolvedPortableDir (".env.bak." + [guid]::NewGuid().ToString("N"))
        [System.IO.File]::Replace($tmpPath, $envPath, $bakPath)
    }
    Set-OwnerOnlyAcl -FilePath $envPath

    # Final quiet validation against the live .env path.
    & docker compose -f $composePath --env-file $envPath config --quiet 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw "Post-replace Docker Compose validation failed (exit=$LASTEXITCODE)."
    }
} finally {
    if (Test-Path -LiteralPath $tmpPath) {
        Remove-Item -LiteralPath $tmpPath -Force -ErrorAction SilentlyContinue
    }
    if ($null -ne $bakPath -and (Test-Path -LiteralPath $bakPath)) {
        Remove-Item -LiteralPath $bakPath -Force -ErrorAction SilentlyContinue
    }
    $validatedValues.Clear()
    $newGraphLines.Clear()
    $mergedLines.Clear()
}

Write-Host "[import-graph] Updated '$envPath' atomically with owner-only ACL (deduplicated=$dedupCount)."
Write-Host "[import-graph] Enabled PRODUCTIONS_GRAPH_ENABLED=true and AUDIT_GRAPH_ENABLED=true."
Write-Host "[import-graph] Docker Compose validation passed (config --quiet exit=0). No secrets were printed."
Write-Host "[import-graph] Existing local PostgreSQL, RabbitMQ, Kafka UI credentials and BACKUP_DIR were preserved."
