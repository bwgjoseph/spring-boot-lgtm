# Smoke Test Plan: Grafana Loki

> **Note:** `statefulset/loki-write` below assumes Loki's SimpleScalable/distributed
> topology. Dev actually runs `deploymentMode: SingleBinary` (see
> `deployment/dev/values-loki.yaml`), i.e. a single `loki` pod with no `-write`/`-read`/
> `-backend` split. `verification/verify-loki.ps1` auto-detects the topology rather than
> hardcoding it, falling back to the SingleBinary resource names when the SimpleScalable
> ones aren't found. Treat the commands below as applicable to a SimpleScalable
> deployment (e.g. prod/prod-medium, if configured that way) rather than dev as-is.

## 1. Deployment Validation
- **Pod Status:** `kubectl rollout status statefulset/loki-write -n monitoring --timeout=60s`
- **Pod Health:** `kubectl get pods -l app=loki,component=write -n monitoring`

## 2. Configuration Audit
- **Retention:** Verify `retention_period` is set in config: `kubectl get cm loki-config -n monitoring -o yaml | grep retention_period`
- **Compactor:** Verify compactor is active: `kubectl logs -l app=loki,component=backend -n monitoring | grep compactor`

## 3. Smoke-Test Traffic
- **Synthetic Log:** Inject a log line using `./verification/trigger-api.ps1`.

## 4. Backend/Storage Audit
- **RustFS Integrity:** MinIO has been fully removed from this project and replaced by
  RustFS everywhere; the `mc` CLI is gone too. Use the `amazon/aws-cli` image instead,
  with credentials from the `rustfs-secret` (see `deployment/common/rustfs-init-job.yaml`
  for the exact pattern), e.g.:
  `aws --endpoint-url http://rustfs-svc.monitoring.svc.cluster.local:9000 s3 ls s3://loki/chunks`
  to verify new log chunks appear after 10m.
- **Cache Health:** If Memcached is enabled, check connection stats via logs.
