# Resource Usage — dev environment

Snapshot of actual resource consumption for every deployed service in the `monitoring`
namespace, captured via `kubectl top` (metrics-server) against the full stack running
simultaneously (not the isolated-lanes 4GB-budget scenario) — i.e. the scenario this
file is meant to answer "what does this actually cost, for real" for.

**Captured:** 2026-11-29, single-node k3s cluster (`kiri`), ~15 minutes after a fresh
`task all ENV=dev` + app deploy, idle (no synthetic load running).

## Cluster-wide totals

| | CPU | Memory |
| :--- | :--- | :--- |
| Node allocatable | 14 cores | ~15.7 Gi |
| **Actual usage (sum of `kubectl top`)** | **365m** (2.6%) | **3.1 Gi** (20%) |
| Configured `requests` (sum) | 940m (6%) | 4.77 Gi (30%) |
| Configured `limits` (sum) | 4200m (30%) | 9.04 Gi (58%) |

Actual idle usage is well under even the configured `requests`, let alone `limits` — on
this dev profile the stack is nowhere near pressuring a 14-core/16Gi node. The isolated
lane suite's 4GB budget is considerably tighter than reality; see "Notable findings"
below for the real constraint (not CPU/memory, but no CPU/memory limits being set at
all on several components).

## Per-service actual usage vs. configured requests/limits

| Pod | Container | CPU (actual) | Mem (actual) | CPU request/limit | Mem request/limit |
| :--- | :--- | ---: | ---: | :--- | :--- |
| mongodb-0 | mongodb | 102m | 209Mi | 100m / 500m | 512Mi / 1Gi |
| mongodb-1 | mongodb | 111m | 172Mi | 100m / 500m | 512Mi / 1Gi |
| mongodb-arbiter-0 | mongodb-arbiter | 13m | 182Mi | 100m / 100m | 256Mi / 512Mi |
| redpanda-0 | redpanda | 5m | 230Mi | 100m / 100m | 2Gi / 2Gi |
| redpanda-0 | sidecar | 1m | 100Mi | *(none)* | *(none)* |
| redpanda-console | console | 1m | 27Mi | *(none)* | *(none)* |
| rustfs | rustfs | 34m | 331Mi | 50m / 500m | 128Mi / 512Mi |
| prometheus-server | prometheus-server | 7m | 331Mi | *(none)* | *(none)* |
| prometheus-server | configmap-reload | 1m | 8Mi | *(none)* | *(none)* |
| prometheus-alertmanager | alertmanager | 2m | 13Mi | *(none)* | *(none)* |
| prometheus-alertmanager | configmap-reload | 1m | 8Mi | *(none)* | *(none)* |
| prometheus-kube-state-metrics | kube-state-metrics | 1m | 25Mi | *(none)* | *(none)* |
| prometheus-node-exporter | node-exporter | 1m | 10Mi | *(none)* | *(none)* |
| loki-0 | loki | 13m | 77Mi | 100m / 500m | 256Mi / 1Gi |
| loki-0 | loki-sc-rules | 1m | 77Mi | *(none)* | *(none)* |
| loki-canary | canary | 3m | 14Mi | *(none)* | *(none)* |
| loki-gateway | nginx | 2m | 12Mi | *(none)* | *(none)* |
| loki-gateway | exporter | 1m | 6Mi | *(none)* | *(none)* |
| tempo-distributor | distributor | 3m | 22Mi | 10m / 200m | 64Mi / 256Mi |
| tempo-querier | querier | 2m | 23Mi | 10m / 200m | 64Mi / 256Mi |
| tempo-query-frontend | query-frontend | 1m | 17Mi | 10m / 100m | 32Mi / 128Mi |
| tempo-backend-scheduler | backend-scheduler | 1m | 17Mi | 10m / 200m | 64Mi / 256Mi |
| tempo-backend-worker | backend-worker | 2m | 63Mi | 10m / 200m | 64Mi / 256Mi |
| tempo-block-builder | block-builder | 2m | 23Mi | 10m / 200m | 64Mi / 256Mi |
| tempo-live-store | live-store | 7m | 83Mi | 10m / 200m | 64Mi / 256Mi |
| tempo-metrics-generator | metrics-generator | 6m | 30Mi | 10m / 200m | 64Mi / 256Mi |
| grafana | grafana | 55m | 394Mi | *(none)* | *(none)* |
| grafana | grafana-sc-dashboard | 7m | 83Mi | *(none)* | *(none)* |
| grafana | grafana-sc-datasources | 1m | 77Mi | *(none)* | *(none)* |
| alloy | alloy | 14m | 86Mi | *(none)* | *(none)* |
| alloy | config-reloader | 0m | 7Mi | 10m / *(none)* | 50Mi / *(none)* |
| spring-boot-app | spring-boot-app | 9m | 274Mi | 100m / 500m | 384Mi / 1Gi |

## Notable findings

- **No requests/limits at all** on: Grafana (all 3 containers), Alloy's main container
  (only its `config-reloader` sidecar has a request), Prometheus server + its
  config-reload sidecar, Alertmanager + its sidecar, kube-state-metrics,
  node-exporter, Loki's `loki-sc-rules` sidecar, Loki Canary, Loki Gateway (both
  containers), and Redpanda's `sidecar`/Console. That's roughly half the stack's
  containers running fully unconstrained in dev — fine for a single-developer sandbox
  (and arguably why actual CPU/memory usage is so far under the configured totals
  above - unconstrained containers aren't throttled or counted against the
  `requests`/`limits` summary), but worth knowing before assuming the "Configured
  requests/limits" totals above reflect the whole picture.
- **Grafana is the heaviest unconstrained consumer** at 555Mi actual (394Mi main +
  83Mi + 77Mi for the two k8s-sidecar containers) with zero ceiling - in a
  resource-constrained host this is the first place a runaway would show up
  uncapped.
- **MongoDB and Redpanda are the only components close to their own `requests`**:
  mongodb-0/1 sit right at the 100m CPU request already (102m/111m actual), and
  Redpanda's 2Gi memory request/limit is set far above its actual 230Mi idle usage
  (sized for real workloads, not dev idle).
- **Everything else configured with requests/limits (loki, tempo's 7 components,
  rustfs, spring-boot-app) runs comfortably under its own request**, let alone limit -
  the configured values look sized for genuine headroom, not dev-sandbox minimalism.
- This snapshot is **idle** (no synthetic traffic, no isolated-lane load). Actual
  usage under the `test:isolated`/`test:e2e` traffic patterns will be higher,
  particularly for spring-boot-app (Debezium snapshot/streaming), Tempo
  (trace ingestion), and Loki (log ingestion) - this file should be treated as a
  baseline, not a worst case.
