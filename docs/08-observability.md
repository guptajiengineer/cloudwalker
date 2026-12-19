# CloudWalker Observability Design

**Project:** CloudWalker
**Document:** docs/08-observability.md
**Version:** 1.0.0
**Status:** Active
**Owner:** CloudWalker Core Team
**Last Updated:** 2026-07-21

---

## Table of Contents

1. [Purpose](#1-purpose)
2. [Observability Design Goals](#2-observability-design-goals)
3. [Telemetry Architecture](#3-telemetry-architecture)
4. [Logging Design](#4-logging-design)
5. [Metrics Design](#5-metrics-design)
6. [Alarm Design](#6-alarm-design)
7. [Notification and Escalation](#7-notification-and-escalation)
8. [Distributed Tracing](#8-distributed-tracing)
9. [Dashboards](#9-dashboards)
10. [Access Log Analytics](#10-access-log-analytics)
11. [Audit and Compliance Observability](#11-audit-and-compliance-observability)
12. [Operational Workflows](#12-operational-workflows)
13. [Failure Scenarios](#13-failure-scenarios)
14. [Design Tradeoffs](#14-design-tradeoffs)
15. [Constraints](#15-constraints)
16. [Future Enhancements](#16-future-enhancements)
17. [Observability Summary](#17-observability-summary)

---

## 1. Purpose

This document specifies the CloudWalker observability implementation: what telemetry every component emits, where it is stored and for how long, which conditions raise alarms, how alerts route to humans, and the workflows that turn telemetry into answers.

### Relationship with Prior Documents

- **docs/01-vision.md** — establishes G4 (meaningful observability without custom wiring), P5 (Observability Before Optimization: no component ships without logs, metrics, and at least one alarm), and Section 4.4's two operator questions: "what is the system doing right now" and "what happened at a specific time in the past."
- **docs/02-requirements.md** — defines the binding requirements: FR-035 through FR-040 (logs, alarms, SNS, X-Ray, ALB access logs, Athena), OPS-001 through OPS-004 and OPS-009/OPS-010 (dashboards, alarm coverage, retention, delivery, coverage, escalation), NFR-026 (explicit retention), OBS classification.
- **docs/03-system-architecture.md** — Sections 4.34 through 4.44 define each observability component's architectural role; Section 11 defines the observability architecture this document turns into a full specification.
- **docs/05-security-model.md** — Section 11 defines the detective controls whose telemetry this stack carries; Section 12.3 defines the forensic toolchain this stack serves.
- **docs/06-infrastructure-design.md** — Section 4.8 defines `modules/observability` as the provisioning unit for everything specified here.
- **docs/07-ci-cd-design.md** — defines the pipeline events (Stage 12 notifications, validation failures) that enter this stack through SNS.

All resources specified here are Terraform-provisioned (FR-001, OPS-001 acceptance criteria). A dashboard, alarm, or log group created manually is drift.

---

## 2. Observability Design Goals

**Answer both operator questions without custom tooling.** Real-time state via dashboards and metrics; historical state via retained logs, traces, and Athena-queryable access logs (docs/01-vision.md Section 4.4).

**No blind components.** Every component in the Architecture Diagram emits at least one metric visible in CloudWatch (OPS-009); every service ships with defined log output, metrics, and at least one alarm before it is considered done (P5).

**Signal over noise.** Every alarm is actionable: it maps to a known failure mode with a runbook or an obvious diagnostic path. An alarm that pages a human with no action available is a design defect and is either re-thresholded, downgraded to warning, or deleted. Severity separation (OPS-010) exists so critical pages remain rare and meaningful.

**Structured at the source.** Application logs are structured JSON at emission, so metric extraction, filtering, and forensic queries need no parsing infrastructure (docs/03-system-architecture.md Section 4.34).

**Cost-bounded by policy.** Every log group has an explicit retention period — "Never Expire" is prohibited (NFR-026). Retention follows data classification, not default settings (OPS-003).

**Tamper-resistant audit.** Audit telemetry (CloudTrail, Config) is stored with independent encryption and access control so that no platform-role compromise can erase the record (docs/05-security-model.md Section 12.3).

---

## 3. Telemetry Architecture

Four telemetry types flow through defined paths to defined stores:

```
SOURCES                        TRANSPORT                    STORE                     CONSUMPTION
─────────                      ─────────                    ─────                     ───────────
ECS app containers ──────────► awslogs driver ────────────► CloudWatch Logs ────────► Logs Insights, metric filters
                               (via CW Logs VPC endpoint)
VPC ENIs ─────────────────────► Flow Logs service ─────────► CloudWatch Logs ────────► GuardDuty, forensics
Rotation Lambdas ─────────────► Lambda logging ────────────► CloudWatch Logs ────────► rotation failure alarms
ALB ──────────────────────────► access log delivery ───────► S3 log bucket ──────────► Athena (FR-040)
WAF ──────────────────────────► WAF logging ───────────────► S3 log bucket ──────────► Athena, rule tuning
AWS services (ALB/ECS/RDS/
  Redis/CloudFront/WAF/NAT) ──► native metrics ────────────► CloudWatch Metrics ─────► dashboards, alarms
App custom metrics ───────────► metric filters / PutMetricData ► CloudWatch Metrics ──► dashboards, alarms
App request spans ────────────► X-Ray daemon sidecar ──────► X-Ray ──────────────────► service map, trace search
AWS API activity ─────────────► CloudTrail ────────────────► S3 audit bucket ────────► forensics, attribution
Resource config changes ──────► AWS Config ────────────────► Config store / S3 ──────► compliance evaluation
Alarms + pipeline events ─────► SNS (critical / warning) ──► subscriptions ──────────► PagerDuty, Slack, Email
```

Two structural properties:

- **In-VPC telemetry never crosses the internet.** ECS log writes use the CloudWatch Logs interface endpoint; X-Ray segments go via the task-local daemon; Flow Logs are service-plane. This is the private-by-default principle applied to telemetry (docs/04-network-design.md Section 10).
- **The observability stack is off the serving path.** No user request depends on CloudWatch, X-Ray, or SNS availability. Telemetry failure degrades visibility, never availability (Section 13).

---

## 4. Logging Design

### 4.1 Log Group Inventory and Retention

Retention follows the OPS-003 classification exactly: application 30 days, access 90 days, audit ≥1 year. Every group has explicit `retentionInDays` (NFR-026).

| Log Group / Store | Contents | Class | Retention | Requirement |
|---|---|---|---|---|
| `/cloudwalker/<env>/app` | Structured JSON application logs from ECS tasks (`awslogs` driver, stream per task) | Application | 30 days | FR-035 |
| `/cloudwalker/<env>/vpc-flow-logs` | ALL-traffic flow records (docs/04-network-design.md Section 4) | Application | 30 days | COMP-003 input |
| `/cloudwalker/<env>/rotation-lambda` | Secrets rotation function execution logs | Application | 30 days | SEC-004 support |
| `/cloudwalker/<env>/ecs-events` | ECS deployment and service events | Application | 30 days | FR-033 evidence |
| S3: ALB access logs | Raw ALB access log objects | Access | 90 days (lifecycle) | FR-039, OPS-003 |
| S3: WAF logs | WAF decision records per request | Access | 90 days (lifecycle) | FR-014 forensics |
| S3: CloudTrail | All API activity, log file validation enabled | Audit | ≥365 days (lifecycle) | COMP-001, COMP-005 |
| S3: AWS Config | Configuration snapshots and history | Audit | ≥365 days (lifecycle) | COMP-002, COMP-005 |

All S3 log buckets: versioning enabled (FR-045, DR-003), SSE-KMS with the logging or audit CMK per docs/05-security-model.md Section 9.1, public access blocked, write access restricted to the emitting service principal (FR-039 acceptance criteria).

### 4.2 Structured Log Contract

Application containers write single-line JSON to stdout. Minimum field contract:

| Field | Purpose |
|---|---|
| `timestamp` | ISO 8601, UTC |
| `level` | `DEBUG` \| `INFO` \| `WARN` \| `ERROR` |
| `message` | Human-readable event description |
| `request_id` | Correlates log lines within one request |
| `trace_id` | X-Ray trace ID, joining logs to traces (Section 8) |
| `duration_ms` | Present on request-completion lines; feeds latency metric filters |
| `status_code` | Present on request-completion lines; feeds error metric filters |

The contract exists because metric filters (Section 5.2) and forensic queries depend on stable field names. A log format change is a breaking change to the observability stack and is reviewed as such. Secret values in any log field violate SEC-020 and are covered by the log-sampling audit defined there.

### 4.3 Log Consumption

- **CloudWatch Logs Insights** is the interactive query interface for application and flow logs — the "what happened at time T" tool for the 30-day window.
- **Metric filters** convert structured fields into CloudWatch metrics continuously (Section 5.2).
- **Flow logs** feed GuardDuty continuously and support the TB-3/TB-4 detection mapping (docs/05-security-model.md Section 11).

---

## 5. Metrics Design

### 5.1 Native Metrics of Record

The metric set per component, consolidating docs/03-system-architecture.md Section 11 (OPS-009 coverage — every diagram component emits):

| Component | Metrics of Record |
|---|---|
| ALB | `RequestCount`, `HTTPCode_ELB_5XX_Count`, `HTTPCode_Target_5XX_Count`, `TargetResponseTime`, `HealthyHostCount`, `UnHealthyHostCount` |
| ECS | `CPUUtilization`, `MemoryUtilization`, `RunningTaskCount` (Container Insights), deployment events |
| RDS | `CPUUtilization`, `DatabaseConnections`, `FreeStorageSpace`, `ReadLatency`, `WriteLatency`, `ReplicaLag` |
| ElastiCache | `CurrConnections`, `ReplicationLag`, `Evictions`, `CacheHits`, `CacheMisses`, `EngineCPUUtilization` |
| CloudFront | `Requests`, `4xxErrorRate`, `5xxErrorRate`, `BytesDownloaded`, cache hit rate |
| WAF | `AllowedRequests`, `BlockedRequests`, `CountedRequests` per rule group |
| NAT Gateway | `BytesOutToDestination`, `ErrorPortAllocation`, `PacketsDropCount` |
| SNS/Lambda (rotation) | `NumberOfNotificationsFailed`, rotation Lambda `Errors`/`Duration` |

Container Insights is enabled on the ECS cluster (per the Architecture Diagram's Observability panel) to provide task-level CPU/memory granularity beyond service-level averages.

### 5.2 Derived Application Metrics

Metric filters over the structured log contract (Section 4.2) produce, under the `CloudWalker/<env>` namespace:

| Metric | Source | Purpose |
|---|---|---|
| `AppErrorCount` | Count of `level = "ERROR"` lines | Application-level error signal independent of HTTP status |
| `App5xxCount` | Count of `status_code >= 500` lines | Cross-check against ALB target 5xx |
| `RequestLatencyP95` | `duration_ms` distribution | Application-measured latency, excluding ALB/CDN overhead (isolates the tier when NFR-005 is investigated) |

Custom `PutMetricData` emission is available to the application via the task role's namespace-scoped grant (docs/05-security-model.md Section 5.5) but metric filters are preferred: they add no application code path and no API call volume.

### 5.3 Metric Retention

CloudWatch metric retention is AWS-managed (15 months with progressive resolution rollup). No configuration decision is required; the 15-month horizon exceeds all operational analysis windows in this document.

---

## 6. Alarm Design

### 6.1 Alarm Inventory

The alarm set implements FR-036 and docs/03-system-architecture.md Section 4.36, with severity per OPS-010. Thresholds are environment-variable-configurable in `modules/observability`; values below are the production defaults of record.

| # | Alarm | Metric / Condition | Threshold (production) | Severity | Rationale |
|---|---|---|---|---|---|
| 1 | ALB target 5xx rate | `HTTPCode_Target_5XX_Count` / `RequestCount` | > 1% over 2 × 5-min periods | Critical | User-visible failure; primary NFR-017 signal |
| 2 | ALB unhealthy hosts | `UnHealthyHostCount` | > 0 sustained 5 min | Critical | Capacity degradation; precursor to alarm 1 |
| 3 | ALB ELB 5xx | `HTTPCode_ELB_5XX_Count` | > 10 over 5 min | Critical | No-healthy-target or ALB-level failure (502/503 class) |
| 4 | ECS CPU high | `CPUUtilization` (service avg) | > 80% over 3 × 5-min periods | Warning | Above the autoscaling target; sustained breach means scaling is lagging or at max |
| 5 | ECS memory high | `MemoryUtilization` (service avg) | > 80% over 3 × 5-min periods | Warning | Memory pressure precedes OOM task kills |
| 6 | ECS task count below minimum | `RunningTaskCount` < configured min | breach for 5 min | Critical | Scheduler failing to maintain the floor (NFR-006) |
| 7 | RDS CPU high | `CPUUtilization` | > 80% over 3 × 5-min periods | Warning | Read-offload (Redis) or capacity review trigger |
| 8 | RDS storage low | `FreeStorageSpace` | < 15% of allocated | Critical | Storage exhaustion halts writes; slow-moving but fatal |
| 9 | RDS connections high | `DatabaseConnections` | > 80% of `max_connections` | Warning | Connection pool misconfiguration signal (docs/04-network-design.md Section 19) |
| 10 | Redis replication lag | `ReplicationLag` | > 30 s sustained 5 min | Warning | Failover would lose more cache state; replica health signal |
| 11 | Redis evictions | `Evictions` | > 0 sustained 15 min | Warning | Cache undersized for working set; hit rate degrading |
| 12 | App error rate | `AppErrorCount` | > threshold over 5 min | Warning | Application-level failures invisible to HTTP metrics |
| 13 | Rotation failure | rotation Lambda `Errors` | ≥ 1 | Warning; Critical after 2nd missed cycle | SEC-004 escalation model (docs/05-security-model.md Section 8.3) |
| 14 | Drift detected | drift-check workflow signal | any drift | Warning | NFR-019; re-alerts each cycle until reconciled |
| 15 | Composite: availability | Alarms 1 AND 2/3 states | composite rule | Critical | NFR-001 measurement input; suppresses duplicate pages during one incident |

**Evaluation design decisions:** multi-period evaluation on utilization alarms suppresses transient spikes (a single 5-minute CPU burst is autoscaling's job, not a human's — FR-016); single-period evaluation on integrity alarms (unhealthy hosts, task floor, rotation) because those are never transient-acceptable. The composite alarm (15) exists to page once per availability incident rather than three times.

### 6.2 Alarm Coverage Rule

Every architecture component with a failure mode listed in docs/03-system-architecture.md Section 12 maps to at least one alarm above or to a managed-service failure handled by AWS (CloudFront, IGW, Route 53 — where no operator action exists, no page is generated; the composite availability alarm still fires if user impact results). OPS-002's 100%-coverage acceptance criterion is verified against this table.

---

## 7. Notification and Escalation

Two SNS topics implement the OPS-010 severity separation (docs/03-system-architecture.md Section 4.37):

| Topic | Subscribers | Receives |
|---|---|---|
| `cloudwalker-<env>-alerts-critical` | PagerDuty, Slack, Email | Critical alarms (Section 6.1), production pipeline failures (docs/07-ci-cd-design.md Stage 12) |
| `cloudwalker-<env>-alerts-warning` | Slack, Email | Warning alarms, non-production pipeline failures, drift notifications |

Delivery contract: subscribed endpoints receive within 60 seconds of publish (FR-037, OPS-004). Slack delivery uses a Lambda subscriber that formats the alarm payload with links to the relevant dashboard and runbook (docs/03-system-architecture.md Section 11: actionable alerts carry their diagnostic path with them).

**Escalation semantics:** Critical = a human acts now (PagerDuty pages on-call). Warning = a human acts this business day (Slack visibility). There is no "informational" alarm tier — telemetry that requires no action belongs on a dashboard, not in a notification channel. This is the signal-over-noise goal enforced at the routing layer.

Environment differentiation per docs/06-infrastructure-design.md Section 7: dev and staging route everything to Slack only; PagerDuty subscribes to production critical only.

---

## 8. Distributed Tracing

X-Ray provides request-level latency and error attribution across the ALB → ECS → RDS/Redis path (FR-038, docs/03-system-architecture.md Section 4.38).

**Instrumentation model:**
- X-Ray daemon runs as a sidecar container in each ECS task (task definition per docs/03-system-architecture.md Section 4.20); the application uses the X-Ray SDK to emit segments to the local daemon over UDP 2000, task-local traffic only.
- The SDK instruments inbound HTTP handling and outbound PostgreSQL/Redis clients, producing subsegments per downstream call.
- `trace_id` is written into every structured log line (Section 4.2), making log↔trace correlation a field join rather than a timestamp guess.

**Sampling:** the default X-Ray reservoir (1 req/s) plus 5% of additional traffic per service, adjustable via Terraform-managed sampling rules. Rationale: full tracing at production volume multiplies cost without proportional diagnostic value; the reservoir guarantees baseline visibility even at low traffic, and sampling rules can be raised temporarily during an investigation without redeployment.

**Consumption:** the service map answers "where is latency introduced" (the question CloudWatch metrics cannot answer at request granularity — docs/03-system-architecture.md Section 4.38); trace search filtered by error status or latency percentile is the entry point for tail-latency investigations (FR-038 acceptance criteria: complete segment sets with no missing subsegments).

---

## 9. Dashboards

One operational dashboard per environment (OPS-001), Terraform-provisioned from JSON definitions under `monitoring/` (docs/06-infrastructure-design.md Section 3), rendering four component groups in a single view:

| Row | Widgets |
|---|---|
| Ingress | CloudFront requests + error rates + cache hit rate; WAF allowed/blocked; ALB request count, 5xx rates, `TargetResponseTime` p50/p95/p99 |
| Compute | ECS running task count vs min/max, CPU/memory utilization vs autoscaling target, deployment events annotated |
| Data | RDS CPU, connections, free storage, read/write latency; Redis hit rate, evictions, replication lag, connections |
| Platform | NAT bytes processed (cost signal), rotation Lambda status, alarm state summary, recent pipeline outcomes |

Design rules: the dashboard answers "what is the system doing right now" in one screen without console navigation (docs/03-system-architecture.md Section 11); alarm thresholds are drawn as horizontal annotations on their metric widgets so an operator sees distance-to-alarm, not just current value; deployment events are annotated on compute widgets so "did the deploy cause this" is answerable visually (the first question of most incidents).

---

## 10. Access Log Analytics

Athena over the ALB access log bucket (FR-040) with a partition-projected table matching the ALB log format exactly (FR-040 acceptance criteria: zero parsing errors). WAF logs receive the same treatment in a second table. Standing named queries are committed alongside the table definitions:

| Query | Use Case |
|---|---|
| Requests by client IP over window | Incident forensics: suspect-IP activity reconstruction (docs/05-security-model.md Section 12.3) |
| 4xx/5xx by path and hour | Error localization; deployment regression triage |
| Blocked vs allowed by WAF rule group | WAF rule tuning per docs/03-system-architecture.md Section 11 |
| Requests missing/failing origin-verify (403 fixed responses) | Direct-ALB-access attempt monitoring (T2 in docs/05-security-model.md Section 3.2) |
| Request rate by path and hour | Capacity planning; cache policy tuning input |
| Latency percentiles by path | NFR-005 verification at the ALB tier |

Athena is query-priced per data scanned; the 90-day lifecycle (Section 4.1) plus partition projection bound both storage and per-query cost. Athena is deliberately not on any real-time path — it is the historical half of the two operator questions (docs/03-system-architecture.md Section 4.43).

---

## 11. Audit and Compliance Observability

The account-level detective services (COMP-001 through COMP-004) are specified as security controls in docs/05-security-model.md Section 11; this section defines only their observability integration:

- **CloudTrail** is queryable for attribution workflows (Section 12); its S3 audit store is independent of the operational logging stack, with the audit CMK access model of docs/05-security-model.md Section 9.1.
- **AWS Config** compliance state surfaces in Security Hub; noncompliance events publish to the warning SNS topic, entering the same notification path as operational alarms — compliance drift is treated as an operational signal, not a quarterly report.
- **GuardDuty** high-severity findings publish to the critical SNS topic via EventBridge routing; lower severities aggregate in Security Hub for periodic review (docs/03-system-architecture.md Section 11: posture review is regular hygiene, not incident-only).
- **Security Hub** is the single-pane posture view and a release gate input (Definition of Done item 3, docs/02-requirements.md Section 11).

The integration principle: security telemetry and operational telemetry share the notification and escalation infrastructure (Section 7) but never share storage or access control — an operator investigating a latency issue needs no audit-bucket access, and a platform-role compromise reaches no audit history.

---

## 12. Operational Workflows

The toolchain composition for the three recurring workflows (extending docs/03-system-architecture.md Section 11):

**Day-to-day operation.** Dashboard (Section 9) → alarm fires → SNS → Slack/PagerDuty with dashboard and runbook links → operator assesses distance-to-alarm context on the dashboard.

**Incident investigation.** Entry from an alarm or user report: (1) dashboard for scope — which tier, which AZ, since when; deployment annotation for "did we cause this"; (2) X-Ray service map for latency/error attribution to a hop; (3) Logs Insights on the app log group filtered by `trace_id`/`request_id` for request-level reconstruction; (4) Athena for access-pattern context beyond the app's own logging; (5) CloudTrail if infrastructure change is suspected — correlating change events to pipeline runs and commits (COMP-006). Security-flavored incidents continue into the forensic toolchain of docs/05-security-model.md Section 12.3.

**Post-deployment verification.** Pipeline Stage 11 (docs/07-ci-cd-design.md) is the automated gate; the human follow-up is the dashboard's compute row with the deployment annotation — error rates and latency vs pre-deploy baseline. NFR-017's zero-downtime criterion is measured here across ten consecutive deployments.

**Availability accounting.** NFR-001 (99.9% monthly) is measured from the composite availability alarm's state history over each 30-day window (alarm 15, Section 6.1) — the alarm is the measurement instrument, not just the pager.

---

## 13. Failure Scenarios

| Failure | Impact | Recovery | Mitigation |
|---|---|---|---|
| CloudWatch Logs unavailable | Log delivery from tasks buffers, then drops on sustained outage; serving unaffected (`awslogs` non-blocking mode) | AWS-managed recovery; gap is bounded and visible as a stream discontinuity | Off-serving-path design (Section 3); non-blocking log driver is deliberate — logging must never block requests |
| CloudWatch Metrics/Alarms delayed | Alarm evaluation lags; detection latency increases | AWS-managed recovery | Composite alarm insufficient-data handling treats missing data as `missing`, not `ok` — alarms fail toward attention, not silence |
| SNS delivery failure | Alarms fire but notifications don't arrive | `NumberOfNotificationsFailed` metric on the topic; PagerDuty and Slack are independent subscription paths — both failing simultaneously is required for a silent page | Multi-channel subscriptions (OPS-004); pipeline outcome remains visible in GitHub regardless (docs/07-ci-cd-design.md Section 12) |
| X-Ray daemon failure in a task | That task's traces lost; requests unaffected (UDP fire-and-forget) | Task replacement restores the sidecar | Tracing is sampled telemetry, never a dependency; log-based investigation remains fully available |
| ALB log delivery interruption | Access log gap in S3 | AWS-managed delivery retry; gap visible in object timeline | ALB metrics (CloudWatch) independently cover the same window at aggregate level |
| Athena query failure / table drift | Historical queries blocked | Recreate table from committed definition (Terraform-managed) | Table schema in code, not console (FR-001) |
| Alarm misconfiguration (threshold wrong) | False pages or missed detection | Threshold change via PR, like any infrastructure change | Thresholds are Terraform variables (Section 6.1); alarm behavior is reviewable and versioned |
| Metric filter breaks on log format change | Derived metrics (Section 5.2) flatline | Restore field contract or update filters in the same PR | Section 4.2's contract-change review rule exists precisely for this |
| CloudTrail delivery failure | Audit gap risk | CloudTrail's own status is a Security Hub check; log file validation reveals gaps retroactively | SEC-019; multi-region trail; independent audit storage |

The unifying property: every observability failure degrades visibility only. No scenario in this table affects request serving, and every scenario is itself detectable — the stack monitors itself through the same alarm and notification paths it provides.

---

## 14. Design Tradeoffs

| Decision | Alternative Considered | Choice | Rationale |
|---|---|---|---|
| CloudWatch as sole backend | OpenSearch / Prometheus + Grafana stack | CloudWatch | Zero additional infrastructure to operate; native integration with every AWS source in the architecture. Query limitations vs purpose-built systems are accepted at v1 volumes (docs/03-system-architecture.md Section 16, Known Limitations). OpenTelemetry path documented for v2 (Section 16). |
| Metric filters over SDK metric emission | `PutMetricData` from application code | Metric filters primary | No application code path, no API call volume, no failure mode in the app; the log line already exists. SDK emission remains available for metrics with no log representation. |
| Sampled tracing | 100% trace capture | Reservoir + 5% sampling | Full capture multiplies X-Ray cost with negligible diagnostic gain at steady state; sampling rules are runtime-adjustable for investigations. |
| Two severity tiers | Three+ tiers (critical/warning/info) | Two (OPS-010 minimum) | An "info" notification tier trains humans to ignore notifications. Informational telemetry belongs on dashboards. |
| Non-blocking log driver | Blocking mode (guaranteed delivery) | Non-blocking | A logging outage must never become a serving outage. Bounded log loss under CloudWatch failure is the accepted cost; the alternative violates the off-serving-path principle. |
| Alarm-based availability measurement | External synthetic monitoring service | Composite alarm state history | Uses existing instrumentation with no third-party dependency; measures the same path users take (via alarm inputs from ALB metrics). External synthetics are a v2 addition if measurement independence is required. |
| Athena over log export to analytics DB | OpenSearch/Redshift ingestion | Athena in place | Query-in-place with zero standing infrastructure; forensic query volume is sporadic and does not justify an always-on analytics tier (docs/03-system-architecture.md Section 13, Centralized Logging deferral). |

---

## 15. Constraints

- **CloudWatch query and cardinality limits.** Logs Insights query windows and metric filter expressiveness bound what can be asked of the 30-day operational window; deeper analysis belongs to Athena over S3 stores. Accepted at v1 volumes (docs/01-vision.md Section 6).
- **X-Ray retention is 30 days, non-configurable.** Traces older than 30 days are gone; long-horizon latency analysis uses the derived latency metrics (15-month CloudWatch retention) instead.
- **No cross-environment aggregation.** Each environment's observability stack is independent (per-environment provisioning, docs/06-infrastructure-design.md Section 7). A unified cross-environment pane is a v2 concern alongside multi-account.
- **Small-team escalation model.** The two-tier severity design assumes a single on-call rotation without a NOC (docs/03-system-architecture.md Section 14, Operational Constraints). Larger adopting teams layer their own escalation policies onto the two SNS topics.
- **Retention floors are compliance-bound.** Audit retention (≥365 days, COMP-005) may be extended per adopter policy but never reduced; the Terraform variable carries a validation floor (docs/06-infrastructure-design.md Section 8).

---

## 16. Future Enhancements

Sequencing governed by docs/10-roadmap.md:

- **OpenTelemetry, Prometheus, Grafana** — OTLP emission to a collector sidecar, metrics to Amazon Managed Service for Prometheus, dashboards in Amazon Managed Grafana, traces continuing to X-Ray or Jaeger (docs/03-system-architecture.md Section 15). Adopted when query requirements exceed CloudWatch's expressiveness.
- **Centralized logging with OpenSearch** — deferred until log volume justifies the cost and operational overhead (docs/01-vision.md Section 6).
- **Synthetic monitoring** — CloudWatch Synthetics canaries exercising the public path continuously, adding measurement independence to the availability accounting of Section 12.
- **Anomaly detection alarms** — CloudWatch anomaly detection on request rate and latency, supplementing static thresholds where baselines shift with traffic patterns.
- **SLO burn-rate alerting** — replacing simple threshold alarms on availability with multi-window burn-rate alerts once NFR-001 measurement history establishes reliable baselines.
- **Cross-environment/account observability aggregation** — unified posture and metric views when the v2 multi-account structure lands.

---

## 17. Observability Summary

The observability stack answers the two questions docs/01-vision.md posed: dashboards, metrics, and alarms answer "what is the system doing right now"; retained structured logs, traces, access-log analytics, and audit trails answer "what happened at a specific time in the past." Coverage is complete by rule — no diagram component is unmetered, no failure mode in the architecture's failure tables lacks a detection path, and no log group lacks an explicit retention policy.

The stack's two structural commitments: it is never on the serving path (telemetry failure degrades visibility, never availability), and its audit half is tamper-resistant against every platform role (visibility of the past survives compromise of the present). Alarms are few, severity-routed, and actionable by design; everything that doesn't require action lives on a dashboard instead of in a pager.

The next document, docs/09-cost-analysis.md, quantifies what this platform — including this observability stack — costs to run, and where the design's cost-optimization decisions pay off.

---

| Version | Date | Author | Summary |
|---|---|---|---|
| 1.0.0 | 2026-07-21 | CloudWalker Core Team | Initial observability design specification |

---

*This document is authoritative for the CloudWalker observability implementation. Changes to log retention, alarm definitions, or notification routing require an update to this document; discrepancies between this document and `modules/observability` are treated as implementation defects.*
