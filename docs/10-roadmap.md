# CloudWalker Roadmap

**Project:** CloudWalker
**Document:** docs/10-roadmap.md
**Version:** 1.0.0
**Status:** Active
**Owner:** CloudWalker Core Team
**Last Updated:** 2026-07-21

---

## Table of Contents

1. [Purpose](#1-purpose)
2. [Roadmap Principles](#2-roadmap-principles)
3. [Release Model](#3-release-model)
4. [v1.0 — Completion Criteria](#4-v10--completion-criteria)
5. [v1.x — Hardening and Operational Maturity](#5-v1x--hardening-and-operational-maturity)
6. [v2.0 — Platform Expansion](#6-v20--platform-expansion)
7. [Deferred Indefinitely](#7-deferred-indefinitely)
8. [Dependency Sequencing](#8-dependency-sequencing)
9. [Risks and Constraints](#9-risks-and-constraints)
10. [Roadmap Summary](#10-roadmap-summary)

---

## 1. Purpose

This document consolidates every deferred capability named across the CloudWalker documentation set into a single sequenced roadmap. It defines what completes v1.0, what hardens it in v1.x, what expands it in v2.0, and the dependency ordering that governs implementation sequence.

### Relationship with Prior Documents

Every roadmap item below originates in a prior document; this document adds sequencing and grouping, not new scope:

- **docs/01-vision.md** — Section 6 (Out of Scope v1.0) is the source of record for deliberate deferrals; Section 5 defines the v1.0 scope this roadmap completes.
- **docs/02-requirements.md** — Section 11 (Definition of Done) defines v1.0 completion; Section 10 (Traceability) tracks implementation status.
- **docs/03-system-architecture.md** — Section 15 (Future Architecture) defines the v2 architectural candidates.
- **docs/04-network-design.md** — Section 22 defines network-layer future enhancements.
- **docs/05-security-model.md** — Section 15 defines security enhancements and their threat-model motivations.
- **docs/06-infrastructure-design.md** — Section 16 defines IaC evolution items.
- **docs/07-ci-cd-design.md** — Section 15 defines pipeline evolution items.
- **docs/08-observability.md** — Section 16 defines observability evolution items.
- **docs/09-cost-analysis.md** — Section 14 defines cost optimization items and the financial context for every item here.
- **Architecture Diagram** — the Future Roadmap (v2.0+) panel: Multi-Region Active/Passive (Route 53 failover), Blue/Green Deployments (CodeDeploy), EKS Support (optional), Service Mesh (AWS App Mesh), advanced security posture expansion, S3 Intelligent-Tiering, Cross-Account Deployment.

Per docs/01-vision.md and docs/03-system-architecture.md Section 16: every v2 item is implemented through an Architecture Decision Record that updates the affected documents *before* implementation begins. This roadmap authorizes planning, not implementation.

---

## 2. Roadmap Principles

**Extension over modification (P8).** Every item below extends the v1.0 architecture without redesigning it. An item that would require redesign is listed in Section 7 or rejected. The modular Terraform structure (docs/06-infrastructure-design.md Section 5) exists precisely so these items land as new or replaced modules, not rewrites.

**Documentation before implementation.** No roadmap item ships before its ADR and document updates land (docs/01-vision.md closing note). The documentation-driven engineering principle applies to evolution exactly as it applied to initial design.

**Observability before optimization (P5).** Items whose sizing depends on production data (Savings Plans, SLO burn rates, WAF tuning, right-sizing) are sequenced *after* the data-accumulation period, not before. The roadmap encodes waiting as a deliberate act.

**Demand-gated adoption.** Items marked *demand-gated* (EKS, service mesh, OpenSearch) have no implementation date by design — they activate when a stated trigger condition is met, not on a calendar. Building them speculatively would violate the operational-simplicity constraint (docs/03-system-architecture.md Section 14).

**One structural change at a time.** Structural items (multi-account, multi-region, blue/green) are sequenced serially, never in parallel — each changes assumptions the next depends on (Section 8).

---

## 3. Release Model

| Release | Theme | Content |
|---|---|---|
| v1.0 | Production baseline | Full implementation and verification of the architecture in docs/01 through docs/09 |
| v1.x | Hardening | Operational maturity, security tightening, and data-driven tuning that require no architectural change |
| v2.0 | Expansion | Structural changes: account boundaries, deployment strategy, regional footprint |

Versioning follows the documentation set: v1.x items change no architecture document's substance (they execute what is already specified or tune within specified bounds); v2.0 items each require ADRs and document revisions.

---

## 4. v1.0 — Completion Criteria

v1.0 is complete when the Definition of Done (docs/02-requirements.md Section 11) is satisfied in full. Restated as a work sequence against the current state (Traceability matrix Section 10: all items Not Started):

1. **Bootstrap and foundational infrastructure** — `terraform/backend/`, then compliance, network, security, IAM modules per the provisioning order of docs/06-infrastructure-design.md Section 10.
2. **Data and compute tiers** — database and compute modules; first image through the pipeline (docs/07-ci-cd-design.md Section 6).
3. **Edge and DNS** — cdn and dns modules; full serving path live.
4. **Observability and validation** — observability module, post-apply validation scripts, alarm verification (docs/08-observability.md Section 6).
5. **Pipeline end-to-end** — all twelve stages green on a clean environment with zero manual steps (Definition of Done item 2).
6. **Runbooks written and drilled** — infra rollback, RDS failover, ECS troubleshooting, secrets rotation failure (OPS-011); DR drills executed (DR-002, DR-005, DR-006; Definition of Done item 4).
7. **Security posture clean** — zero open Critical findings in IAM Access Analyzer, Security Hub, GuardDuty (Definition of Done item 3).
8. **Traceability closed** — every Critical/High requirement Implemented and verified; every resource mapped to a requirement ID (Definition of Done items 1 and 5).

Medium/Low requirements not implemented at tag time are logged as known gaps with remediation timelines (Definition of Done item 6) and become the head of the v1.x queue.

---

## 5. v1.x — Hardening and Operational Maturity

Non-structural improvements, grouped by driver. Each lists its source document and its gate (what must exist before it starts).

### 5.1 Data-Driven Tuning (gate: 3–6 months of production telemetry)

| Item | Source | Rationale |
|---|---|---|
| Right-sizing pass (ECS task sizes, RDS/Redis instance classes) | docs/09 §5.1, §10 | Container Insights and RDS utilization data replace sizing guesses (P5) |
| WAF rule tuning from Athena analysis; rate-based rules and bot control | docs/05 §15, docs/08 §10 | Blocked/allowed analysis identifies false positives and uncovered patterns |
| Compute Savings Plans evaluation | docs/09 §14 | Requires utilization history to size the commitment |
| SLO burn-rate alerting replacing static availability thresholds | docs/08 §16 | Requires NFR-001 measurement history for baselines |
| CloudWatch anomaly-detection alarms on request rate and latency | docs/08 §16 | Supplements static thresholds once traffic baselines stabilize |
| AWS Cost Anomaly Detection | docs/09 §14 | ML anomaly alerts on top of static Budgets |

### 5.2 Security Hardening (gate: v1.0 posture clean)

| Item | Source | Rationale |
|---|---|---|
| Policy-as-code plan gate in Stage 3/7 | docs/06 §16, docs/07 §15 | Converts review-held standards (wildcard governance, SG shape, `prevent_destroy` coverage) into mechanical checks |
| Image signing and deploy-time verification (cosign / AWS Signer) | docs/05 §15, docs/07 §15 | Cryptographic provenance atop ECR tag immutability |
| DNSSEC on the Route 53 hosted zone | docs/05 §15, docs/04 §14 | Closes the unauthenticated-DNS hop |
| Advanced posture expansion: GuardDuty protection plans, Security Hub custom standards, Config auto-remediation for whitelisted classes | docs/05 §15 (diagram v2.0+ item) | Extends the v1 baseline enablement of COMP-003/COMP-004 |
| Fargate Spot for dev | docs/09 §14 | Zero-engineering-cost discount in the interruption-tolerant environment |

### 5.3 Operational Maturity (gate: v1.0 runbooks drilled)

| Item | Source | Rationale |
|---|---|---|
| Synthetic monitoring (CloudWatch Synthetics canaries) | docs/08 §16 | Measurement independence for availability accounting |
| Automated drift remediation for whitelisted resource classes (tags, retention) | docs/06 §16 | Drift check output generates reconciliation PRs instead of alerts alone |
| Terraform module registry publication | docs/06 §16 | Serves the partial-adoption goal (G7) |
| CloudWatch ingestion filtering for known-noise log classes | docs/09 §14 | Activated when log volume growth makes the ingestion line significant |
| S3 Intelligent-Tiering refinement on audit buckets | docs/09 §14 (diagram v2.0+ item) | Multi-year audit retention accumulation |

---

## 6. v2.0 — Platform Expansion

Structural items. Each requires an ADR, revisions to the named documents, and lands serially per Section 8.

### 6.1 Cross-Account Deployment (AWS Organizations)

**What:** separate AWS accounts per environment under AWS Organizations; per-account state backends; per-account OIDC roles.
**Why first among structural items:** it converts the single-account IAM risk surface — the weakest isolation property in v1 (docs/04-network-design.md Section 23, docs/05-security-model.md Section 14) — into account boundaries, and every subsequent structural item (multi-region, blue/green) is simpler to reason about with environment blast radii already separated.
**Touches:** docs/05 (trust boundaries, principal inventory), docs/06 (backend topology, environment strategy), docs/07 (OIDC role topology — stage sequence unchanged), docs/09 (account-native cost attribution).
**Source:** docs/01 §6, docs/03 §15, diagram v2.0+ panel.

### 6.2 Blue/Green Deployments (CodeDeploy)

**What:** second target group, CodeDeploy-managed traffic shifting, instant rollback; replaces the rolling strategy of docs/07-ci-cd-design.md Section 8.
**Why:** faster, cleaner traffic switch and instant rollback beyond what the circuit breaker provides; the prerequisite for progressive delivery (canary analysis, docs/07 §15).
**Trigger:** rolling-update switchover windows become a measured constraint (docs/03 §16 names strict canary requirements as the boundary of the v1 strategy).
**Touches:** docs/03 (deployment flow), docs/07 (Stages 10–11, rollback design).
**Source:** docs/01 §6, docs/03 §13/§15, diagram v2.0+ panel.

### 6.3 Multi-Region Active/Passive (Route 53 Failover)

**What:** standby region (us-west-2 candidate) with replicated VPC on a non-overlapping CIDR (10.1.0.0/16 per docs/04 §22), RDS cross-region read replica promoted on failover, Route 53 health-check failover routing.
**Why:** removes the accepted v1 regional single point of failure (docs/03 §14, docs/04 §21).
**Gate:** cross-account structure in place (6.1); cross-region backup copy (DR-004) exercised; data-consistency strategy documented in the ADR — the hard problem is failover data semantics, not infrastructure (docs/03 §15).
**Touches:** docs/03, docs/04 (§3, §22 already sketch the design), docs/07 (multi-region promotion), docs/09 (approximately doubles the fixed floor).
**Source:** docs/01 §6, docs/03 §15, docs/04 §22, diagram v2.0+ panel.

### 6.4 GitOps Reconciliation (ArgoCD)

**What:** pull-based deployment replacing push-based Stage 10, with continuous application-level drift reconciliation complementing Terraform-level drift detection.
**Trigger:** service count growth making push-based deployment coordination costly, or adoption of EKS (6.5) where ArgoCD is native.
**Touches:** docs/03 §15, docs/07 (deployment model).

### 6.5 Demand-Gated: EKS, Service Mesh, OpenSearch

| Item | Trigger Condition | Design Provision Already in Place |
|---|---|---|
| EKS compute module | Multi-service microservices architecture or Kubernetes-native tooling requirement | Compute module replaceable without touching network/security/observability modules (docs/01 §4.6, docs/03 §15) |
| AWS App Mesh + mTLS | Established inter-service communication patterns (second+ service) | Network topology unchanged; Envoy sidecars added to task definitions (docs/03 §15, docs/04 §21) |
| OpenSearch centralized logging | Log volume/query needs exceeding CloudWatch Logs Insights | Structured JSON log contract (docs/08 §4.2) is ingestion-ready |
| OpenTelemetry / Prometheus / Grafana | Query requirements exceeding CloudWatch expressiveness | OTLP collector sidecar path documented (docs/03 §15, docs/08 §16) |
| AWS Network Firewall (FQDN egress) | Regulated-workload adoption or egress-control requirement | Insertion into existing route tables specified (docs/04 §22); closes the T4 gap (docs/05 §3.4) |
| Transit Gateway / PrivateLink expansion / Global Accelerator / Direct Connect / IPv6 dual-stack | Per docs/04 §22 trigger conditions | Reserved CIDR space and additive designs documented (docs/04 §4, §22) |

These items ship when their trigger fires — in whichever release cycle that occurs — not as scheduled v2.0 content.

---

## 7. Deferred Indefinitely

Named out of scope in docs/01-vision.md Section 6 with no trigger condition defined; revisiting any of these requires a vision-document revision first:

- **Multi-Region Active/Active** — requires application-layer conflict resolution and a data replication strategy that is workload-specific; Active/Passive (6.3) is the platform-level ceiling. Global DynamoDB / Aurora Global Database are candidate mechanisms if a workload ever defines the requirement (docs/03 §15).
- **Global DynamoDB Tables** — no multi-region write requirement exists.
- **Advanced ML/AI Services** — outside the platform's core responsibility.
- **Multi-cloud portability** — the AWS-native constraint (docs/03 §14) is foundational; portability would forfeit the native-service leverage the architecture is built on.

---

## 8. Dependency Sequencing

```
v1.0 complete (Definition of Done)
    │
    ├─► 5.1 Data-driven tuning ──────────── (gate: 3–6 months telemetry)
    ├─► 5.2 Security hardening ──────────── (gate: clean posture)
    ├─► 5.3 Operational maturity ────────── (gate: drilled runbooks)
    │        [5.1–5.3 proceed in parallel; no structural coupling]
    │
    ▼
6.1 Cross-Account (Organizations) ───────── first structural change
    │
    ├─► 6.2 Blue/Green (CodeDeploy) ─────── independent of 6.3; before progressive delivery
    │        │
    │        └─► Progressive delivery (canary analysis)
    │
    └─► 6.3 Multi-Region Active/Passive ─── requires 6.1; requires DR-004 exercised
             │
             └─► (Active/Active remains deferred — Section 7)

6.4 GitOps and 6.5 demand-gated items ───── activate on trigger, slot into whichever
                                            cycle is current; EKS ▸ ArgoCD affinity noted
```

Ordering rationale: v1.x items are parallel because they are non-structural. 6.1 precedes all other structural work because account boundaries change the identity and state topology everything else builds on. 6.2 and 6.3 are independent of each other but both simpler post-6.1. The serial rule (Section 2) holds even where parallelism looks feasible — two concurrent structural migrations would put the documentation set, the pipeline, and the operators in undefined intermediate states simultaneously.

---

## 9. Risks and Constraints

**Team capacity.** CloudWalker is operated by a small team without a dedicated NOC (docs/03 §14). The roadmap's pace is bounded by that reality; the demand-gating principle exists partly to prevent capability sprawl beyond operational capacity.

**Cost expansion.** Each structural item raises the fixed floor quantified in docs/09: multi-account adds per-account compliance baselines; multi-region approximately doubles the platform floor; blue/green adds a second target group's worth of transient capacity. Every ADR for a Section 6 item must include a cost delta against the docs/09 model (P7).

**Documentation drag.** Every structural item revises multiple documents before implementation. This is a feature — it is the documentation-driven engineering principle — but it is also the roadmap's rate limiter, and it is accepted as such.

**Open-source adoption pressure.** Adopters will request items on their own schedules (EKS being the predictable first). The demand-gating triggers in 6.5 are the response mechanism: a request is evidence toward a trigger, not a queue-jump. Fork-and-extend (P8, G7) remains available to adopters whose needs run ahead of the roadmap.

**Terraform and provider evolution.** Version-pinned infrastructure (docs/06 §12) ages; periodic provider upgrades are standing v1.x maintenance, promoted through dev → staging → production like any change (docs/06 §13).

---

## 10. Roadmap Summary

CloudWalker's roadmap is the disciplined execution of decisions already made. v1.0 completes the documented baseline against a binding Definition of Done. v1.x hardens it along three parallel, data-gated tracks — tuning, security, operations — none of which changes the architecture. v2.0 makes three structural moves in strict sequence: account boundaries first, then deployment strategy, then regional footprint. Everything else — EKS, mesh, OpenSearch, OTel, Network Firewall — waits behind an explicit trigger condition rather than a date, because the platform's operational-simplicity constraint is as binding as any functional requirement.

The roadmap contains no new architecture. Every item traces to a deferral documented at the point of decision in docs/01 through docs/09, and every item will re-enter through the same door it left by: an Architecture Decision Record and a documentation revision, before a single resource changes.

---

| Version | Date | Author | Summary |
|---|---|---|---|
| 1.0.0 | 2026-07-21 | CloudWalker Core Team | Initial roadmap |

---

*This document is the sequencing authority for CloudWalker evolution. Items enter implementation only through an ADR that revises the affected architecture documents first. Reprioritization of Section 6 items or promotion of Section 7 items requires Core Team review and a revision of this document.*
