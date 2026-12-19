# CloudWalker CI/CD Design

**Project:** CloudWalker
**Document:** docs/07-ci-cd-design.md
**Version:** 1.0.0
**Status:** Active
**Owner:** CloudWalker Core Team
**Last Updated:** 2026-07-21

---

## Table of Contents

1. [Purpose](#1-purpose)
2. [Pipeline Design Goals](#2-pipeline-design-goals)
3. [Pipeline Architecture](#3-pipeline-architecture)
4. [Trigger Model and Branching Strategy](#4-trigger-model-and-branching-strategy)
5. [Authentication Model](#5-authentication-model)
6. [Stage Specifications](#6-stage-specifications)
7. [Post-Apply Validation Design](#7-post-apply-validation-design)
8. [Deployment Strategy](#8-deployment-strategy)
9. [Rollback Design](#9-rollback-design)
10. [Database Migration Integration](#10-database-migration-integration)
11. [Environment Promotion](#11-environment-promotion)
12. [Pipeline Failure Scenarios](#12-pipeline-failure-scenarios)
13. [Design Tradeoffs](#13-design-tradeoffs)
14. [Constraints](#14-constraints)
15. [Future Enhancements](#15-future-enhancements)
16. [CI/CD Summary](#16-cicd-summary)

---

## 1. Purpose

This document specifies the CloudWalker CI/CD pipeline: the twelve-stage GitHub Actions workflow that carries every change from commit to validated deployment, the authentication and gating model that secures it, and the rollback design that bounds the cost of failure.

### Relationship with Prior Documents

- **docs/01-vision.md** — establishes G2 (automate the full delivery lifecycle with a single manual gate), P3 (Fail Explicitly), and P4 (No Manual Infrastructure Changes) as governing principles, and defines the pipeline stage list in Section 8.
- **docs/02-requirements.md** — defines the binding pipeline requirements FR-024 through FR-034, the quality gates NFR-012/NFR-013 and OPS-006 through OPS-008, the timing targets NFR-014/NFR-018, and the security requirements SEC-001/SEC-002/SEC-016/SEC-017/SEC-020 the pipeline enforces.
- **docs/03-system-architecture.md** — Section 6 defines the deployment flow narrative and the rollback strategy this document specifies in implementable detail; Section 4.25 defines GitHub Actions' architectural role.
- **docs/05-security-model.md** — Section 5.2 defines the OIDC trust model; Section 10 defines the supply chain enforcement points the pipeline implements; TB-5 defines the pipeline as a control-plane trust boundary.
- **docs/06-infrastructure-design.md** — defines the Terraform structure (environment roots, state keys, module graph) the pipeline plans and applies, and the drift detection workflow the pipeline hosts.

This document is the specification for `.github/workflows/`. The workflow YAML implements this document; discrepancies are implementation defects.

---

## 2. Pipeline Design Goals

**One path to production.** Every change — application code, Terraform, pipeline definition itself — reaches production through this pipeline. There is no secondary deployment mechanism. The break-glass procedure (NFR-021) is an audited exception, not a path.

**Fail early, fail loudly.** Stages are ordered by cost: static checks before builds, builds before scans, scans before pushes, plans before applies (P3). A failure at any stage halts the pipeline and notifies via SNS (FR-030, FR-037). Silent failure is a design defect.

**Exactly one human gate.** Production Terraform apply requires manual approval of the reviewed plan (G2, FR-029). Every other stage is fully automatic. Adding further manual gates would erode deployment cadence without adding control; removing this one would let unreviewed infrastructure mutations reach production.

**Credential-free.** The pipeline holds no long-lived AWS credentials (SEC-001). Each run assumes a scoped IAM role via OIDC for its duration (SEC-002, docs/05-security-model.md Section 5.2).

**Reproducible runs.** Every run is pinned to a commit SHA: the checkout, the image tag, the Terraform source, and the plan artifact all reference the same SHA (Stage 2). Re-running a pipeline against the same commit is idempotent (NFR-010) — the immutable ECR tag rejects a duplicate push of a different image, and Terraform re-plans to zero changes.

**Bounded duration.** Standard deployment completes within 15 minutes p90 (NFR-014); any single run within 30 minutes p99 (NFR-018). Stage timeouts enforce the ceiling rather than trusting it.

---

## 3. Pipeline Architecture

The pipeline implements the twelve stages defined in the Architecture Diagram and docs/01-vision.md Section 8:

```
 1. Code Commit ─► 2. Checkout ─► 3. Lint & Test ─► 4. Build Image
                                                          │
 8. Terraform Apply ◄─ 7. Terraform Plan ◄─ 6. Push to ECR ◄─ 5. Scan Image (Trivy)
        │
        ▼
 9. Validate Infra State ─► 10. Deploy (ECS) ─► 11. Health Check ─► 12. Notify (SNS)
        │                         │                    │
        └── halt + SNS on any failure; ECS circuit breaker rollback on 10/11 failure
```

Structural properties:

- **Strict ordering, conditional gates only where defined.** No stage may be skipped (docs/03-system-architecture.md Section 6). The only conditionality: the production approval gate before Stage 8, and Stage 12 runs on both success and failure paths (it is the notification stage, not a success stage).
- **Two artifact handoffs.** The image (built in Stage 4, scanned in Stage 5, pushed in Stage 6, referenced by digest-stable SHA tag thereafter) and the Terraform plan file (produced in Stage 7, consumed byte-identical in Stage 8). Both handoffs are integrity-preserving: the immutable tag guarantees the image; `terraform apply <planfile>` guarantees the plan (FR-029).
- **Proceed-on-success edges only.** Matching the Architecture Diagram: green edges (1→9) proceed on success; the red edges from Stages 10–11 denote the rollback paths specified in Section 9.

---

## 4. Trigger Model and Branching Strategy

Per NFR-022, all code lives in version control with a documented branching strategy:

| Event | Pipeline Behavior |
|---|---|
| Push to feature branch | Stages 1–5 only (lint, test, build, scan). No AWS credentials are issued: OIDC `sub` scoping (docs/05-security-model.md Section 5.2) means feature branches cannot assume any deployment role. |
| Pull request to `main` | Stages 1–5 plus a read-only `terraform plan` against dev posted as a PR comment for review context. The PR plan uses a plan-only role variant (no write permissions). |
| Merge to `main` | Full pipeline against dev, then staging (Section 11). |
| Release tag / production dispatch | Full pipeline against production, with the manual approval gate at Stage 8. |

Branch protection on `main`: at minimum one review approval and all CI checks passing before merge (NFR-022 acceptance criteria). Workflow files are code-owned by the core team — a change to `.github/workflows/` requires core-team review, because the pipeline is a security boundary (TB-5) and its definition is part of the supply chain (docs/05-security-model.md Section 10).

**Why credentials never reach PR-triggered runs:** a malicious pull request that modifies the workflow could exfiltrate any credential available to its run context. Since PR runs match no deployment `sub` claim, the role assumption fails structurally. This is the OIDC scoping decision of docs/05-security-model.md Section 5.2 doing its work at the trigger layer.

---

## 5. Authentication Model

Each deploying run performs one `sts:AssumeRoleWithWebIdentity` call via `aws-actions/configure-aws-credentials`, presenting the GitHub-issued OIDC token (FR-020). Properties:

- **Trust policy conditions:** `aud = sts.amazonaws.com`; `sub` matched to the CloudWalker repository and the target GitHub environment (dev, staging, production). Production's GitHub environment carries the required-reviewers protection that implements the FR-029 approval gate — approval and credential issuance are the same mechanism, not two separate checks.
- **Session duration:** bounded to the pipeline run's needs (1 hour default, below the 30-minute p99 run ceiling of NFR-018 with margin for queue time).
- **Permissions:** the pipeline role carries the permissions boundary defined in docs/05-security-model.md Section 5.4 — resource mutation scoped to us-east-1 and the `cloudwalker-*` namespace; no IAM principal creation outside the namespace; no audit control tampering.
- **Zero stored keys:** repository and environment secrets contain no `AWS_ACCESS_KEY_ID`/`AWS_SECRET_ACCESS_KEY` (FR-020 acceptance criteria, SEC-001). GitHub environment secrets hold only non-AWS values (e.g., notification webhook URLs).

Third-party actions used by the workflow are pinned to full commit SHAs (docs/05-security-model.md Section 10) — the pipeline's own dependencies follow the same immutability rule as ECR tags.

---

## 6. Stage Specifications

Each stage below defines: what runs, pass/fail criteria, artifacts, and timeout. Stage numbering matches the Architecture Diagram, docs/01-vision.md Section 8, and docs/03-system-architecture.md Section 6.

### Stage 1 — Code Commit

Developer pushes; branch protection governs merges (Section 4). This stage is the trigger, not a job. Requirement anchor: FR-024, NFR-022.

### Stage 2 — Checkout

Checkout at the trigger commit SHA with `fetch-depth` sufficient for version metadata. Every subsequent stage operates on this SHA; the SHA becomes the image tag (Stage 4) and the traceability key linking CloudTrail events to this run (COMP-006). Timeout: 2 minutes.

### Stage 3 — Lint and Test

Runs, in order, all static gates (OPS-006):

1. `terraform fmt -check` (NFR-013)
2. `terraform validate` per environment root (NFR-012)
3. `tflint` with the committed rule configuration (NFR-012)
4. Hardcoded-value grep audit over module source (NFR-004, docs/06-infrastructure-design.md Section 8)
5. Application linters and unit tests
6. Dependency vulnerability scan; Critical-severity known vulnerability fails the run (SEC-017)

**Fail criteria:** any non-zero exit. No AWS interaction occurs in this stage; failures are free of infrastructure side effects. Artifacts: test and dependency-scan reports. Timeout: 10 minutes.

### Stage 4 — Build Image

`docker build` from `app/` Dockerfile, tagged `<ecr_repo>:<commit_sha>`. Build failure fails the pipeline; nothing is pushed (FR-025). The base image policy of docs/05-security-model.md Section 10 applies. Artifacts: image in the runner's local daemon (handed to Stage 5). Timeout: 10 minutes.

### Stage 5 — Scan Image (Trivy)

Trivy scans the built image for OS and language-runtime CVEs. **Fail criteria:** any Critical or High severity finding (FR-026, SEC-016). The scan report is archived as a run artifact regardless of outcome (FR-026 acceptance criteria) — failed-scan evidence is as important as passed-scan evidence. Position before ECR push is a supply chain control: no vulnerable image ever enters the registry (docs/05-security-model.md Section 10, enforcement point 2). Timeout: 5 minutes.

**Severity threshold governance:** the Critical/High threshold is fixed by FR-026. Suppressing a specific finding (e.g., a CVE with no fix available and no exposure in this workload) requires a committed, expiring ignore entry with a justification comment — reviewed like any code change, consistent with the wildcard-exception governance pattern (docs/05-security-model.md Section 5.5).

### Stage 6 — Push to ECR

OIDC-authenticated push of the scanned image with the commit SHA tag. ECR tag immutability rejects any attempt to overwrite an existing tag (FR-027) — a re-run of the same commit is a no-op push, which is the idempotent outcome NFR-010 requires. Pull-path and registry properties per docs/05-security-model.md Section 10. Timeout: 5 minutes.

### Stage 7 — Terraform Plan

`terraform plan -out=<planfile>` against the target environment root (docs/06-infrastructure-design.md Section 6.1), with the new image SHA supplied as the task definition image variable. Outputs:

- Plan artifact (the binary plan file) retained for Stage 8
- Human-readable plan posted to the run summary and, for PRs, as a comment (FR-028)

**Fail criteria:** plan errors (invalid config, provider failure, state lock unavailable). A failed plan blocks apply (FR-028 acceptance criteria). The plan stage also surfaces drift: unexpected diffs unrelated to the change under review are a stop-and-investigate signal per docs/06-infrastructure-design.md Section 11. Timeout: 10 minutes.

### Stage 8 — Terraform Apply

For production: the GitHub environment approval gate holds the run until a reviewer approves the posted plan (FR-029, G2). On approval — or immediately, for dev/staging — the stage runs `terraform apply <planfile>`: the exact reviewed artifact, no re-plan (FR-029 acceptance criteria). State locking via DynamoDB serializes concurrent runs (FR-023).

**Fail criteria:** any apply error. A failed apply leaves partial state (docs/03-system-architecture.md Section 4.26); the pipeline halts, Stage 12 notifies with failure context, and the infrastructure rollback runbook governs recovery (Section 9.2). The deploy stage is unreachable after apply failure. Timeout: 30 minutes (RDS-touching applies dominate this budget; see docs/06-infrastructure-design.md Section 10).

**Plan staleness guard:** if the time between plan and approval exceeds the plan-file validity horizon (state changed underneath by another run), apply fails on the state serial mismatch — the designed outcome. The remedy is a re-run producing a fresh plan; approving stale plans is structurally impossible.

### Stage 9 — Validate Infra State

The six post-apply checks (FR-030), specified in Section 7. Any single failure halts the pipeline before deploy and publishes to SNS. Runs on 100% of applies with no manual trigger (OPS-007). Timeout: 10 minutes.

### Stage 10 — Deploy (ECS)

Updates the ECS service to the task definition revision referencing the new image (FR-031). The rolling update mechanics, circuit breaker, and health integration are specified in Section 8. The stage polls `services-stable` and fails if the service does not stabilize — including when the circuit breaker has rolled back, in which case the stage reports the rollback (Section 9.1). Timeout: 15 minutes (covers rollout plus potential rollback).

### Stage 11 — Health Check

Post-deployment smoke test against the application health endpoint via the public URL — exercising the full serving path: Route 53 → CloudFront → WAF → ALB (header rule) → ECS (OPS-008, docs/03-system-architecture.md Section 6 Stage 11). **Pass criteria:** successful HTTP response within the configured timeout and retry budget. A synthetic request that bypassed CloudFront would validate less than the production path; testing through the front door is the point. Timeout: 5 minutes.

### Stage 12 — Notify (SNS)

Publishes the run outcome to the SNS topic: run ID, outcome, failed stage if any, commit SHA, log link (FR-037). Runs on success and on every failure path. Delivery to subscribed endpoints within 60 seconds (OPS-004). Severity routing: failures to the critical topic for production, warning topic otherwise (OPS-010).

---

## 7. Post-Apply Validation Design

Stage 9 exists because `terraform apply` succeeding proves only that AWS accepted the API calls — not that the resulting infrastructure functions. The six checks (FR-030) assert function, each implemented as a script in `scripts/` (docs/06-infrastructure-design.md Section 12: imperative logic belongs to the pipeline, not Terraform):

| # | Check | Method | Failure Meaning |
|---|---|---|---|
| 1 | ALB target group health | `elbv2 describe-target-health`; healthy count ≥ environment minimum | Serving capacity below floor; deploy would route traffic to a degraded service |
| 2 | ECS service stable | `ecs wait services-stable` with timeout | Prior deployment or apply left the service churning |
| 3 | Security group rule assertions | Describe SGs; assert the exact ingress shape of docs/04-network-design.md Section 11 (ALB: prefix-list-only; RDS: 5432 from ECS SG only; Redis: 6379 from ECS SG only) | A security-critical rule was widened or dropped by the apply |
| 4 | VPC endpoint reachability | Resolve endpoint DNS and TCP-connect to Secrets Manager and ECR endpoints from within the VPC (via a validation task) | Endpoint or private DNS regression; tasks would fall back to NAT or fail |
| 5 | Secrets Manager access | Assume-role check that the execution role can `GetSecretValue` on the task's secret ARNs | New tasks would fail at startup secret injection |
| 6 | RDS connectivity | TCP connect to the RDS endpoint on 5432 from within the VPC | Database unreachable; deploy would produce a failing service |

Design decisions:

- **Checks run from inside the VPC where the assertion requires it** (checks 4 and 6): a short-lived validation task launched in the private app subnets, using the same network path as production tasks. Validating from the runner would test the wrong network position.
- **Checks are read-only.** Validation must never mutate the environment it validates. The validation task's role is read/connect-only.
- **All-or-nothing gate.** One failed check halts the pipeline (FR-030 acceptance criteria). Partial validation passes are not reported as qualified successes — that would be a silent failure mode (P3).

The check set is extensible: a new module that adds a critical runtime dependency must add a corresponding validation check in the same PR, reviewed together.

---

## 8. Deployment Strategy

ECS rolling update with circuit breaker — the v1 decision of record (docs/03-system-architecture.md Section 13; blue/green deferred to v2 per docs/01-vision.md Section 6).

**Configuration (FR-031, FR-033):**

- `minimumHealthyPercent = 100` — the current healthy task count is always maintained; capacity never dips during deployment.
- `maximumPercent = 200` — new tasks launch alongside old, up to double capacity transiently.
- `deploymentCircuitBreaker { enable = true, rollback = true }` — automatic reversion on failure.
- Placement: SPREAD across A2/B2 (docs/03-system-architecture.md Section 9).

**Health integration (FR-032):** a new task must pass both the ALB target group health check and the ECS container health check before it receives traffic and before any old task is deregistered (docs/03-system-architecture.md Section 9, Health Checks). Deregistration honors the connection-draining delay so in-flight requests complete (NFR-017's zero-downtime measurement depends on this).

**Zero-downtime property:** with `minimumHealthyPercent = 100`, ALB routing to healthy-only targets, and draining on deregistration, a deployment introduces no capacity gap and no connection drops. NFR-017's acceptance criterion (no deployment-attributable 5xx above 0.1% of baseline) is the measured verification.

**Task definition as the versioned unit:** each deploy registers a new task definition revision referencing the new image SHA (docs/03-system-architecture.md Section 4.20). The previous revision remains registered — it is the rollback target.

---

## 9. Rollback Design

Two rollback domains with fundamentally different mechanics, per the Architecture Diagram's Rollback Strategy panel and docs/03-system-architecture.md Section 6.

### 9.1 ECS Rollback (Automatic)

**Trigger:** the deployment circuit breaker detects sustained health check failures among new tasks during a rolling update.

**Mechanism:** ECS halts the rollout and redeploys the previous stable task definition revision — a CodeDeploy-style traffic shift back to the known-good version, with no operator action (FR-033, OPS-005). Because the previous image is referenced by immutable SHA tag, the rollback target is byte-identical to what was running before (FR-027 is what makes automatic rollback trustworthy).

**Pipeline behavior:** Stage 10 detects the rollback via deployment state, marks the run failed with rollback context, and Stage 12 notifies. The run outcome is unambiguous: "deployment failed and was rolled back automatically" — never a silent revert.

**Bound:** service returns to the previous stable revision within 10 minutes with zero manual steps (OPS-005 acceptance criteria).

### 9.2 Infrastructure Rollback (Manual)

**Trigger:** Terraform apply failure (Stage 8) or post-apply validation failure (Stage 9) indicating the applied infrastructure is wrong.

**Why manual:** Terraform cannot automatically revert a partial apply — the apply is not transactional, and blind re-application of the prior source can compound a partial state (docs/03-system-architecture.md Sections 4.26 and 6). Human judgment is required at the assessment step; automating it would convert a bounded incident into an unbounded one.

**Runbook** (`docs/runbooks/infra-rollback.md`, FR-034, DR-006), matching the diagram's manual rollback panel:

1. **Stop the pipeline** — cancel queued runs for the environment; the DynamoDB lock prevents concurrent mutation meanwhile.
2. **Assess the partial state** — `terraform plan` output plus the provisioning-order map (docs/06-infrastructure-design.md Section 10) bound which resources are in the new vs prior state.
3. **Revert via Git** — `git revert` the offending commit(s) on `main`; review per NFR-022 (expedited, not skipped).
4. **Re-apply through the pipeline** — the revert commit travels Stages 1–9 like any change, reconciling actual state to the last known-good declaration.
5. **Validate infra state** — Stage 9's checks confirm reconciliation; a manual drill of this runbook is a release condition (FR-034 verification, Definition of Done item 4).

**Recovery bound:** restoration to last known-good state within the DR-006 RTO. State file recovery, if state itself was corrupted, uses S3 object versioning per docs/06-infrastructure-design.md Section 13.

---

## 10. Database Migration Integration

Schema changes follow the five-step Expand and Contract pattern (FR-041, FR-042; docs/01-vision.md Section 8; Architecture Diagram Database Migrations panel):

1. **Expand** — additive migration (new nullable columns, new tables) applied before the new application version deploys. Additive changes are compatible with the currently running version, so this step is safe under live traffic.
2. **Deploy new application version** — the standard pipeline run (Stages 1–12). During the rolling window, old and new versions run concurrently against the expanded schema; both are compatible with it by construction.
3. **Migrate/backfill** — data backfill runs as a background step after the deploy stabilizes, not inside the deployment window.
4. **Contract** — removal of old columns/tables, gated on the new version being confirmed stable. The contract migration cannot execute unless the "new version stable" flag set by a prior stage is present (FR-042 acceptance criteria) — the flag is the mechanical interlock preventing a contract against a version that might still be rolled back.
5. **Verify and clean up.**

**Interaction with rollback:** the ordering exists precisely so that ECS circuit breaker rollback (Section 9.1) is always safe. Between expand and contract, the schema is compatible with both application versions; a rollback during that window requires no schema action. A contract executed prematurely would break rollback — which is why step 4 is flag-gated rather than time-gated.

**Pipeline placement:** expand migrations run as a step between Stage 9 (validated infrastructure) and Stage 10 (deploy), executed by a one-shot ECS task using the task role's database access — the same credentials path as the application, no additional principal (docs/05-security-model.md Section 5.1 inventory unchanged). Contract migrations run only via an explicitly dispatched workflow after stability confirmation, never automatically in the same run that deployed.

---

## 11. Environment Promotion

Changes promote dev → staging → production with the same artifact:

- **One image, three environments.** The SHA-tagged image built once in Stages 4–6 deploys to all environments. Rebuilding per environment would break the "what was tested is what ships" property; the immutable tag makes single-build promotion verifiable.
- **Per-environment plan and apply.** Terraform plans are environment-specific (different state, different `.tfvars` per docs/06-infrastructure-design.md Section 7); each environment gets its own Stage 7–9 sequence against its own root.
- **Promotion gates:** dev applies automatically on merge to `main`. Staging follows automatically after dev's full pipeline (through Stage 11) succeeds. Production runs on release tag or manual dispatch, with the Stage 8 approval gate (FR-029). Staging's production-parity configuration (docs/06-infrastructure-design.md Section 7) makes its Stage 11 pass the meaningful pre-production signal.
- **Traceability:** a production deployment traces back through the staging and dev runs to one commit SHA and one image digest (COMP-006) — the requirement that every change be traceable to commit, PR, and pipeline run is satisfied by construction, not reconstruction.

Scheduled workflows hosted alongside the pipeline: the daily drift detection runs (NFR-019, docs/06-infrastructure-design.md Section 11), which reuse the plan-only role variant from Section 4.

---

## 12. Pipeline Failure Scenarios

| Failure | Stage | Impact | Recovery | Mitigation |
|---|---|---|---|---|
| Lint/test/dependency-scan failure | 3 | Run halts before any AWS interaction | Fix and push; no cleanup needed | Cheapest-first ordering (P3) |
| Image build failure | 4 | No image produced | Fix Dockerfile/source | FR-025; no partial artifacts |
| Trivy Critical/High finding | 5 | Vulnerable image blocked from ECR | Patch dependency/base image; or reviewed, expiring suppression | FR-026; report artifact preserved either way |
| ECR push failure (tag exists with different digest) | 6 | Push rejected | Indicates a non-reproducible build for the same SHA — investigate before overriding anything; never delete the existing tag | Tag immutability (FR-027) is functioning as designed |
| Plan failure / state lock held | 7 | No infrastructure touched | Retry after lock release; fix config errors | FR-028 gate; DynamoDB locking (FR-023) |
| Stale plan at approval | 8 | Apply rejected on state serial mismatch | Re-run for a fresh plan | Plan-file apply (FR-029) makes stale approval impossible |
| Apply failure (partial state) | 8 | Mixed infrastructure state | Infrastructure rollback runbook (Section 9.2) | Module blast-radius bounds; state versioning; DR-006 |
| Validation check failure | 9 | Deploy blocked; infra applied but not trusted | Diagnose per failing check (Section 7 table); revert or fix-forward through pipeline | FR-030 all-or-nothing gate |
| New tasks fail health checks | 10 | Circuit breaker rolls back automatically | Investigate via CloudWatch Logs/X-Ray; fix and redeploy | FR-033, OPS-005; immutable rollback target |
| Smoke test failure with stable service | 11 | Full-path serving defect (CDN/WAF/DNS layer) despite healthy targets | Investigate edge configuration; manual ECS rollback to previous revision available if needed | OPS-008 tests the real path, catching what target health cannot |
| GitHub Actions outage | any | No deployments possible; running platform unaffected | Wait, or break-glass per NFR-021 with mandatory reconciliation | docs/03-system-architecture.md Section 12: serving is independent of the pipeline |
| SNS notification failure | 12 | Outcome not delivered | Run status remains authoritative in GitHub UI | Notification is redundant to, not a substitute for, run state |

---

## 13. Design Tradeoffs

| Decision | Alternative Considered | Choice | Rationale |
|---|---|---|---|
| Plan-file apply | Re-plan at apply time | `terraform apply <planfile>` | The reviewed artifact is the applied artifact (FR-029). Re-planning after approval would make the approval meaningless — the reviewer approved a diff that may no longer be the diff. |
| Approval gate at apply only | Approval before every production stage | Single gate at Stage 8 | Infrastructure mutation is the irreversible step; image build/scan/push are side-effect-bounded and gated mechanically. More gates add latency, not control (G2). |
| Trivy in-pipeline + ECR scan-on-push | Either alone | Both | Trivy gates promotion (point-in-time); ECR native scanning covers CVEs published post-push (continuous). Each covers the other's blind window (docs/05-security-model.md Section 10). |
| Smoke test via public URL | Direct ALB/target check only | Full-path test | Stage 9 already asserts target health; Stage 11 exists to validate the layers above the ALB (DNS, CloudFront, WAF, header rule). Testing the ALB again would duplicate, not extend, coverage (OPS-008). |
| Circuit breaker rollback | CodeDeploy blue/green | ECS rolling + circuit breaker | Satisfies zero-downtime (NFR-017) and automatic rollback (FR-033) with no second target group or CodeDeploy configuration. Blue/green's faster traffic switch is a v2 improvement, not a v1 requirement (docs/03-system-architecture.md Section 13). |
| One-shot ECS task for migrations | Runner-executed migrations over the internet | In-VPC migration task | The runner has no network path to RDS (private DB subnets, SG restrictions — docs/04-network-design.md Section 11.3) and must not be given one. The migration task uses the existing task-role path; the security model's principal inventory is unchanged. |
| Staging auto-promotion | Manual gate before staging | Automatic after dev success | Staging exists to catch what dev cannot (production-parity config); a human gate there duplicates the production gate while slowing every change. The single-human-gate principle (G2) allocates the one gate where irreversibility lives. |

---

## 14. Constraints

- **GitHub Actions exclusively** (docs/03-system-architecture.md Section 14). Other CI systems must re-implement this specification; the workflow YAML serves as reference.
- **Public repository.** Workflow definitions are public; the pipeline's security cannot depend on their secrecy (docs/05-security-model.md Section 14). It does not: OIDC scoping, branch protection, and the approval gate remain effective under full disclosure.
- **Terraform's non-transactional apply** is a permanent pipeline characteristic; Stage 8's failure mode and Section 9.2 exist because of it.
- **Single deployment region** (us-east-1). The pipeline targets one region; multi-region promotion is a v2 pipeline change tracked in docs/10-roadmap.md.
- **Runner network position:** GitHub-hosted runners are outside the VPC. Anything requiring VPC-internal network position (validation checks 4/6, migrations) runs as an in-VPC task, never by opening the VPC to the runner.

---

## 15. Future Enhancements

Sequencing governed by docs/10-roadmap.md:

- **Blue/green deployments via CodeDeploy** — second target group, configurable traffic shifting, instant rollback; replaces Section 8's rolling strategy per the v2 roadmap (docs/01-vision.md Section 6).
- **GitOps reconciliation (ArgoCD)** — pull-based deployment replacing push-based Stage 10, with continuous application-level drift reconciliation (docs/03-system-architecture.md Section 15).
- **Progressive delivery** — canary traffic shifting with automated metric analysis gating full rollout; builds on blue/green.
- **Policy-as-code plan gate** — mechanical policy checks on the Stage 7 plan (docs/06-infrastructure-design.md Section 16) before human review, shrinking the reviewer's burden to judgment calls.
- **Cross-account promotion** — per-environment AWS accounts change the OIDC role topology (one role per account) without changing the stage sequence.
- **Image signing enforcement** — cosign/AWS Signer signature at Stage 6, verification at Stage 10 (docs/05-security-model.md Section 15).

---

## 16. CI/CD Summary

The pipeline is the single, credential-free, fully-audited path from commit to production. Its twelve stages are ordered by cost and gated by mechanism: static checks fail free, vulnerable images never reach the registry, unreviewed plans never reach apply, unvalidated infrastructure never receives a deploy, and unhealthy deployments revert without a human. Exactly one human decision exists in the path — production plan approval — placed at the single point of irreversibility.

The two-domain rollback design reflects the platform's honest accounting of what can and cannot be automated: ECS rollback is automatic because the rollback target is immutable and the mechanism is transactional; infrastructure rollback is manual because Terraform's apply is not, and pretending otherwise would trade a bounded incident for an unbounded one.

The next document, docs/08-observability.md, specifies the telemetry that watches everything this pipeline deploys — and the pipeline events themselves.

---

| Version | Date | Author | Summary |
|---|---|---|---|
| 1.0.0 | 2026-07-21 | CloudWalker Core Team | Initial CI/CD design specification |

---

*This document is authoritative for the CI/CD pipeline design. Changes to stage ordering, gating, or rollback behavior require an update to this document and a corresponding Architecture Decision Record before implementation begins. Any discrepancy between this document and `.github/workflows/` is treated as an implementation defect.*
