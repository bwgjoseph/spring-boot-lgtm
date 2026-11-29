# 🐳 Docker & Rancher Desktop Configuration Guide

This project contains specific configurations to ensure the Grafana LGTM stack runs smoothly on **Docker Desktop** or **Rancher Desktop** (Windows/macOS). These settings bypass certain hardware-level restrictions or architectural differences in local Kubernetes distributions.

## 🛠️ Local Engine Specifics

### 1. Image Sideloading (The `app:load` task)
Depending on your local engine, images built by the host may or may not be available to Kubernetes:
- **Rancher Desktop (with Docker/Moby):** The Docker daemon is shared. Images are available immediately.
- **Docker Desktop (WSL2):** Usually shares the daemon. Images are available immediately.
- **KinD / Isolated Runtimes:** Images must be explicitly sideloaded into the node.

**The Solution:** Use `task app:load`. It calls a smart script (`verification/sideload-image.ps1`) that detects your cluster type and only performs a sideload if necessary.

### 2. Node Exporter: `hostRootFsMount`
*   **Location:** `deployment/{dev,prod,prod-medium}/values-prometheus.yaml`
*   **Setting:** `prometheus-node-exporter.hostRootFsMount.enabled: false`
*   **Why?** Node Exporter typically tries to mount the host's root file system (`/`) to monitor disk usage. Docker Desktop's virtual machine does not support this type of propagation for the root path, causing the pod to crash with `ContainerCannotRun`.
*   **Production Move:** Set this back to `true` on standard Linux clusters (EKS, GKE, Bare Metal).

### 3. Alloy: `tls { insecure = true }` for internal OTLP export
*   **Location:** `deployment/{dev,prod,prod-medium}/values-alloy.yaml` (Alloy River config, `otelcol.exporter.otlp "tempo"` block)
*   **Setting:** `tls { insecure = true }` - this is Alloy's own River config block syntax, not a plain YAML key.
*   **Why?** This disables TLS entirely for Alloy's own OTLP export to the Tempo distributor over the in-cluster service address (`tempo-distributor.monitoring.svc.cluster.local:4317`), which has no certificate to verify in the first place (plain gRPC, not HTTPS). This is unrelated to Kubelet scraping specifically - Node Exporter is scraped over plain HTTP, not HTTPS, so there's no Kubelet TLS/self-signed-cert concern to work around in the current config.
*   **Production Move:** If a production topology terminates this OTLP path over TLS (e.g. a service mesh sidecar, or Tempo behind a TLS-terminating ingress), switch to a proper `tls { ca_pem = ... }` / cluster CA configuration instead of `insecure = true`.

## 🚀 Resource Allocation
...
*   **Recommendation:** Ensure Docker Desktop is allocated at least **8GB of RAM** and **4 CPUs**.
*   **Symptoms of Low Memory:** Alloy pods may enter `OOMKilled` state or Prometheus may experience "Write Ahead Log" (WAL) corruption.

## 🚀 Transitioning to Production

When moving away from Docker Desktop to a standard Kubernetes environment, revisit the two settings above:
1. `prometheus-node-exporter.hostRootFsMount.enabled` in `deployment/prod/values-prometheus.yaml` / `deployment/prod-medium/values-prometheus.yaml` - set to `true` on standard Linux clusters.
2. The `tls { insecure = true }` OTLP exporter block in `deployment/prod/values-alloy.yaml` / `deployment/prod-medium/values-alloy.yaml` - replace with proper TLS verification if the production topology terminates that path over TLS.

## 🐳 Alternative Runtime: RunKiri / k3s

The stack has also been run successfully under [RunKiri](https://runkiri.com/), a Docker Desktop alternative that provisions a **k3s**-based local Kubernetes cluster, instead of Docker Desktop's own multi-node `kind` setup. A few concrete differences to be aware of:

*   **Single node, not three.** Docker Desktop's Kubernetes runs 3 "nodes" (`desktop-control-plane`, `desktop-worker`, `desktop-worker2`), each its own container with its own containerd instance. RunKiri runs k3s as a single container (named `kiri-k8s`) with one node (named `kiri`).
*   **Different kubectl context.** Docker Desktop registers a `docker-desktop` context; RunKiri registers a `kiri` context. Run `kubectl config use-context kiri` (or `docker-desktop`, depending on which you're using) before running any `task` commands.
*   **Simpler image sideloading.** `verification/sideload-image.ps1` has three branches depending on cluster type. Under RunKiri, the node is directly visible as a plain Docker container (`docker ps --filter name=kiri` matches `kiri-k8s` as a substring), so the script uses its simplest branch: `docker save` → `docker cp` → `docker exec ctr images import`. Docker Desktop's multi-node `kind` setup instead requires nsenter-ing into each node's containerd process inside the `docker-desktop` WSL2 distro - meaningfully more complex, and the image must be imported into *every* node's containerd, not just one, since a pod can land on any of them.
*   **metrics-server comes built in.** k3s ships its own working `metrics-server` by default (not Helm-managed). This project's own `metrics-server` Taskfile task detects this via a `status` check (`kubectl top nodes`) and skips installing a second one on top of it, rather than risking taking ownership of a Deployment it didn't create.
*   **Registry reachability can differ by network, not by runtime.** Some networks (e.g. behind a TLS-inspecting security gateway) can reach `docker.io` directly but not `quay.io`/`ghcr.io`/`registry.k8s.io` - this is a property of the network/gateway policy in a given environment, not something RunKiri or k3s themselves cause, but it's more likely to surface on a fresh RunKiri install since Docker Desktop may have its own separate registry-mirror configuration that happens to route around the same restriction differently.
