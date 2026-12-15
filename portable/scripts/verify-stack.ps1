[CmdletBinding()]
param(
    [string]$PortableDir
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$scriptDir = if (-not [string]::IsNullOrWhiteSpace($PSScriptRoot)) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
if ([string]::IsNullOrWhiteSpace($PortableDir)) {
    $PortableDir = Split-Path -Parent $scriptDir
}

$composeFile = Join-Path $PortableDir "compose.yaml"
if (-not (Test-Path -LiteralPath $composeFile)) {
    throw "compose.yaml not found in $PortableDir"
}

Write-Host "=== 1. COMPOSE SERVICES STATUS ==="
$psJson = & docker compose -f $composeFile ps -a --format json
if ($LASTEXITCODE -ne 0) {
    throw "docker compose ps failed."
}
$containers = @()
foreach ($line in $psJson) {
    if (-not [string]::IsNullOrWhiteSpace($line)) {
        $containers += ($line | ConvertFrom-Json)
    }
}

$initJobs = @("db-restore", "notify-restore", "kafka-init", "rabbitmq-init")
$failures = New-Object System.Collections.Generic.List[string]

foreach ($c in ($containers | Sort-Object Service)) {
    $svc = $c.Service
    $state = $c.State
    $health = $c.Health
    $exitCode = $c.ExitCode
    if ($initJobs -contains $svc) {
        $ok = ($state -eq "exited" -and $exitCode -eq 0)
        Write-Host ("  [INIT] {0,-26} state={1,-10} exit={2}" -f $svc, $state, $exitCode)
        if (-not $ok) { $failures.Add("Init job $svc failed (state=$state, exit=$exitCode)") }
    } else {
        $ok = ($state -eq "running" -and $health -eq "healthy")
        Write-Host ("  [SVC ] {0,-26} state={1,-10} health={2}" -f $svc, $state, $health)
        if (-not $ok) { $failures.Add("Service $svc not healthy (state=$state, health=$health)") }
    }
}

Write-Host "`n=== 2. LOOPBACK ENDPOINTS & PORT 8887 GUARD ==="
$port8887 = @(Get-NetTCPConnection -State Listen -LocalPort 8887 -ErrorAction SilentlyContinue)
if ($port8887.Count -gt 0) {
    $failures.Add("Port 8887 has an unexpected listener.")
} else {
    Write-Host "  [OK] Port 8887 is free."
}

$endpoints = @(
    @{ Name = "Edge Proxy /healthz";         Url = "http://127.0.0.1:8888/healthz" },
    @{ Name = "Frontend /index.html";        Url = "http://127.0.0.1:8888/index.html" },
    @{ Name = "Frontend SPA /reports";       Url = "http://127.0.0.1:8888/reports" },
    @{ Name = "BFF /actuator/health";        Url = "http://127.0.0.1:8888/actuator/health" },
    @{ Name = "Swagger UI";                  Url = "http://127.0.0.1:8888/swagger-ui/index.html" },
    @{ Name = "Kafka UI /actuator/health";   Url = "http://127.0.0.1:8888/kafka-ui/actuator/health" },
    @{ Name = "RabbitMQ Management UI";      Url = "http://127.0.0.1:8888/rabbitmq/" },
    @{ Name = "Mailpit /livez";              Url = "http://127.0.0.1:8890/livez" }
)

foreach ($ep in $endpoints) {
    try {
        $resp = Invoke-WebRequest -Uri $ep.Url -UseBasicParsing -TimeoutSec 8
        Write-Host ("  [OK] {0,-28} HTTP {1}" -f $ep.Name, $resp.StatusCode)
    } catch {
        $msg = "Endpoint failed: $($ep.Name) ($($ep.Url)) -> $($_.Exception.Message)"
        Write-Warning $msg
        $failures.Add($msg)
    }
}

Write-Host "`n=== 3. KAFKA TOPICS & ISR (READ-ONLY) ==="
& docker compose -f $composeFile exec -T kafka-1 kafka-topics --bootstrap-server kafka-1:29092 --describe

Write-Host "`n=== 4. RABBITMQ CLUSTER & QUEUES (READ-ONLY) ==="
& docker compose -f $composeFile exec -T rabbitmq-1 rabbitmqctl cluster_status --formatter table
& docker compose -f $composeFile exec -T rabbitmq-1 rabbitmqctl list_queues -p / name messages consumers

Write-Host "`n=== 5. POSTGRESQL AGGREGATE INTEGRITY (NO PII) ==="
$sql = @"
SELECT 'restore_marker' AS metric, status || ':' || left(dump_sha256, 12) AS value FROM public._eventomax_restore_marker
UNION ALL
SELECT 'outbox:' || status, COUNT(*)::text FROM productions.outbox_events GROUP BY status
UNION ALL
SELECT 'productions.productions', COUNT(*)::text FROM productions.productions
UNION ALL
SELECT 'catalog.service', COUNT(*)::text FROM catalog.service
UNION ALL
SELECT 'catalog.equipment', COUNT(*)::text FROM catalog.equipment
UNION ALL
SELECT 'notify.crew_tickets', COUNT(*)::text FROM notify.crew_tickets
UNION ALL
SELECT 'notify.closure_documents', COUNT(*)::text FROM notify.closure_documents
UNION ALL
SELECT 'notify.closure_deliveries', COUNT(*)::text FROM notify.closure_deliveries
UNION ALL
SELECT 'report.report_production_fact', COUNT(*)::text FROM report.report_production_fact
UNION ALL
SELECT 'audit.audit_event', COUNT(*)::text FROM audit.audit_event
UNION ALL
SELECT 'audit.production_timeline_snapshot', COUNT(*)::text FROM audit.production_timeline_snapshot;
"@
$sql | & docker compose -f $composeFile exec -T postgres sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 -At'

Write-Host "`n=== 6. MEMORY & CPU SNAPSHOT (docker stats) ==="
$runningIds = @($containers | Where-Object { $_.State -eq "running" } | ForEach-Object { $_.ID })
if ($runningIds.Count -gt 0) {
    & docker stats --no-stream --format "table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.MemPerc}}" @runningIds
}

if ($failures.Count -gt 0) {
    Write-Host "`n=== VALIDATION FAILED ($($failures.Count) issue(s)) ===" -ForegroundColor Red
    foreach ($f in $failures) { Write-Host "  - $f" -ForegroundColor Red }
    exit 1
}

Write-Host "`n=== ALL STATIC & RUNTIME READ-ONLY CHECKS PASSED ===" -ForegroundColor Green
Write-Host "NOTE: Passing healthchecks/HTTP checks does not replace manual E2E Entra ID login & business flow testing."
