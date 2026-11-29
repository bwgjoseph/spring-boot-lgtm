# Smoke Test Plan: Grafana Mimir

> **NOT APPLICABLE:** Mimir is not yet implemented in this project (see `ADR/mimir.md`
> and `Taskfile.yml`'s `mimir` task description, which explicitly states "NOT YET
> IMPLEMENTED"). Prometheus is the active metrics backend. This plan describes a future
> verification approach for whenever Mimir is adopted - nothing below reflects current
> deployed state.

## 1. Deployment Validation
- **Pod Status:** `kubectl rollout status statefulset/mimir -n monitoring --timeout=60s`
- **Pod Health:** `kubectl get pods -l app=mimir -n monitoring`

## 2. Configuration Audit
- **Retention:** Verify 90-day retention in config: `kubectl get cm mimir-config -n monitoring -o yaml | grep block_retention`
- **Persistence:** Verify S3 backend is configured.

## 3. Smoke-Test Traffic
- **Synthetic Metric:** Ensure Prometheus is sending metrics to Mimir via Remote Write.

## 4. Backend/Storage Audit
- **RustFS Integrity:** MinIO has been fully removed from this project and replaced by
  RustFS everywhere; the `mc` CLI is gone too. Use the `amazon/aws-cli` image instead,
  with credentials from the `rustfs-secret` (see `deployment/common/rustfs-init-job.yaml`
  for the exact pattern), e.g.:
  `aws --endpoint-url http://rustfs-svc.monitoring.svc.cluster.local:9000 s3 ls s3://mimir`
  to verify metric block creation.
- **Query Test:** Run a test query against Mimir endpoint to verify data retrieval.
