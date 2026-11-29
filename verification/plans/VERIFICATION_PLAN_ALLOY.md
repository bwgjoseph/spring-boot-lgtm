# Smoke Test Plan: Grafana Alloy

## 1. Deployment Validation
- **Pod Status:** `kubectl rollout status daemonset/alloy -n monitoring --timeout=60s`
- **Pod Health:** `kubectl get pods -l app.kubernetes.io/name=alloy -n monitoring`

## 2. Configuration Audit
- **Node Locality:** Verify the `${HOSTNAME}` relabel rule: 
  `kubectl exec -n monitoring -l app.kubernetes.io/name=alloy -- grep '${HOSTNAME}' /var/lib/alloy/config.alloy`
- **RBAC:** Verify ClusterRole binding via `kubectl auth can-i list pods --as=system:serviceaccount:monitoring:alloy -n monitoring`.

## 3. Smoke-Test Traffic
- **Synthetic OTLP:** Inject a trace using `./verification/trigger-api.ps1`.

## 4. Backend/Storage Audit
- **Check Dropped Spans:** `kubectl exec -n monitoring -l app.kubernetes.io/name=alloy -- curl -s localhost:12345/metrics | grep otelcol_processor_batch_dropped_spans`
- **RustFS Integrity:** MinIO has been fully removed from this project and replaced by RustFS everywhere. The `mc` CLI is also gone (its image became unreachable via `quay.io` in some environments). Use the `amazon/aws-cli` image instead, with credentials from the `rustfs-secret` (see `deployment/common/rustfs-init-job.yaml` for the exact pattern), e.g.:
  `aws --endpoint-url http://rustfs-svc.monitoring.svc.cluster.local:9000 s3 ls s3://tempo` to verify recent trace blocks exist.

> **Note:** The actual `verification/verify-alloy.ps1` script implements a simpler, backend-agnostic approach than the config-audit/backend-integrity checks above: it validates the rollout, triggers traffic via `trigger-api.ps1`, then checks Alloy's own `/metrics` endpoint for `loki_write_sent_entries_total`, `prometheus_target_interval_length_seconds_count`, and `otelcol_receiver_accepted_spans` (plus `alloy_cluster_members` if clustering is enabled) rather than grepping config files or inspecting backend storage directly.
