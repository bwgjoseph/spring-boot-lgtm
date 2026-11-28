<#
.SYNOPSIS
    Pre-creates RustFS S3 buckets via a signed Job.
    Note: RustFS auto-provisions configured buckets (loki, tempo, pyroscope, mimir) via its Helm values;
    this script covers environments/initial installs where that provisioning still needs a bootstrap pass.
#>
param(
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
