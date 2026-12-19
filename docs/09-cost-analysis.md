# CloudWalker Cost Analysis

**Project:** CloudWalker
**Document:** docs/09-cost-analysis.md
**Version:** 1.0.0
**Status:** Active
**Owner:** CloudWalker Core Team
**Last Updated:** 2026-07-21

---

## Table of Contents

1. [Purpose](#1-purpose)
2. [Cost Design Goals](#2-cost-design-goals)
3. [Cost Model Assumptions](#3-cost-model-assumptions)
4. [Production Cost Baseline](#4-production-cost-baseline)
5. [Per-Component Cost Analysis](#5-per-component-cost-analysis)
6. [Non-Production Environment Costs](#6-non-production-environment-costs)
7. [Structural Cost Optimizations](#7-structural-cost-optimizations)
8. [Cost of the Security and Compliance Baseline](#8-cost-of-the-security-and-compliance-baseline)
9. [Cost Scaling Behavior](#9-cost-scaling-behavior)
10. [Cost Monitoring and Governance](#10-cost-monitoring-and-governance)
11. [Cost Failure Scenarios](#11-cost-failure-scenarios)
12. [Design Tradeoffs](#12-design-tradeoffs)
13. [Constraints](#13-constraints)
14. [Future Enhancements](#14-future-enhancements)
15. [Cost Summary](#15-cost-summary)

---

## 1. Purpose

This document quantifies the cost of operating CloudWalker v1.0: a per-component cost model for the production environment, the reduced-cost model for dev and staging, the structural optimizations already embedded in the architecture, and the governance controls that keep spend observable and bounded.

### Relationship with Prior Documents

- **docs/01-vision.md** — Section 5 scopes the cost optimization controls (VPC endpoints, autoscaling bounds, ECR lifecycle, log retention, right-sizing); Section 8 and P7 require explicit cost-vs-redundancy tradeoffs.
- **docs/02-requirements.md** — NFR-023 (cost toggles for non-essential HA components), NFR-026/OPS-003 (retention-bounded log costs), COST classification.
- **docs/03-system-architecture.md** — Section 2 (Cost Optimization goal), Section 14 (Cost Constraints: production-viable without enterprise budget).
- **docs/04-network-design.md** — Section 20 defines the network cost model of record: NAT pricing ($0.045/hour, $0.045/GB), interface endpoint pricing ($0.01/hour per endpoint per AZ), the endpoint break-even analysis, and cross-AZ charge avoidance. This document incorporates those figures unchanged.
- **docs/06-infrastructure-design.md** — Section 7 defines the per-environment toggle values this document costs out.
- **docs/08-observability.md** — defines the retention policies and sampling decisions that bound telemetry spend.

Figures are us-east-1 on-demand estimates at the stated assumptions, for architectural decision-making and budget planning — not billing predictions. Actual spend varies with traffic, data volume, and AWS price changes.

---

## 2. Cost Design Goals

**HA is paid for deliberately, never accidentally.** Every cost-significant redundancy (second NAT Gateway, RDS Multi-AZ, Redis replica) is an explicit, documented decision with a toggle for environments that don't need it (NFR-023). Production pays for all of them by policy (docs/06-infrastructure-design.md Section 7); dev pays for none of them.

**Unbounded costs are converted to bounded costs.** Log retention policies (NFR-026), ECR lifecycle policies (FR-043), autoscaling maximums (FR-016), and trace sampling (docs/08-observability.md Section 8) each replace an unbounded growth curve with a policy-bounded one.

**Traffic-proportional beats fixed where scale is uncertain.** Fargate, NAT data processing, CloudFront, and Athena are pay-per-use; the platform carries minimal idle-capacity cost beyond its HA floor.

**Cost is observable.** Spend anomalies surface through the same observability stack as operational anomalies (Section 10). A cost surprise discovered on the invoice is a detection failure.

---

## 3. Cost Model Assumptions

The baseline models a modest production workload; Section 9 defines how costs move as these assumptions change.

| Parameter | Baseline Assumption |
|---|---|
| ECS steady state | 2 tasks (the production `min_task_count`), 0.5 vCPU / 1 GB each, 730 hrs/month |
| ECS scale-out | Average 1 additional task for 4 hours/day under peak load |
| RDS instance | db.t4g.medium, Multi-AZ, 100 GB gp3 storage |
| ElastiCache | cache.t4g.small primary + replica |
| Requests | ~5M requests/month through CloudFront/ALB |
| Data transfer out | ~100 GB/month via CloudFront to clients |
| NAT-processed data | ~20 GB/month (external API calls only — AWS service traffic bypasses NAT per docs/04-network-design.md Section 10) |
| Application logs | ~10 GB/month ingested; VPC Flow Logs ~5 GB/month |
| Deployments | ~30/month (image builds, pulls, pipeline runs) |

---

## 4. Production Cost Baseline

Monthly estimate at Section 3 assumptions:

| Category | Component | Monthly (USD, approx.) |
|---|---|---|
| Compute | ECS Fargate (2 × 0.5 vCPU/1 GB steady + scale-out) | $40 |
| Ingress | ALB (hours + LCUs) | $25 |
| Ingress | CloudFront (requests + 100 GB transfer) | $14 |
| Ingress | WAF (Web ACL + 4 managed rule groups + 5M requests) | $13 |
| Ingress | Route 53 (hosted zone + queries) | $3 |
| Network | NAT Gateways × 2 (hourly, per docs/04-network-design.md Section 9) | $64 |
| Network | NAT data processing (20 GB × $0.045) | $1 |
| Network | Interface Endpoints (7 × 2 AZs × $0.01/hr, per docs/04-network-design.md Section 20) | $100 |
| Network | Elastic IPs (attached to NAT — no idle charge) | $0 |
| Data | RDS db.t4g.medium Multi-AZ + 100 GB gp3 + backup storage | $125 |
| Data | ElastiCache cache.t4g.small × 2 (primary + replica) | $50 |
| Data | AWS Backup (within RDS backup allocation at baseline) | $5 |
| Secrets | Secrets Manager (~5 secrets × $0.40 + API calls + rotation Lambda) | $3 |
| Registry | ECR storage (lifecycle-bounded, ~10 GB) | $1 |
| Observability | CloudWatch Logs ingestion (15 GB × $0.50 per docs/04-network-design.md Section 20) + retention-bounded storage | $9 |
| Observability | CloudWatch metrics, alarms, dashboard, Container Insights | $20 |
| Observability | X-Ray (sampled per docs/08-observability.md Section 8) | $3 |
| Observability | S3 log buckets + Athena (sporadic queries) | $5 |
| Compliance | CloudTrail (first management trail free) + audit S3 | $3 |
| Compliance | AWS Config (recorded items + rule evaluations) | $15 |
| Compliance | GuardDuty (CloudTrail + Flow Logs + DNS analysis) | $15 |
| Compliance | Security Hub (checks + ingested findings) | $10 |
| Security | KMS (5 CMKs × $1 + API calls, endpoint-routed) | $8 |
| State | S3 state bucket + DynamoDB lock (on-demand, negligible I/O) | $1 |
| **Total (production)** | | **≈ $533/month** |

Reading the table structurally: the **HA floor** (both NAT Gateways, RDS standby, Redis replica — roughly $150/month of the total) is the price of the 99.9% target (NFR-001); the **fixed platform floor** (endpoints, compliance, observability baseline — roughly $200/month) is traffic-independent; the remainder scales with load.

---

## 5. Per-Component Cost Analysis

### 5.1 Compute (ECS Fargate)

Fargate bills per vCPU-second and GB-second with no idle EC2 capacity and no cluster management cost — the cost expression of the ECS-over-EKS decision (docs/03-system-architecture.md Section 13): EKS would add the $73/month control plane fee plus node overhead before the first task runs. Cost levers, in order of impact: task right-sizing (CPU/memory requests vs Container Insights actuals per docs/08-observability.md Section 5.1), autoscaling minimums per environment, scale-in cooldown tuning. Fargate Spot is deliberately not used in v1: interruption tolerance engineering is not justified at a $40/month baseline.

### 5.2 Network

The network cost design is fully specified in docs/04-network-design.md Sections 9 and 20; the decisions of record:

- **Two NAT Gateways ($64/month) over one ($32/month):** AZ-level fault isolation for egress, per the tradeoff analysis in docs/04-network-design.md Section 23. Production non-negotiable; dev runs one (NFR-023).
- **Interface endpoints ($100/month) over NAT-routed AWS traffic:** the largest single line item after the data tier, and deliberate. Beyond the per-GB break-even (docs/04-network-design.md Section 20), the endpoints buy a *bounded, predictable* cost in place of an unbounded traffic-proportional one — log delivery and image pulls grow with scale, endpoint hours do not. The security property (no internet path for AWS API calls, docs/05-security-model.md Section 7) is not separable from the cost decision; removing endpoints to save money would reopen the internet path.
- **Cross-AZ transfer ($0.01/GB) minimized structurally:** per-AZ NAT routing and AZ-local data affinity make cross-AZ charges an exception (failover states), not steady state.

### 5.3 Data Tier

RDS Multi-AZ doubles the instance cost versus single-AZ — the standby is a full instance. This is the single largest HA premium in the platform (~$55/month at baseline size) and directly purchases the ~60-second failover RTO (NFR-016). Storage (gp3) and backup storage (free up to 100% of allocated storage; charged beyond) are secondary. ElastiCache's replica doubles cache cost for automatic failover and read distribution; the cache itself is a cost optimization at the system level — every cache hit avoids RDS load that would otherwise force earlier instance-class upsizing (docs/03-system-architecture.md Section 13).

### 5.4 Ingress

CloudFront's per-GB transfer rate undercuts ALB-direct internet egress, and every cache hit eliminates origin processing entirely (docs/04-network-design.md Section 20, CloudFront Savings) — the CDN is cost-negative at meaningful cache hit ratios. WAF's ~$13/month is the fixed price of L7 inspection on 100% of requests; per-request WAF cost scales linearly and is revisited in Section 9.

### 5.5 Observability and Compliance

The observability spend (~$37/month) is bounded by the policies in docs/08-observability.md: retention classes cap log storage, sampling caps X-Ray, lifecycle rules cap S3. The compliance spend (~$43/month for CloudTrail/Config/GuardDuty/Security Hub) is the audit baseline required by COMP-001 through COMP-004 — it is a floor, not a tunable. Config is the component to watch: its per-item recording cost scales with resource churn, and a misbehaving reconciliation loop shows up in Config spend first (Section 11).

---

## 6. Non-Production Environment Costs

Dev and staging apply the NFR-023 toggles per the environment table in docs/06-infrastructure-design.md Section 7:

| Line Item | dev | staging | production |
|---|---|---|---|
| NAT Gateways | 1 (~$32) | 2 (~$64) | 2 (~$64) |
| RDS | single-AZ db.t4g.micro (~$25) | Multi-AZ db.t4g.medium (~$125) | Multi-AZ db.t4g.medium (~$125) |
| ElastiCache | single node t4g.micro (~$12) | primary + replica (~$50) | primary + replica (~$50) |
| ECS floor | 1 task (~$15) | 2 tasks (~$35) | 2 tasks + scale-out (~$40) |
| Interface endpoints | 2 AZs (~$100)* | 2 AZs (~$100) | 2 AZs (~$100) |
| Ingress + observability + misc | ~$60 | ~$100 | ~$130 |
| Compliance (account-level, shared) | — | — | ~$43 |
| **Approximate total** | **≈ $245** | **≈ $475** | **≈ $533** |

*Endpoint ENIs remain in both AZ subnets in dev even with one NAT Gateway: endpoint hours are the availability path for AWS service traffic, and halving them saves $50/month while making a dev-vs-prod behavioral difference. Parity wins (NFR-027 spirit).

Account-level compliance services (CloudTrail, Config, GuardDuty, Security Hub) are provisioned once for the single v1 account (docs/06-infrastructure-design.md Section 4.9) and attributed to production in this model.

**Full platform total (all three environments): ≈ $1,250/month.** Staging's near-production cost is the price of production parity (docs/01-vision.md Section 4.2) — a staging environment cheap enough to be different is expensive in undetected regressions.

---

## 7. Structural Cost Optimizations

Optimizations already embedded in the architecture, traceable to the Architecture Diagram's Cost Optimization panel and docs/01-vision.md Section 5:

| Optimization | Mechanism | Bounded Cost Class |
|---|---|---|
| VPC endpoints reduce NAT costs | AWS service traffic bypasses NAT data processing (docs/04-network-design.md Section 20) | Traffic-proportional NAT charges → fixed endpoint hours |
| Right-sizing (ECS, RDS, logs) | Task/instance sizing reviewed against Container Insights and RDS metrics (docs/08-observability.md Section 5) | Idle allocation |
| Autoscaling min/max/target | Capacity floor per environment; ceiling caps runaway scale-out (FR-016) | Compute spend range |
| ECR lifecycle policies | Untagged expiry + tagged count cap (FR-043) | Registry storage growth |
| CloudWatch log retention | Explicit per-class retention (NFR-026, OPS-003) | Log storage growth |
| S3 intelligent tiering on log buckets | Lifecycle transitions for access/audit logs before expiry | Cold log storage |
| CloudFront caching + compression | Cache hits eliminate origin work; compression cuts transfer volume (docs/04-network-design.md Section 20) | Origin and transfer costs |
| Per-AZ NAT affinity | No cross-AZ transfer on the egress path (NET-005) | Cross-AZ charges |
| Trace sampling | Reservoir + 5% (docs/08-observability.md Section 8) | X-Ray per-trace costs |
| Serverless-first platform services | Fargate, NAT Gateway, managed endpoints — no idle instances anywhere | Idle capacity, ops labor |

The common pattern, restating the Section 2 goal: each control converts an unbounded or traffic-proportional cost into a policy-bounded or fixed one. Optimization work beyond this list is deferred until observability data justifies it (P5: Observability Before Optimization).

---

## 8. Cost of the Security and Compliance Baseline

Security controls with nonzero cost, and what each buys — stated explicitly because Security by Default (docs/01-vision.md Section 4.3) means none of these is removable to save money:

| Control | Monthly Cost | What It Buys |
|---|---|---|
| WAF managed rule groups | ~$13 | L7 filtering at the edge (T1 in docs/05-security-model.md Section 3.1) |
| Interface endpoints (security share) | included in $100 | No internet path for AWS API calls (T4 exfiltration surface reduction) |
| KMS CMKs × 5 | ~$8 | Key-class isolation and auditable key usage (docs/05-security-model.md Section 9.1) |
| Secrets Manager + rotation Lambdas | ~$3 | 30-day bounded credential windows (SEC-004) |
| GuardDuty | ~$15 | Continuous threat detection (COMP-003) |
| Security Hub | ~$10 | Posture aggregation and release gating (COMP-004) |
| AWS Config | ~$15 | Continuous compliance evidence (COMP-002) |
| CloudTrail + audit storage | ~$3 | Tamper-evident attribution (COMP-001, COMP-006) |
| Second NAT + RDS standby + Redis replica | ~$150 | The 99.9% availability target (NFR-001) |
| **Security + HA baseline** | **≈ $217/month** | |

Roughly 40% of the production bill is the security and availability baseline. This is the quantified form of the docs/01-vision.md Section 4.2 tradeoff: production readiness as a baseline costs real money from day one, and the alternative — retrofitting these controls after an incident — is priced in incidents.

Deliberately *not* purchased in v1, with rationale: Shield Advanced (~$3,000/month, per docs/05-security-model.md Section 14 — Shield Standard suffices at v1 scale), AWS Network Firewall (deferred with the FQDN egress roadmap item), OpenSearch (deferred until log volume justifies it, docs/01-vision.md Section 6).

---

## 9. Cost Scaling Behavior

How the bill moves as the Section 3 assumptions grow, by cost class:

**Fixed (does not move with traffic):** NAT hours, endpoint hours, KMS keys, ALB hours, hosted zone, compliance baseline, dashboard/alarms. ≈ $250/month regardless of load.

**Step functions (move with capacity decisions):** RDS instance class, ElastiCache node type, autoscaling min/max changes. Each step is a reviewed Terraform change — capacity cost changes are PRs, never surprises (docs/06-infrastructure-design.md Section 8).

**Linear with traffic:** Fargate task-hours (via autoscaling), CloudFront requests/transfer, WAF requests, ALB LCUs, log ingestion, NAT data processing for external APIs. At 10× traffic (~50M requests/month), the linear class grows to roughly $400–500/month while the fixed class is unchanged — total ≈ $900–1,000/month, with RDS/Redis step-ups as the wildcard depending on cache hit ratio.

**Scaling watchpoints, in priority order:**
1. **RDS write path** — the first architectural (not financial) ceiling; the single-primary constraint (docs/03-system-architecture.md Section 10) means sustained write growth forces the v2 read-replica/scaling conversation before cost becomes the issue.
2. **Log ingestion** — linear at $0.50/GB with a per-request multiplier under operator control (log verbosity); the first thing to tune at scale.
3. **Cache hit ratio** — the highest-leverage cost variable in the system: it simultaneously moves CloudFront origin volume, Fargate task count, and RDS sizing.

---

## 10. Cost Monitoring and Governance

Cost observability uses the platform's existing patterns (docs/08-observability.md), plus AWS-native billing controls:

- **Tag-based attribution.** The mandatory tag set (`Project`, `Environment`, `ManagedBy`, `Owner` — NFR-025) is activated as cost allocation tags, making per-environment spend directly reportable in Cost Explorer. The structural tag guarantee (docs/06-infrastructure-design.md Section 9) is what makes the attribution complete.
- **AWS Budgets** per environment with actual and forecasted thresholds (e.g., 80%/100% of the Section 4/6 baselines), alerting to the warning SNS topic — cost anomalies enter the same notification path as operational anomalies (OPS-010 routing).
- **Cost anomaly signals in existing telemetry:** NAT `BytesOutToDestination` (docs/08-observability.md Section 5.1) is the leading indicator for an egress-cost anomaly — and simultaneously a possible exfiltration indicator (docs/05-security-model.md T4), one metric serving both budgets and security; CloudWatch ingestion volume and Config item counts are the equivalent leading indicators for their line items.
- **Monthly review cadence** (docs/04-network-design.md Section 20, Optimization Strategy): NAT data processing review — a new high-volume traffic stream triggers a VPC endpoint evaluation; right-sizing review against Container Insights and RDS utilization.
- **Toggle audit:** the production `.tfvars` review rule (docs/06-infrastructure-design.md Section 7) works in both directions — no HA toggle disabled in production, no unnecessary HA paid for in dev.

---

## 11. Cost Failure Scenarios

| Scenario | Cost Impact | Detection | Bound / Recovery |
|---|---|---|---|
| Runaway autoscaling (bug or attack drives CPU) | Fargate spend up to the configured max task count — and no further | ECS task count and CPU alarms (docs/08-observability.md Section 6.1); Budgets forecast alert | `max_task_count` is a hard ceiling (FR-016); WAF rate controls available for abusive traffic |
| Log flood (debug logging shipped to production) | CloudWatch ingestion at $0.50/GB on the flooded volume | Ingestion volume anomaly; Budgets | Retention caps storage exposure; fix is a config rollback through the pipeline |
| NAT data spike (new dependency routed via NAT) | $0.045/GB on the new stream | NAT bytes metric watchpoint (Section 10) | Endpoint evaluation per the monthly review; possibly a new interface endpoint |
| ECR growth unbounded | Storage growth per image | Lifecycle policy prevents it structurally (FR-043) | Untagged expiry + tag count cap; no operator action needed |
| Config recording storm (resource churn loop) | Per-item recording charges spike | Config item count; Budgets | Identify the churning resource via Config timeline; fix the loop through the pipeline |
| Orphaned resources after partial apply | Paying for resources not serving | Drift detection (NFR-019) surfaces unmanaged/inconsistent state | Infrastructure rollback runbook reconciles (docs/07-ci-cd-design.md Section 9.2) |
| Athena query over unpartitioned range | Per-query scan cost spike | Query cost visible per execution | Partition projection bounds scans (docs/08-observability.md Section 10); 90-day lifecycle caps the scannable universe |
| DDoS-scale request flood | CloudFront/WAF per-request costs scale with the flood | CloudFront request anomaly; Budgets forecast | Shield Standard absorbs L3/L4; WAF rate-based rules cap L7 amplification; per-request costs at CloudFront prices are the residual exposure (accepted v1 posture, docs/05-security-model.md Section 14) |

The design property mirrored from the availability failure tables: every cost failure mode has a structural bound (a ceiling, a policy, a lifecycle rule) and a detection path that fires before the invoice does.

---

## 12. Design Tradeoffs

| Decision | Cheaper Alternative | Choice | Rationale |
|---|---|---|---|
| Two NAT Gateways | One shared NAT (~$32/month saved) | Two, per-AZ | Egress AZ fault isolation; the exact tradeoff documented in docs/04-network-design.md Section 23. Dev takes the cheaper path via NFR-023. |
| RDS Multi-AZ | Single-AZ (~$55/month saved) | Multi-AZ in production/staging | ~60s automatic failover vs restore-from-backup RTO; NFR-016 is unachievable single-AZ. |
| 7 interface endpoints × 2 AZs | NAT-routed AWS traffic (~$100/month saved at low volume) | Endpoints | Cost-bounded at scale + security property (docs/05-security-model.md Section 7); the "saving" inverts as traffic grows and reopens the internet path immediately. |
| Redis replica | Single cache node (~$25/month saved) | Primary + replica in production/staging | Failover without cold-cache RDS load spike; a cold cache during an incident converts a cache failure into a database capacity event. |
| Staging at production parity | Minimal staging (~$230/month saved) | Parity | The staging-production gap is where undetected regressions live (docs/01-vision.md Section 4.2); parity is cheaper than the incidents it prevents. |
| On-demand Fargate | Fargate Spot / Compute Savings Plans | On-demand in v1 | Spot requires interruption tolerance engineering; Savings Plans require utilization history to size correctly. Both are P5-appropriate *after* observability data accumulates (Section 14). |
| CloudWatch stack | Self-managed Prometheus/Grafana (lower marginal cost at scale) | CloudWatch | Zero operational labor cost; the crossover point where self-managed becomes cheaper in total cost (including engineer time) is far beyond v1 volumes (docs/08-observability.md Section 14). |

---

## 13. Constraints

- **Estimates, not commitments.** All figures are us-east-1 on-demand estimates at the Section 3 assumptions; AWS pricing changes and traffic reality supersede this document. The structure (cost classes, bounds, watchpoints) is the durable content; the dollar figures are calibration.
- **No enterprise discount instruments.** The model assumes no EDP, no Reserved Instances, no Savings Plans (docs/03-system-architecture.md Section 14: production-viable without enterprise budget). Adopters with commitment capacity apply their own instruments on top.
- **Compliance floor is non-negotiable.** COMP-001 through COMP-005 costs and audit retention floors cannot be tuned down (docs/08-observability.md Section 15); the toggles of NFR-023 apply only to the HA components it names.
- **Single-account attribution.** Environment cost separation relies on tags within one account; per-account billing separation arrives with the v2 multi-account structure.
- **Security baseline is not a cost lever.** Per docs/01-vision.md Section 4.3, security is not a configuration option — Section 8's line items are excluded from cost-reduction scope by design.

---

## 14. Future Enhancements

Sequencing governed by docs/10-roadmap.md:

- **S3 Intelligent-Tiering / lifecycle refinement** on audit buckets as multi-year retention accumulates (the diagram's S3 Intelligent-Tiering roadmap item).
- **Compute Savings Plans** once 6+ months of Fargate utilization history establishes a defensible commitment size (P5 applied to purchasing).
- **Fargate Spot for dev** — interruption-tolerant by definition; the first environment where Spot's discount is free of engineering cost.
- **CloudWatch Log data protection / ingestion filtering** — drop known-noise log classes at ingestion when volume growth makes the $0.50/GB line significant.
- **Cost anomaly detection (AWS Cost Anomaly Detection)** — ML-based anomaly alerts supplementing static Budgets thresholds, mirroring the anomaly-detection alarm enhancement in docs/08-observability.md Section 16.
- **Multi-account cost boundaries** — per-environment accounts convert tag-based attribution into account-native billing separation.

---

## 15. Cost Summary

CloudWalker production costs approximately $533/month at the modeled baseline; the full three-environment platform approximately $1,250/month. The bill decomposes into a fixed platform floor (~$250), a deliberate security-and-availability baseline (~$217, non-negotiable by design), and a traffic-proportional remainder that scales linearly with load under hard structural ceilings.

The architecture's cost philosophy is the same as its security philosophy: structural over procedural. Costs that could grow without bound — logs, images, traces, task counts, NAT traffic — are bounded by policy objects (retention rules, lifecycle policies, autoscaling maxima, endpoints) rather than by vigilance. The remaining cost risks are enumerated with their detection paths, and cost telemetry rides the same alarm-and-notification infrastructure as operational telemetry.

The final document, docs/10-roadmap.md, sequences everything this documentation set has deferred — the v2 items whose costs and capabilities extend this baseline.

---

| Version | Date | Author | Summary |
|---|---|---|---|
| 1.0.0 | 2026-07-21 | CloudWalker Core Team | Initial cost analysis |

---

*This document is the cost model of record for CloudWalker v1.0. Architectural changes with material cost impact require an update to this document at the point of decision (P7). Dollar figures are recalibrated against actual billing data after production traffic is established.*
