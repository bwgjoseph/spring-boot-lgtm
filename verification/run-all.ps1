$timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
$logDir = "./verification/logs"
if (!(Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir }
$logFile = "$logDir/e2e_$timestamp.log"
$env:LOG_FILE = $logFile

# Header for the log
Add-Content -Path $logFile -Value "--- E2E Test Run: $timestamp ---`n"

try {
    Write-Host "`n========================================" -ForegroundColor Cyan
    Write-Host "Starting E2E Verification Run: $timestamp" -ForegroundColor Cyan
    Write-Host "========================================`n" -ForegroundColor Cyan
    Add-Content -Path $logFile -Value "Starting E2E Verification Run: $timestamp`n"

    # 0. Pyroscope isn't part of the standard infra install (see Taskfile's `infra` task),
    # unlike everything else k8s-health.ps1 checks - deploy it here if it isn't already up,
    # so the strict health check below doesn't abort on a component this suite itself is
    # responsible for bringing up.
    $pyroscopeUp = kubectl get statefulset pyroscope -n monitoring 2>$null
    if (-not $pyroscopeUp) {
        Write-Host "Pyroscope not deployed, installing via task pyroscope..." -ForegroundColor Gray
        task pyroscope 2>&1 | Out-Null
    }
    kubectl rollout status statefulset/pyroscope -n monitoring --timeout=120s 2>$null | Out-Null

    # 1. Check Infrastructure
    pwsh -NoProfile -File ./verification/k8s-health.ps1
    if ($LASTEXITCODE -ne 0) { throw "Infrastructure Health Check Failed" }

    # 2. Generate Traffic
    # Execute trigger scripts
    $testId = [guid]::NewGuid().ToString().Substring(0,8)
    ./verification/trigger-api.ps1 -testId $testId
    ./verification/trigger-mongo.ps1 -testId $testId
    
    Add-Content -Path $logFile -Value "TestID: $testId"

    # 3. Verify Data
    pwsh -NoProfile -File ./verification/data-verify.ps1 -testId $testId
    if ($LASTEXITCODE -ne 0) { throw "E2E Data Verification Failed" }
} catch {
    $err = "`n[ERROR] Test Suite Aborted: $($_.Exception.Message)"
    Write-Host $err -ForegroundColor Red
    Add-Content -Path $logFile -Value $err
    exit 1
} finally {
    Write-Host "`nFull logs saved to: $logFile" -ForegroundColor Cyan
}
