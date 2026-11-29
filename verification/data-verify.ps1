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
    "redpanda" = "app.kubernetes.io/name=redpanda"
    "rustfs" = "app.kubernetes.io/name=rustfs"
    "pyroscope" = "app.kubernetes.io/name=pyroscope"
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

# Redpanda: Tempo's block-builder pipeline streams spans through this Kafka topic before
# they land in S3 - its existence proves the Kafka leg of that pipeline is actually wired
# up, not just that the Redpanda pod happens to be Running.
Write-Host "--- Checking Redpanda Topic ---" -ForegroundColor Cyan
$rpkTopic = kubectl exec -n monitoring redpanda-0 -c redpanda -- rpk topic list 2>$null
if ($rpkTopic -match "tempo-traces") {
    Add-Result $dataChecks "Redpanda: tempo-traces Topic" "PASS" "Topic present"
} else {
    Add-Result $dataChecks "Redpanda: tempo-traces Topic" "FAIL" "Topic list: $rpkTopic"
}

# RustFS: a genuine signed S3 check, not just "is the pod up" - unsigned requests against
# RustFS can't distinguish a missing bucket from a permissions error, so this spins up a
# disposable aws-cli pod using the same rustfs-secret credentials the real Loki/Tempo/
# Pyroscope backends authenticate with (see rustfs-init-job.yaml for the same pattern).
Write-Host "--- Checking RustFS Buckets ---" -ForegroundColor Cyan
$rustfsCheckYaml = @"
apiVersion: v1
kind: Pod
metadata:
  name: e2e-rustfs-check
  namespace: monitoring
spec:
  restartPolicy: Never
  containers:
    - name: check
      image: amazon/aws-cli:2.17.62
      imagePullPolicy: IfNotPresent
      env:
        - name: AWS_ACCESS_KEY_ID
          valueFrom:
            secretKeyRef: { name: rustfs-secret, key: RUSTFS_ACCESS_KEY }
        - name: AWS_SECRET_ACCESS_KEY
          valueFrom:
            secretKeyRef: { name: rustfs-secret, key: RUSTFS_SECRET_KEY }
        - name: AWS_DEFAULT_REGION
          value: us-east-1
      command: ["aws", "--endpoint-url", "http://rustfs-svc.monitoring.svc.cluster.local:9000", "s3", "ls"]
"@
kubectl delete pod e2e-rustfs-check -n monitoring --ignore-not-found 2>$null | Out-Null
$rustfsCheckYaml | kubectl apply -f - 2>$null | Out-Null
kubectl wait --for=condition=ready pod/e2e-rustfs-check -n monitoring --timeout=60s 2>$null | Out-Null
Start-Sleep -Seconds 3
$rustfsBuckets = kubectl logs e2e-rustfs-check -n monitoring 2>$null
kubectl delete pod e2e-rustfs-check -n monitoring --ignore-not-found 2>$null | Out-Null
$expectedBuckets = @("loki", "tempo", "pyroscope")
# kubectl logs returns an array of lines, not one string - "-notmatch" against an array
# filters per-element (returning non-matching lines) rather than giving a single boolean,
# so it's always truthy here regardless of content. Negate a positive "-match" instead.
$missingBuckets = $expectedBuckets | Where-Object { -not ($rustfsBuckets -match $_) }
if ($missingBuckets.Count -eq 0) {
    Add-Result $dataChecks "RustFS: S3 Buckets Present" "PASS" "Found: $($expectedBuckets -join ', ')"
} else {
    Add-Result $dataChecks "RustFS: S3 Buckets Present" "FAIL" "Missing: $($missingBuckets -join ', '). Listing: $rustfsBuckets"
}

# Pyroscope: the Java agent on spring-boot-app (JAVA_TOOL_OPTIONS in app.yaml) pushes CPU
# profiles continuously through Alloy's pyroscope.receive_http - no synthetic trigger
# needed, just enough wall-clock for a flush cycle (~10-15s) to have landed already.
Write-Host "--- Checking Pyroscope Ingestion ---" -ForegroundColor Cyan
$pyroPod = kubectl get pods -n monitoring -l app.kubernetes.io/name=pyroscope -o jsonpath='{.items[0].metadata.name}' 2>$null
if ($pyroPod) {
    $pyroLogs = kubectl logs $pyroPod -n monitoring --since=2m 2>$null
    if ($pyroLogs -match 'msg="profile accepted"' -or $pyroLogs -match 'msg="new compacted block"') {
        Add-Result $dataChecks "Pyroscope: Profile Ingestion" "PASS" "Accepted profiles observed in distributor stream"
    } else {
        Add-Result $dataChecks "Pyroscope: Profile Ingestion" "FAIL" "No accepted-profile log lines in the last 2m"
    }
} else {
    Add-Result $dataChecks "Pyroscope: Profile Ingestion" "FAIL" "Pyroscope pod not found"
}
$pyroHealth = kubectl exec $queryPod -n monitoring -- wget -qO- "http://pyroscope.monitoring.svc.cluster.local:4040/ready" 2>$null
if ($pyroHealth -match "ready" -or $pyroHealth -match "OK") {
    Add-Result $dataChecks "Pyroscope: HTTP Health" "PASS" "Service port 4040 responded healthy"
} else {
    Add-Result $dataChecks "Pyroscope: HTTP Health" "FAIL" "No healthy response from /ready: $pyroHealth"
}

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
        Description = "Real traffic (Pokemon API calls + MongoDB writes) through the actual app, verified end-to-end across Prometheus, Loki, Tempo, Redpanda, RustFS, and Pyroscope"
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
