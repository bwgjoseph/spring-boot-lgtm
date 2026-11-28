param (
    [Parameter(Mandatory=$true)]
    [string]$ImageName,
    [string]$TarFile = "image.tar"
)

Write-Host "--- Checking Kubernetes Environment for Sideloading ---"

# Get the first node name
$node = (kubectl get nodes -o jsonpath='{.items[0].metadata.name}')
if (-not $node) {
    Write-Error "No Kubernetes nodes found. Is your cluster running?"
    exit 1
}

# Check if a Docker container exists with a name matching the node (e.g., kind-control-plane)
# This covers standard KinD clusters where nodes run as Docker containers.
$container = (docker ps --filter "name=$node" --format "{{.Names}}")

if ($container) {
    # --- Standard KinD (node is a Docker container) ---
    Write-Host "  - Container node detected: $container"
    Write-Host "  - Sideloading image: $ImageName"

    try {
        Write-Host "  - Exporting image to $TarFile..."
        docker save $ImageName -o $TarFile

        Write-Host "  - Copying $TarFile to container..."
        docker cp $TarFile "${container}:/$TarFile"

        Write-Host "  - Importing into cluster (containerd)..."
        docker exec $container ctr -n k8s.io images import "/$TarFile"

        Write-Host "  - Cleaning up inside container..."
        docker exec $container rm "/$TarFile"
    }
    catch {
        Write-Error "Failed to sideload image: $($_.Exception.Message)"
        exit 1
    }
    finally {
        if (Test-Path $TarFile) {
            Write-Host "  - Cleaning up local $TarFile..."
            Remove-Item $TarFile -Force
        }
    }
    Write-Host "--- [OK] Sideloading complete ---"
} else {
    # No matching Docker container — check the node's providerID to distinguish
    # Docker Desktop KinD (WSL2 VM containerd) from Rancher Desktop (shared daemon).
    $providerID = (kubectl get node $node -o jsonpath='{.spec.providerID}')

    if ($providerID -match "kind://docker") {
        # --- Docker Desktop KinD (node runs inside WSL2 VM, not as a Docker container) ---
        # The k8s containerd (k8s.io namespace) is isolated from the Docker daemon.
        # We must nsenter into the containerd process inside the docker-desktop WSL distro.
        Write-Host "  - Docker Desktop KinD node detected (providerID: $providerID)"
        Write-Host "  - Sideloading image via WSL2 nsenter: $ImageName"

        # Resolve the Windows Temp path to its WSL-accessible equivalent
        $winTemp = $env:TEMP
        $tarPath = Join-Path $winTemp $TarFile
        # Map C:\Users\... -> /tmp/docker-desktop-root/run/desktop/mnt/host/c/Users/...
        $wslTarPath = $tarPath -replace '^([A-Za-z]):\\', { "/tmp/docker-desktop-root/run/desktop/mnt/host/$($_.Groups[1].Value.ToLower())/" }
        $wslTarPath = $wslTarPath -replace '\\', '/'

        try {
            Write-Host "  - Saving image to $tarPath..."
            docker save $ImageName -o $tarPath

            Write-Host "  - Finding containerd PID(s) in docker-desktop distro..."
            # pgrep matches one containerd process per cluster node (Docker Desktop's
            # multi-node Kubernetes runs each "node" as its own container with its own
            # containerd, all visible from the shared docker-desktop WSL distro). A pod can
            # be scheduled to any node, so the image must be imported into every candidate's
            # k8s.io namespace, not just the first one that succeeds - a DaemonSet pod (e.g.
            # Alloy) or any multi-replica Deployment scheduled onto a node the image was
            # never imported to would otherwise stay stuck in ImagePullBackOff.
            $containerdPIDsRaw = (wsl -d docker-desktop -u root sh -c "pgrep -f '/usr/local/bin/containerd$'").Trim()
            if (-not $containerdPIDsRaw) {
                Write-Error "Could not find containerd PID in docker-desktop WSL distro."
                exit 1
            }
            $containerdPIDs = $containerdPIDsRaw -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ }
            Write-Host "  - Candidate containerd PID(s): $($containerdPIDs -join ', ')"

            $succeededPIDs = @()
            $failedPIDs = @()
            foreach ($candidatePID in $containerdPIDs) {
                Write-Host "  - Importing image into k8s.io containerd namespace via PID ${candidatePID}..."
                wsl -d docker-desktop -u root sh -c "cat '$wslTarPath' | nsenter -t $candidatePID -m -u -i -n -p ctr -n k8s.io images import -" 2>&1 | Out-Null

                $imported = wsl -d docker-desktop -u root sh -c "nsenter -t $candidatePID -m -u -i -n -p ctr -n k8s.io images ls" | Select-String $ImageName
                if ($imported) {
                    Write-Host "  - [OK] Image confirmed in k8s containerd (PID ${candidatePID}): $imported"
                    $succeededPIDs += $candidatePID
                } else {
                    $failedPIDs += $candidatePID
                }
            }

            if ($succeededPIDs.Count -eq 0) {
                Write-Warning "Image may not have imported correctly against any candidate containerd PID ($($containerdPIDs -join ', ')). Check with: wsl -d docker-desktop -u root sh -c `"nsenter -t <pid> -m -u -i -n -p ctr -n k8s.io images ls`""
            } elseif ($failedPIDs.Count -gt 0) {
                Write-Warning "Image imported on PID(s) $($succeededPIDs -join ', ') but NOT on PID(s) $($failedPIDs -join ', ') - a pod scheduled to that node will still fail to pull."
            } else {
                Write-Host "  - [OK] Image imported on all $($succeededPIDs.Count) candidate containerd PID(s)."
            }
        }
        catch {
            Write-Error "Failed to sideload image via nsenter: $($_.Exception.Message)"
            exit 1
        }
        finally {
            if (Test-Path $tarPath) {
                Write-Host "  - Cleaning up local $tarPath..."
                Remove-Item $tarPath -Force
            }
        }
        Write-Host "--- [OK] Sideloading complete ---"

    } else {
        # --- Rancher Desktop or other shared-daemon architecture ---
        Write-Host "  - Node '$node' is not running as a Docker container (providerID: $providerID)."
        Write-Host "  - Assuming shared Docker daemon architecture (Rancher Desktop)."
        Write-Host "  - Image '$ImageName' is already available to the cluster."
        Write-Host "--- [OK] Skipping sideloading ---"
    }
}
