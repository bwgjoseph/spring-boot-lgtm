param([string]$testId)

$startTime = Get-Date
$healthChecks = [System.Collections.Generic.List[hashtable]]::new()
$dataChecks = [System.Collections.Generic.List[hashtable]]::new()

function Add-Result($checks, $name, $status, $details) {
    $checks.Add(@{ Name = $name; Status = $status; Details = $details })
}

# 1. Health Checks
Write-Host "--- Performing Health Checks ---" -ForegroundColor Cyan
$namespace = "monitoring"
$resources = @{
    "spring-boot-app" = "app=spring-boot-app"
    "alloy" = "app.kubernetes.io/name=alloy"
    "prometheus" = "app.kubernetes.io/name=prometheus"
    "loki" = "app.kubernetes.io/instance=loki"
    "tempo" = "app.kubernetes.io/name=tempo"
    "mongodb" = "app.kubernetes.io/name=mongodb"
}

foreach ($key in $resources.Keys) {
    $selector = $resources[$key]
    $pod = kubectl get pods -n $namespace -l $selector -o jsonpath='{.items[0].status.phase}' 2>$null
    if ($pod -eq "Running") {
        Add-Result $healthChecks $key "PASS" "Pod Running"
    } else {
        Add-Result $healthChecks $key "FAIL" "Pod not Running"
    }
}

# 2. Data Verification
$queryPod = kubectl get pods -n monitoring -l app=spring-boot-app -o jsonpath='{.items[0].metadata.name}'
$promSvc = "http://prometheus-server.monitoring.svc.cluster.local:80"

# Auto-detect Loki endpoint (Gateway vs Single Binary)
$hasLokiGateway = kubectl get svc -n monitoring -l "app.kubernetes.io/component=gateway,app.kubernetes.io/name=loki" -o name
if ($hasLokiGateway) {
    $lokiSvc = "http://loki-gateway.monitoring.svc.cluster.local:80"
} else {
    $lokiSvc = "http://loki.monitoring.svc.cluster.local:3100"
}

# Auto-detect Tempo endpoint (Distributed vs Single Binary)
$hasTempoDistributed = kubectl get svc -n monitoring -l "app.kubernetes.io/component=query-frontend,app.kubernetes.io/name=tempo" -o name
if ($hasTempoDistributed) {
    $tempoSvc = "http://tempo-query-frontend.monitoring.svc.cluster.local:3200"
} else {
    $tempoSvc = "http://tempo.monitoring.svc.cluster.local:3200"
}

# Polling function
function Poll-Query($name, $url, $jqFilter) {
    Write-Host "--- Polling $name ---" -ForegroundColor Cyan
    Write-Host "URL: $url" -ForegroundColor Gray

    for ($i = 0; $i -lt 5; $i++) {
        Write-Host "Attempt $($i+1)/5: Querying $name..." -ForegroundColor Gray
        $res = kubectl exec $queryPod -n monitoring -- wget -qO- "$url" 2>$null | jq -r "$jqFilter"

        Write-Host "DEBUG: Raw response (jq filter '$jqFilter'):" -ForegroundColor DarkGray
        Write-Host $res -ForegroundColor DarkGray

        if ($res -and $res -ne "null" -and $res -ne "[]" -and $res -ne "0") {
            Write-Host "Successfully retrieved data from $name." -ForegroundColor Green
            return $res
        }

        Write-Host "Result empty or invalid, retrying in 10s..." -ForegroundColor Yellow
        Start-Sleep -Seconds 10
    }
    return 0
}


Write-Host "--- Starting Data Verification ---" -ForegroundColor Cyan
Start-Sleep -Seconds 30

# Metrics
# Micrometer appends "_total" to counter-type metrics when exporting to Prometheus
# (debezium_total_number_of_events_seen_total), unlike the raw JMX attribute name
# (TotalNumberOfEventsSeen) the Debezium metrics binder reads it from.
$promRes = Poll-Query "Prometheus" "$promSvc/api/v1/query?query=debezium_total_number_of_events_seen_total{context='streaming'}" '.data.result[0].value[1]'
if ($promRes -gt 0) { Add-Result $dataChecks "Prometheus: Debezium CDC Metrics" "PASS" "Events: $promRes" } else { Add-Result $dataChecks "Prometheus: Debezium CDC Metrics" "FAIL" "No events" }

# Logs
$lokiRes = Poll-Query "Loki" "$lokiSvc/loki/api/v1/query_range?query=%7Bservice_name%3D%22spring-boot-app%22%7D%20%7C%3D%20%22$testId%22" '.data.result | length'
if ($lokiRes -gt 0) { Add-Result $dataChecks "Loki: Log Capture" "PASS" "Logs found" } else { Add-Result $dataChecks "Loki: Log Capture" "FAIL" "No logs" }

# Traces
$tempoRes = Poll-Query "Tempo" "$tempoSvc/api/search?tags=service.name=spring-boot-app&limit=1" '.traces | length'
if ($tempoRes -gt 0) { Add-Result $dataChecks "Tempo: Distributed Tracing" "PASS" "Traces found" } else { Add-Result $dataChecks "Tempo: Distributed Tracing" "FAIL" "No traces" }

$healthStatus = if ($healthChecks.Status -contains "FAIL") { "FAIL" } else { "PASS" }
$dataStatus = if ($dataChecks.Status -contains "FAIL") { "FAIL" } else { "PASS" }

$lanes = @(
    @{
        Index = "1"
        Name = "Infrastructure Health"
        Description = "Confirms every component's pod is Running before exercising the data pipeline"
        Status = $healthStatus
        Checks = $healthChecks
    },
    @{
        Index = "2"
        Name = "E2E Data Pipeline"
        Description = "Real traffic (Pokemon API calls + MongoDB writes) through the actual app, verified end-to-end in Prometheus/Loki/Tempo"
        Status = $dataStatus
        Checks = $dataChecks
    }
)

$duration = (Get-Date) - $startTime
$summary = @{
    Timestamp = (Get-Date -Format "yyyy-MM-dd HH:mm:ss")
    Environment = "dev"
    Duration = "{0:mm}m {0:ss}s" -f $duration
}

$reportFile = "verification/reports/e2e-report-$(Get-Date -Format 'yyyyMMdd-HHmmss').html"
$genPath = & ./verification/generate-html-report.ps1 -Title "E2E Observability Verification Report (Test ID: $testId)" -Summary $summary -Lanes $lanes -OutputPath $reportFile -SectionNoun "Sections" -Footer "Generated automatically by the E2E verification suite &bull; Spring Boot 4.0 LGTM Sandbox"
Copy-Item -Path $reportFile -Destination "verification/reports/latest-e2e-report.html" -Force

$overallStatus = if ($healthStatus -eq "FAIL" -or $dataStatus -eq "FAIL") { "FAIL" } else { "PASS" }
Write-Host "`nOverall Status: $overallStatus" -ForegroundColor $(if ($overallStatus -eq "PASS") { "Green" } else { "Red" })
Write-Host "Report generated: $reportFile" -ForegroundColor Cyan

if ($overallStatus -eq "FAIL") { exit 1 }
