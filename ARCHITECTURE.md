# System Architecture: Spring Boot LGTM Stack

This document serves as the high-level roadmap for the production observability stack, explaining how the components interact and where to find detailed decision rationales.

## 1. Stack Overview
We follow a **"Decoupled Ingestion & Storage"** pattern. Data enters through a decentralized **Alloy** layer, is processed for correlation (metadata enrichment) and cost management (tail-sampling), and is then routed to specialized backend stores.

## 2. Environment Architecture

### A. Development Sandbox (Dev)
Optimized for resource efficiency and rapid feedback loops.
- **Loki:** `SingleBinary` mode. No caching, minimal resource footprint. 3-day retention.
- **Tempo:** `Microservices` mode, 1 replica per component (distributor, querier, query-frontend, block-builder, live-store, backend-scheduler, backend-worker) backed by **Redpanda** Kafka streaming buffer. gRPC-only OTLP ingestion. 1-day retention.
- **Metrics:** Standalone Prometheus instance. 7-day retention.
- **Alloy:** Standalone deployment.
- **Persistence:** Local SSD PVCs (RustFS).
- **Local runtime:** Docker Desktop (multi-node `kind`) is the primary target, but a k3s-based runtime (e.g. RunKiri) also works as an alternative - it runs as a single-node cluster (one plain Docker container, `kubectl` context named `kiri` rather than `docker-desktop`), which actually simplifies image sideloading since `verification/sideload-image.ps1`'s plain-docker-container branch applies directly instead of the WSL2/nsenter branch Docker Desktop's multi-node setup needs.

### B. Production / HA (Prod)
Optimized for durability, high-availability, and long-term retention.
- **Loki:** `SimpleScalable` mode. Distributed read/write/backend components, Memcached caching for queries/chunks, and replication factor of 2 (Optimized for HA validation). 90-day retention, compactor-enforced on S3.
- **Tempo:** `Microservices` mode (tempo-distributed, Tempo 3.x) with 2 replicas per component (distributor, querier, query-frontend), Memberlist gossip coordination, gRPC-only OTLP ingestion. **Redpanda** (3 replicas, 3 partitions) as the Kafka-compatible streaming buffer for `blockBuilder` and `liveStore`. 14-day retention (`backendScheduler.config.provider.compaction.compaction.block_retention`), matching this environment's own sizing doc (`production_workload_small_scale_sizing.md`; prod-medium uses a shorter 7-day window per its own sizing doc).
- **Metrics:** Standalone Prometheus instance, 90-day local PVC retention. (*Mimir is a proposed future upgrade for HA/S3-backed metrics storage - see [ADR/mimir.md](./ADR/mimir.md) - not yet implemented; no `values-mimir.yaml` exists for any environment.*)
- **Alloy:** Clustered Deployment (2 replicas) with Gossip protocol and Tail-based sampling enabled for trace affinity.
- **Persistence:** S3-native object storage (RustFS / AWS S3) with compactor-enforced physical retention.

## 3. Integrated Data Flow

### A. Development Sandbox (Dev)
```mermaid
graph TD
    subgraph Apps [Application Layer]
        App1[Spring Boot App Pods]
    end

    subgraph Collection [Collection Layer]
        AlloyDev[Alloy - Standalone]
    end

    subgraph Storage [Storage Layer]
        LokiDev[Loki - Single Binary]
        RedpandaDev[Redpanda - Single Node]
        TempoDev["Tempo 3.x - Microservices\n(distributor / querier / query-frontend\nblock-builder / live-store\nbackend-scheduler / backend-worker, 1 replica each)"]
        MimirDev[Prometheus - Standalone]
        PyroDev[Pyroscope - Profiles]
    end

    subgraph Backends [Backends]
        S3[S3 Object Storage]
        PVC[Local PVC]
    end

    App1 -- "OTLP/gRPC (Push)" --> AlloyDev
    App1 -- "HTTP :9999 (Push Profiles)" --> AlloyDev
    AlloyDev -- "Scrape (Pull)" --> App1
    
    AlloyDev -- "Forwarding" --> LokiDev
    AlloyDev -- "OTLP/gRPC" --> TempoDev
    AlloyDev -- "Forwarding Profiles" --> PyroDev
    AlloyDev -- "Scrape" --> MimirDev

    TempoDev -- "Produce" --> RedpandaDev
    RedpandaDev -- "Consume" --> TempoDev

    LokiDev --> S3
    TempoDev --> S3
    MimirDev --> PVC

    style AlloyDev fill:#eee,stroke:#333
    style RedpandaDev fill:#ffecb3,stroke:#f9a825
    style S3 fill:#bbf,stroke:#333,stroke-dasharray: 5 5
    style PVC fill:#ddd,stroke:#333,stroke-dasharray: 3 3
```

### B. Production / HA (Prod)
```mermaid
graph TD
    subgraph Apps [Application Layer]
        App1[Spring Boot App Pods]
    end

    subgraph Collection [Collection Layer]
        AlloyProd[Alloy - Clustered Deployment]
        AlloyProd <--> |"Gossip (7946)"| AlloyProd
    end

    subgraph Storage [Storage Layer - HA/Scalable]
        LokiProd[Loki - SimpleScalable]
        TempoProd["Tempo 3.x - Microservices HA\n(distributor x2 / querier x2\nquery-frontend x2 / backend-scheduler / backend-worker)"]
        PromProd["Prometheus - Standalone\n(Mimir proposed, not yet implemented)"]
    end

    subgraph Backends [Backends]
        S3[S3 Object Storage]
        PVC[Local PVC]
        Mem[Memcached]
    end

    App1 -- "OTLP (Push)" --> AlloyProd
    App1 -- "Metrics (Pull)" --> AlloyProd
    
    AlloyProd -- "Log/Metrics/Trace Forwarding" --> LokiProd & TempoProd & PromProd

    LokiProd --> S3
    TempoProd --> S3
    PromProd --> PVC

    LokiProd & TempoProd <--> Mem

    style AlloyProd fill:#f9f,stroke:#333,stroke-width:2px
    style S3 fill:#bbf,stroke:#333,stroke-dasharray: 5 5
    style PVC fill:#ddd,stroke:#333,stroke-dasharray: 3 3
    style Mem fill:#ddd,stroke:#333,stroke-dasharray: 3 3
```

## 4. Reference Documentation (The ADR Library)
This stack is governed by individual Architectural Decision Records (ADRs). Use these to understand the "Why" behind specific configuration settings:

| Component | Architecture Focus | ADR Link |
| :--- | :--- | :--- |
| **Grafana Alloy** | Collection, Enrichment, & Sampling | [alloy.md](./ADR/alloy.md) |
| **Grafana Loki** | Log Aggregation & Persistence | [loki.md](./ADR/loki.md) |
| **Grafana Tempo** | Distributed Traces & Metrics | [tempo.md](./ADR/tempo.md) |
| **Grafana Mimir (Proposed)** | Metrics Scalability - not yet implemented; Prometheus is the active metrics backend | [mimir.md](./ADR/mimir.md) |

## 5. Operational Principles
- **Standardized Ingestion:** All components prioritize S3-native storage to separate compute from durability.
- **Trace Correlation:** Cross-stack navigation is enabled via mandatory `trace_id` promotion to Structured Metadata (Loki) and Exemplars (Prometheus).
- **Production Guardrails:** Each component is locked to mandatory resource/cardinality limits defined in its respective ADR to prevent cluster instability.
- **Developer Lifecycle:** Local sandbox environments use optimized flush intervals (e.g., `chunk_idle_period: 30s` for Loki) to ensure data appears in verification scripts without production-scale wait times.
