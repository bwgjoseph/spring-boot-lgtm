<#
.SYNOPSIS
    Legacy storage bootstrapping script for MinIO.
    Note: RustFS auto-provisions configured buckets (loki, tempo, pyroscope, mimir) via its Helm values.
#>
param(
    [string]$Backend = "rustfs",   # "rustfs" or "minio"
    [string]$Namespace = "monitoring",
    [string]$wipe = ""             # Optional: "tempo", "loki", "all" etc. to delete before recreating
)

$ErrorActionPreference = "Stop"

function Wait-PodReady {
    param([string]$Label, [string]$Namespace, [int]$TimeoutSec = 120)
    Write-Host "Waiting for pod ($Label) to be ready..." -ForegroundColor Cyan
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        $phase = kubectl get pods -n $Namespace -l $Label -o jsonpath="{.items[0].status.phase}" 2>$null
        if ($phase -eq "Running") { return }
        Start-Sleep -Seconds 3
    }
    throw "Timed out waiting for pod with label $Label"
}

if ($Backend -eq "rustfs") {
    Write-Host "--- Bootstrapping RustFS Buckets via Job ---" -ForegroundColor Cyan

    # Delete existing job if present
    kubectl delete job rustfs-init-buckets -n $Namespace --ignore-not-found 2>$null | Out-Null

    # Apply the init job
    $jobFile = Join-Path $PSScriptRoot "..\deployment\common\rustfs-init-job.yaml"
    kubectl apply -f $jobFile 2>&1 | Write-Host

    # Wait for job to complete
    Write-Host "Waiting for rustfs-init-buckets job to complete..." -ForegroundColor Cyan
    kubectl wait --for=condition=complete job/rustfs-init-buckets -n $Namespace --timeout=120s
    if ($LASTEXITCODE -ne 0) {
        Write-Host "Job logs:" -ForegroundColor Yellow
        kubectl logs -n $Namespace job/rustfs-init-buckets
        throw "rustfs-init-buckets job failed"
    }

    Write-Host "Job logs:" -ForegroundColor Cyan
    kubectl logs -n $Namespace job/rustfs-init-buckets

    Write-Host "RustFS bucket bootstrap complete." -ForegroundColor Green
}
elseif ($Backend -eq "minio") {
    Write-Host "--- Bootstrapping MinIO Storage Buckets ---" -ForegroundColor Cyan

    kubectl wait --for=condition=Ready pod -l release=minio -n $Namespace --timeout=120s
    $minioPod = (kubectl get pods -n $Namespace -l release=minio -o jsonpath='{.items[0].metadata.name}')
    if (-not $minioPod) {
        Write-Error "No MinIO pods found with label release=minio"
        exit 1
    }

    $user = "admin"
    $pass = "password123"
    $minioUrl = "http://minio.monitoring.svc:9000"

    kubectl exec -n $Namespace "pod/$minioPod" -- mc alias set local "$minioUrl" "$user" "$pass"

    @("loki", "tempo", "pyroscope", "mimir") | ForEach-Object {
        Write-Host "Ensuring bucket '$_' exists..." -NoNewline
        kubectl exec -n $Namespace "pod/$minioPod" -- mc mb "local/$_" --ignore-existing
        Write-Host " [OK]" -ForegroundColor Green
    }

    Write-Host "MinIO bucket bootstrap complete." -ForegroundColor Green
}
else {
    Write-Error "Unknown backend: $Backend. Use 'rustfs' or 'minio'."
    exit 1
}
