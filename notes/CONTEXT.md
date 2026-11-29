# Project Context: Spring Boot LGTM Observability Sandbox

## Project Goal
To maintain a production-hardened observability sandbox using the Grafana LGTM stack (Loki, Grafana, Tempo, Mimir/Prometheus) with Grafana Alloy.

## Current Architecture
- **Alloy:** Clustered Deployment (k8s-monitoring v4.6.1, 2+ replicas) with multi-role collectors (alloy-metrics, alloy-logs, alloy-receiver). Supports tail-based sampling and multi-exporter gateway. Uses WAL durability.
- **Loki:** SimpleScalable mode, S3 persistence, Replication Factor 3, TSDB schema (v13), with 30-day compactor retention.
- **Tempo:** Microservices mode (tempo-distributed, Redpanda Kafka streaming buffer, 2-3 replicas per component), S3 backend, Persistent 20Gi SSD WAL, and Metrics-Generator enabled.
- **RustFS:** Standalone mode on SSD storage in dev, distributed mode in prod, serving as the high-performance S3-compatible backend.
- **Grafana:** Single-instance "Scale-Ready" (Postgres + Sidecar Provisioning).
- **Application:** Spring Boot 4.0 using OTLP/gRPC to point to node-local Alloy via ClusterIP.

## Documentation Strategy
- **`README.md`**: Entry point with architecture diagram and lifecycle commands (`task alloy`, `task verify:alloy`, `task uninstall:alloy`).
- **`ARCHITECTURE.md`**: High-level system map and visual overview.
- **`ADR/`**: Individual Architectural Decision Records with traceability matrices.
- **`archived/requirements/`**: Component-specific technical standards (moved here from a top-level `requirements/` directory).
- **`verification/plans/`**: Modular smoke-test plans (`VERIFICATION_PLAN_*.md`); PowerShell scripts (`verify-*.ps1`) live directly under `verification/`.

## Key Operational Patterns
- **Local vs. Clustered Data Flow:**
    - Local (Logs/Metrics): Node-local collection to minimize network hops.
    - Clustered (Traces): TraceID affinity load-balancing for accurate tail-based sampling.
- **Resilience:** WAL persistence (SSD) and graceful shutdown (60s) for all storage components.
- **Security:** Kubernetes RBAC mandatory for metadata enrichment; secrets for S3/DB access.

## Pending Tasks / Roadmap
- [ ] **Mimir (Metrics Scalability):** Final deep-dive into cardinality guardrails and remote-write ingestion.
- [ ] **External Gateway Integration:** Future-proofed via multi-exporter config in Alloy.
- [ ] **OIDC/Keycloak:** Future requirement for centralized auth.
- [ ] **Storage Infrastructure:** Verify RWX vs RWO capabilities (via `kubectl get sc`).
