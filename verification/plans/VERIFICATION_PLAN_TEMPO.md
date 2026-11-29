# Smoke Test Plan: Grafana Tempo

> **Note:** `statefulset/tempo` below assumes a single Tempo process. The real
> deployment uses the `grafana-community/tempo-distributed` chart, split across 8
> separate components (distributor, querier, query-frontend, backend-scheduler,
> backend-worker, block-builder, live-store, metrics-generator - see
> `deployment/dev/values-tempo.yaml`), each its own Deployment/StatefulSet. Treat the
> single-statefulset commands below as illustrative, not literal.

## 1. Deployment Validation
- **Pod Status:** `kubectl rollout status statefulset/tempo -n monitoring --timeout=60s`
- **Pod Health:** `kubectl get pods -l app=tempo -n monitoring`

## 2. Configuration Audit
- **Persistence:** Verify SSD WAL mount: `kubectl exec -n monitoring -l app=tempo -- df -h /var/tempo/wal`
- **Search Logic:** Verify `search_finished_blocks` is enabled in config: `kubectl get cm tempo -n monitoring -o yaml | grep search_finished_blocks`

## 3. Smoke-Test Traffic
- **Synthetic Trace:** Inject a trace using `./verification/trigger-api.ps1`.

## 4. Backend/Storage Audit
- **RustFS Integrity:** MinIO has been fully removed from this project and replaced by
  RustFS everywhere; the `mc` CLI is gone too. Use the `amazon/aws-cli` image instead,
  with credentials from the `rustfs-secret` (see `deployment/common/rustfs-init-job.yaml`
  for the exact pattern), e.g.:
  `aws --endpoint-url http://rustfs-svc.monitoring.svc.cluster.local:9000 s3 ls s3://tempo`
  to verify recent trace blocks exist.
- **Service Graph:** Query Prometheus for `traces_service_graph_request_total`. This is
  now a genuinely meaningful check - distributed tracing was completely broken since the
  Spring Boot 4.0 upgrade (missing `spring-boot-micrometer-tracing-opentelemetry`
  dependency plus renamed `management.otlp.tracing.*` properties) until that bug was
  fixed and verified live.
