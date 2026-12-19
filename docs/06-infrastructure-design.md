# CloudWalker Infrastructure Design

**Project:** CloudWalker
**Document:** docs/06-infrastructure-design.md
**Version:** 1.0.0
**Status:** Active
**Owner:** CloudWalker Core Team
**Last Updated:** 2026-07-21

---

## Table of Contents

1. [Purpose](#1-purpose)
2. [Infrastructure Design Goals](#2-infrastructure-design-goals)
3. [Repository Layout](#3-repository-layout)
4. [Terraform Module Design](#4-terraform-module-design)
5. [Module Dependency Graph](#5-module-dependency-graph)
6. [State Management](#6-state-management)
7. [Environment Strategy](#7-environment-strategy)
8. [Variable and Configuration Model](#8-variable-and-configuration-model)
9. [Naming and Tagging Standards](#9-naming-and-tagging-standards)
10. [Provisioning Order](#10-provisioning-order)
11. [Drift Detection and Reconciliation](#11-drift-detection-and-reconciliation)
12. [Terraform Coding Standards](#12-terraform-coding-standards)
13. [Failure Scenarios](#13-failure-scenarios)
14. [Design Tradeoffs](#14-design-tradeoffs)
15. [Constraints](#15-constraints)
16. [Future Enhancements](#16-future-enhancements)
17. [Infrastructure Summary](#17-infrastructure-summary)

---

## 1. Purpose

This document specifies how the CloudWalker architecture is realized as Terraform code: the module decomposition, state management design, environment strategy, configuration model, and the coding standards that make the implementation maintainable by engineers who did not write it.

### Relationship with Prior Documents

- **docs/01-vision.md** — establishes Infrastructure as Code First (Section 4.1), Maintainability Over Abstraction (Section 4.5), and Modularity and Composability (Section 4.6) as governing philosophy.
- **docs/02-requirements.md** — defines the binding requirements this design implements: FR-001 (IaC-only provisioning), FR-021–FR-023 (remote state, S3 backend, DynamoDB locking), NFR-003/NFR-004 (module organization and reusability), NFR-007 (portability), NFR-009/NFR-010 (reproducibility and idempotency), NFR-023 (cost toggles), NFR-024/NFR-025 (naming and tagging), NFR-027 (cross-environment consistency).
- **docs/03-system-architecture.md** — defines what each module provisions (Section 4 assigns every component to a module) and Terraform's role and limitations (Sections 4.26–4.29).
- **docs/04-network-design.md** — the authoritative specification for everything `modules/network` provisions.
- **docs/05-security-model.md** — defines the IAM principal inventory, permissions boundaries, and KMS key model that `modules/iam` and `modules/security` implement.

This document does not redefine what the infrastructure is; it defines how the declared architecture becomes reproducible code.

---

## 2. Infrastructure Design Goals

**Zero manual steps.** After bootstrap (Section 6.3) and variable configuration, `terraform apply` produces the complete environment (G1 in docs/01-vision.md, FR-001). Any step that requires console interaction is a defect.

**Deterministic re-application.** A second `terraform plan` with unchanged inputs shows zero changes (NFR-009, NFR-010). Non-deterministic resources (timestamps, unpinned AMIs, computed names that shift) are excluded by design.

**Isolated blast radius per module.** A change to one module applies without touching unrelated modules (NFR-003). Module boundaries follow failure and review boundaries, not just conceptual grouping: a reviewer of a `modules/network` change should never need to reason about IAM policy content.

**Environment parity by construction.** All environments consume identical module source; only variable values differ (NFR-027). Staging-production divergence is impossible to introduce through module edits alone — it can only enter through `.tfvars`, where it is visible in one file diff.

**Portable.** Region, environment name, and account-specific values are variables (NFR-007). Deploying to a new account requires configuration changes only, no source changes.

**Readable over clever.** Explicit resources over dynamic meta-programming (docs/01-vision.md Section 4.5). `count`/`for_each` are used for genuinely repeated resources (per-AZ subnets, per-service endpoints), not to compress readable code into lookup tables.

---

## 3. Repository Layout

```
cloudwalker/
├── app/                          # Application source and Dockerfile
├── docs/                         # This documentation set (01–10), ADRs, diagrams
│   ├── adr/                      # Architecture Decision Records
│   └── runbooks/                 # Operational runbooks (OPS-011, FR-034)
├── terraform/
│   ├── backend/                  # Bootstrap: S3 state bucket, DynamoDB lock table, KMS state key
│   ├── environments/
│   │   ├── dev/                  # Root module for dev: backend config, module invocations, dev.tfvars
│   │   ├── staging/              # Root module for staging
│   │   └── production/           # Root module for production
│   └── modules/
│       ├── network/              # VPC, subnets, route tables, IGW, NAT, VPC endpoints, NACLs, Flow Logs
│       ├── security/             # Security groups, WAF, KMS keys, Secrets Manager, rotation Lambdas
│       ├── iam/                  # OIDC provider, pipeline role, task roles, permissions boundaries
│       ├── compute/              # ECS cluster/service/task definition, ALB, target groups, autoscaling, ECR
│       ├── database/             # RDS, ElastiCache, subnet groups, AWS Backup
│       ├── cdn/                  # CloudFront distribution, origin configuration, ACM (us-east-1)
│       ├── dns/                  # Route 53 hosted zone and records
│       ├── observability/        # Log groups, metric filters, alarms, dashboards, SNS, X-Ray, Athena
│       └── compliance/           # CloudTrail, Config, GuardDuty, Security Hub
├── monitoring/                   # Dashboard JSON definitions consumed by modules/observability
├── scripts/                      # Post-apply validation scripts invoked by the pipeline (FR-030)
├── .github/workflows/            # CI/CD pipeline definitions (docs/07-ci-cd-design.md)
└── Makefile                      # Developer entry points (fmt, validate, plan wrappers)
```

**Note on `terraform/backend/`:** docs/02-requirements.md and docs/03-system-architecture.md refer to the state bootstrap as `bootstrap/`. The repository path is `terraform/backend/`; the two names denote the same component. The traceability matrix rows referencing `bootstrap/` map to this directory.

The module inventory matches docs/03-system-architecture.md Section 2 (Modularity) exactly: network, compute, database, security, observability, dns, cdn, iam, compliance, plus the backend bootstrap.

---

## 4. Terraform Module Design

Each module is specified by its responsibility, its inputs of record, its outputs of record, and the requirements it implements. Inputs/outputs listed here are the contract surface; full listings live in each module's README (NFR-011).

### 4.1 `modules/network`

**Provisions:** VPC (10.0.0.0/16), eight /24 subnets, four route tables, Internet Gateway, two NAT Gateways with Elastic IPs, eight VPC endpoints (S3 Gateway; ECR API, ECR DKR, Secrets Manager, CloudWatch Logs, SSM, SSM Messages, KMS interface endpoints), private DB subnet NACLs, VPC Flow Logs. The complete specification is docs/04-network-design.md; this module implements it without deviation.

**Key inputs:** `environment`, `vpc_cidr` (default `10.0.0.0/16`), `az_count` (default 2), `nat_gateway_count` (default 2, reducible per NFR-023), subnet CIDR maps.

**Key outputs:** `vpc_id`, `public_subnet_ids`, `private_app_subnet_ids`, `private_db_subnet_ids`, `nat_gateway_ips`, `vpc_endpoint_sg_id`, per-endpoint IDs.

**Implements:** FR-002 through FR-008, FR-010, NET-001 through NET-006, SEC-013, SEC-015.

### 4.2 `modules/security`

**Provisions:** the five security groups (ALB, ECS Task, RDS, Redis, VPC Endpoint — rule tables in docs/04-network-design.md Section 11), WAF Web ACL with the four managed rule groups plus custom rules, KMS customer-managed keys (data, secrets, state, logs, audit — key model in docs/05-security-model.md Section 9.1), Secrets Manager secrets and rotation Lambda functions with the two-phase origin-header rotation (docs/05-security-model.md Sections 6 and 8).

**Why security groups live here and not in `modules/network`:** security group rules are the most frequently reviewed security surface (docs/01-vision.md Section 4.5). Placing them in `modules/security` means a security-rule PR touches only security-owned files, and the traceability matrix (docs/02-requirements.md Section 10) maps FR-009 to `modules/security` accordingly. The network module owns topology; the security module owns access policy.

**Key inputs:** `vpc_id`, `alb_ingress_prefix_list_id`, `app_port`, subnet IDs for Lambda VPC config, `secret_rotation_days` (default 30).

**Key outputs:** all security group IDs, WAF Web ACL ARN, KMS key ARNs, secret ARNs consumed by `modules/compute` and `modules/database`.

**Implements:** FR-009, FR-014, FR-019, SEC-004 through SEC-006, SEC-009 through SEC-012, SEC-014.

### 4.3 `modules/iam`

**Provisions:** GitHub OIDC identity provider, pipeline role with repo/branch-scoped trust policy, ECS task execution role, ECS task role, rotation Lambda execution roles, Flow Logs delivery role, and the permissions boundary policy attached to all of the above (docs/05-security-model.md Section 5).

**Key inputs:** `github_repository`, `github_environments` (branch/environment `sub` patterns), secret ARNs (for execution role scoping), application resource ARNs (for task role scoping).

**Key outputs:** role ARNs consumed by `modules/compute`, `.github/workflows/`, and `modules/security`.

**Implements:** FR-020, FR-046, SEC-001 through SEC-003, SEC-007, SEC-018, SEC-021, NFR-020.

### 4.4 `modules/compute`

**Provisions:** ECS cluster, ECS service (rolling deployment configuration, circuit breaker enabled, SPREAD placement across AZs), task definition (image by SHA tag, `secrets` block, `awslogs` driver, X-Ray sidecar), Application Auto Scaling target-tracking policies, ALB with listeners (80→443 redirect, header-validation listener rule), target group with health checks and deregistration delay, ECR repository (tag immutability, scan-on-push, lifecycle policy).

**Key inputs:** subnet IDs, security group IDs, task/execution role ARNs, secret ARNs, `app_port`, `task_cpu`, `task_memory`, `min_task_count`/`max_task_count`/`desired_task_count`, `health_check_path`, ACM certificate ARN, origin-verify secret ARN.

**Key outputs:** ALB DNS name and zone ID (consumed by `modules/cdn`), target group ARN, ECR repository URL, ECS cluster/service names (consumed by pipeline validation scripts).

**Implements:** FR-011, FR-015, FR-016, FR-025 (image reference), FR-027, FR-031 through FR-033, FR-039 (log configuration), FR-043, NFR-002, NFR-006.

### 4.5 `modules/database`

**Provisions:** RDS PostgreSQL (Multi-AZ, KMS-encrypted, automated backups ≥7 days, PITR), DB subnet group (A3, B3), ElastiCache Redis replication group (primary/replica, in-transit and at-rest encryption, snapshot retention), ElastiCache subnet group (A4, B4), AWS Backup plan and vault with optional cross-region copy.

**Key inputs:** DB subnet IDs, security group IDs, KMS data key ARN, RDS credential secret ARN, `enable_multi_az` (default true, toggleable per NFR-023), `backup_retention_days` (default 7), `enable_cross_region_backup` (default false, DR-004), instance/node classes.

**Key outputs:** RDS endpoint, Redis primary/reader endpoints, backup vault ARN.

**Implements:** FR-017, FR-018, FR-044, DR-001, DR-002, DR-004, DR-007, SEC-012 (subnet placement).

### 4.6 `modules/cdn`

**Provisions:** CloudFront distribution (ALB origin over HTTPS, origin custom header `X-Origin-Verify`, WAF Web ACL association, `redirect-to-https` viewer policy, TLS 1.2 minimum security policy), ACM certificate in us-east-1 with Route 53 DNS validation.

**Key inputs:** ALB DNS name, WAF Web ACL ARN, origin-verify secret value reference, `domain_name`, hosted zone ID (for validation records), cache behavior configuration.

**Key outputs:** distribution domain name and hosted zone ID (consumed by `modules/dns`).

**Implements:** FR-012, NET-009, SEC-005, SEC-008.

### 4.7 `modules/dns`

**Provisions:** Route 53 public hosted zone, alias A record to the CloudFront distribution, ACM validation records.

**Implements:** FR-013, NET-008.

### 4.8 `modules/observability`

**Provisions:** CloudWatch log groups with explicit per-class retention (application 30d, access 90d, audit 365d per OPS-003; NFR-026), metric filters on structured logs, the alarm set defined in docs/03-system-architecture.md Section 4.36, two SNS topics (critical, warning per OPS-010) with subscriptions, CloudWatch dashboard (OPS-001), X-Ray sampling configuration, ALB access log S3 bucket (versioned, SSE-KMS, lifecycle policy), Athena database/table over ALB logs.

**Implements:** FR-035 through FR-040, FR-045 (log bucket), OPS-001 through OPS-004, OPS-009, OPS-010, NFR-026. Full observability specification: docs/08-observability.md.

### 4.9 `modules/compliance`

**Provisions:** CloudTrail (multi-region, log file validation, dedicated SSE-KMS bucket with ≥365-day lifecycle), AWS Config recorder and rule set (encryption, tagging, public access, SG and route table posture), GuardDuty detector, Security Hub with the AWS Foundational Security Best Practices standard.

**Implements:** COMP-001 through COMP-005, SEC-019.

### 4.10 `terraform/backend/` (Bootstrap)

**Provisions:** the S3 state bucket (versioned, SSE-KMS with the state key, public access blocked, bucket policy restricting to the pipeline role and authorized operators), the DynamoDB lock table (`LockID` partition key, on-demand billing), and the state KMS key.

**Bootstrap exception:** this is the one component whose own state cannot live in the backend it creates. Its state is local at first apply, then migrated into the bucket it created (`terraform init -migrate-state`). This is a one-time, documented operation per account — the single permitted deviation from the remote-state rule, and it is self-eliminating.

**Implements:** FR-021, FR-022, FR-023, DR-003 (state bucket versioning).

---

## 5. Module Dependency Graph

Cross-module dependencies flow exclusively through root-module wiring of outputs to inputs (docs/03-system-architecture.md Section 2: modules do not read each other's state).

```
terraform/backend/          (bootstrap — applied once, before everything)
        │
        ▼
   modules/network ──────────────┐
        │                        │
        ▼                        ▼
   modules/security ────►   modules/iam
        │      │                 │
        │      └────────┬────────┘
        ▼               ▼
   modules/database   modules/compute ────► modules/cdn ────► modules/dns
        │               │                        │
        └───────┬───────┘                        │
                ▼                                │
        modules/observability ◄──────────────────┘
                │
        modules/compliance   (account-level; depends only on security KMS keys)
```

Dependency rules:

- `network` has no module dependencies (docs/03-system-architecture.md Section 4.7: VPC is foundational).
- `security` depends on `network` (VPC ID, subnet IDs for rotation Lambda placement).
- `iam` depends on `security` (secret ARNs for execution role scoping, KMS key ARNs for boundary statements).
- `compute` depends on `network`, `security`, `iam`.
- `database` depends on `network`, `security`.
- `cdn` depends on `compute` (ALB origin) and `security` (WAF ACL, origin-verify secret).
- `dns` depends on `cdn` (distribution alias target).
- `observability` depends on the components it monitors; it is last in the data-plane chain.
- `compliance` is account-level and nearly independent; it consumes only the audit KMS key.

The graph is acyclic by construction. A proposed module change that would introduce a cycle (e.g., `network` consuming a `compute` output) is an architectural error and must be resolved by moving the resource, not by a workaround such as a data-source lookup that hides the cycle from Terraform.

---

## 6. State Management

### 6.1 Backend Configuration

State lives in the bootstrap-provisioned S3 bucket with DynamoDB locking (FR-021 through FR-023). Per-environment isolation uses distinct state keys under one bucket:

```
s3://cloudwalker-<account_scope>-tfstate/
    ├── dev/terraform.tfstate
    ├── staging/terraform.tfstate
    └── production/terraform.tfstate
```

Each environment root module (`terraform/environments/<env>/`) declares its own backend key. This is the "separate Terraform workspace or state key prefix" isolation required by docs/03-system-architecture.md Section 4.27, implemented as per-directory roots with distinct keys.

**Why per-directory roots rather than `terraform workspace` alone:** workspaces share a single backend configuration and make the active environment an ambient CLI state — an operator with the wrong workspace selected can plan production while believing they target dev. Per-environment directories make the target explicit in the working path and in the pipeline job definition, and allow per-environment provider constraints if ever needed. The term "workspace" in docs/01-vision.md and docs/02-requirements.md denotes this isolated-state-per-environment property, which this layout satisfies.

### 6.2 State Security and Recovery

- Bucket versioning enables recovery of overwritten or corrupted state (FR-022 acceptance criteria, DR-003).
- SSE-KMS with the dedicated state key; bucket policy restricts access to the pipeline role and authorized operators (docs/03-system-architecture.md Section 4.28).
- Public access block enabled at the bucket level.
- Lock contention behavior: a second concurrent apply fails to acquire the DynamoDB lock and exits — the designed outcome (FR-023). Stale locks (crashed runner) are cleared via `terraform force-unlock` following operator verification that no apply is in flight; this action is CloudTrail-visible.

### 6.3 Bootstrap Procedure

Executed once per AWS account, before any environment applies:

1. `terraform apply` in `terraform/backend/` with local state.
2. Migrate the backend's own state into the created bucket (`terraform init -migrate-state`).
3. Confirm versioning, encryption, and lock table via the acceptance criteria of FR-022/FR-023.

After bootstrap, no local state exists anywhere in the system, and no `terraform.tfstate` is ever committed (FR-021 acceptance criteria).

---

## 7. Environment Strategy

Three environments, one account (v1 constraint, docs/04-network-design.md Section 23), identical module source (NFR-027):

| Property | dev | staging | production |
|---|---|---|---|
| Purpose | Integration of in-progress work | Production-parity pre-release validation | Live traffic |
| `nat_gateway_count` | 1 | 2 | 2 |
| `enable_multi_az` (RDS) | false | true | true |
| ElastiCache replica | disabled | enabled | enabled |
| `min_task_count` | 1 | 2 | 2 |
| Terraform apply gate | automatic on merge | automatic on merge | manual approval (FR-029) |
| Alarm actions | Slack only | Slack only | PagerDuty + Slack (OPS-010) |
| Backup retention | 7 days | 7 days | 7 days minimum (DR-001), production may extend |

The dev cost reductions use exactly the toggles required by NFR-023 (`enable_multi_az = false`, `nat_gateway_count = 1`) and are prohibited in production: the production `.tfvars` is reviewed against this table, and a production plan showing single-NAT or single-AZ database is a review-rejectable defect. Staging is deliberately production-parity — the gap between staging and production is limited to scale variables and alerting routes, preserving the "minimal gap" principle of docs/01-vision.md Section 4.2.

Environment isolation properties in the single account: separate state files (Section 6.1), separate resource names via the `<environment>` naming segment (Section 9), no cross-environment network paths (each environment provisions its own VPC), and IAM scoping of the pipeline role per target environment via the OIDC `sub` claim (docs/05-security-model.md Section 5.2).

---

## 8. Variable and Configuration Model

Configuration flows through exactly three layers:

1. **Module variables with safe defaults.** Every module input has a type, description, and — where a universal safe value exists — a default. Security-relevant defaults always default closed (e.g., `enable_multi_az = true`; cost-reduction requires explicit opt-out).
2. **Environment `.tfvars`.** Per-environment values (scale, toggles, domain names) live in `terraform/environments/<env>/<env>.tfvars`. Non-sensitive values are committed — they are configuration of record, and the open-source constraint (docs/03-system-architecture.md Section 14) requires that they contain no secrets or account IDs.
3. **Sensitive and account-specific values.** Account IDs, alert endpoint addresses, and any value unsuitable for a public repository arrive via pipeline-injected variables (GitHub environment configuration) or are generated inside AWS (secret values are created by Secrets Manager resources with generated random values — they never exist in configuration at all).

**Validation at the variable layer:** module variables carry `validation` blocks for structurally checkable constraints (CIDR format, port ranges, retention minimums such as `backup_retention_days >= 7` per DR-001). Invalid configuration fails at plan time in Stage 7 rather than at apply time — consistent with P3 (Fail Explicitly, docs/01-vision.md).

**No hardcoded environment values in module source** (NFR-004 acceptance criteria): the pipeline's lint stage greps module source for account IDs, hardcoded ARNs, and literal CIDRs outside variable defaults.

---

## 9. Naming and Tagging Standards

### Naming

All resources follow `cloudwalker-<environment>-<component>-<qualifier>` (NFR-024). Examples of record:

| Resource | Name |
|---|---|
| VPC | `cloudwalker-prod-vpc` |
| Private app subnet A2 | `cloudwalker-prod-subnet-private-app-a` |
| ALB security group | `cloudwalker-prod-alb-sg` |
| ECS cluster | `cloudwalker-prod-ecs-cluster` |
| RDS instance | `cloudwalker-prod-rds-primary` |
| Flow Logs role | `cloudwalker-prod-flow-logs-role` |
| KMS data key alias | `alias/cloudwalker-prod-data-key` |

Names are constructed in one place per module (a `locals` block deriving from `var.environment`), never assembled ad hoc at resource declarations. Security group names match docs/04-network-design.md Section 11 exactly.

### Tagging

Every resource carries the four mandatory tags (NFR-025), applied via provider `default_tags` so omission is structurally impossible rather than review-dependent:

| Tag | Value |
|---|---|
| `Project` | `cloudwalker` |
| `Environment` | `dev` \| `staging` \| `production` |
| `ManagedBy` | `terraform` |
| `Owner` | `cloudwalker-core-team` |

AWS Config's tagging compliance rule (COMP-002, NFR-025 verification) provides the continuous check; `default_tags` provides the structural guarantee. Resources that do not support tags (e.g., route table associations) are exempt by AWS API limitation, not by policy.

---

## 10. Provisioning Order

Terraform derives execution order from the resource graph; this section documents the logical order for operator comprehension and for partial-apply recovery reasoning (FR-034):

1. **Bootstrap** (`terraform/backend/`) — once per account.
2. **Compliance** — CloudTrail, Config, GuardDuty, Security Hub first, so every subsequent provisioning API call is audited from the beginning. This ordering is a deliberate security decision: the audit trail predates the auditable actions.
3. **Network** — VPC through endpoints (docs/04-network-design.md).
4. **Security** — KMS keys, security groups, WAF, secrets.
5. **IAM** — OIDC provider, roles, boundaries.
6. **Database** — RDS and ElastiCache (longest-provisioning resources, ~15–20 minutes for Multi-AZ RDS; started as early as dependencies permit).
7. **Compute** — ECR, ALB, ECS. The first ECS service apply requires an image in ECR; the pipeline orders image push (Stage 6) before Terraform apply (Stage 8), so this is satisfied on every run including the first (docs/07-ci-cd-design.md).
8. **CDN, DNS** — CloudFront distribution (deploys in ~5–10 minutes), then the alias record. DNS is last: the domain resolves only after everything behind it is serving.

Within a single `terraform apply`, this ordering emerges from declared dependencies. Its documentation value is for recovery: an apply that failed during step 6 has a known-good prefix (steps 1–5) and a known-untouched suffix (steps 7–8), which bounds the assessment phase of the infrastructure rollback runbook.

---

## 11. Drift Detection and Reconciliation

Console-originated changes are incidents, not configuration paths (docs/01-vision.md Section 4.1, NFR-021). The detection and reconciliation loop:

1. **Scheduled drift check (NFR-019):** a scheduled GitHub Actions workflow runs `terraform plan -detailed-exitcode` against each environment daily. Exit code 2 (changes present) publishes to the warning SNS topic with the plan summary.
2. **Continuous configuration recording (COMP-002):** AWS Config records the change immediately, independent of the drift schedule.
3. **Attribution (COMP-006):** CloudTrail identifies the principal, which for console changes is a human identity rather than the pipeline role — itself the anomaly signal.
4. **Reconciliation:** drift is resolved in exactly one of two directions — revert (apply the declared state, discarding the console change) or adopt (a PR that encodes the change in Terraform, reviewed and applied through the pipeline). Leaving drift standing is not an option; the drift check re-alerts every cycle until the plan is clean.

Emergency break-glass changes (NFR-021) intentionally create drift; the break-glass procedure ends with mandatory reconciliation through the adopt path.

---

## 12. Terraform Coding Standards

These standards operationalize NFR-011 through NFR-013 and docs/01-vision.md Sections 4.5/P6. They are enforced by pipeline Stage 3 (OPS-006) where mechanically checkable, and by review where not.

- **Formatting:** `terraform fmt -check` clean (NFR-013). Pipeline-enforced.
- **Validation:** `terraform validate` and `tflint` clean (NFR-012). Pipeline-enforced.
- **Versions pinned:** required Terraform version and AWS provider version constrained in every root; `.terraform.lock.hcl` committed (docs/05-security-model.md Section 10, Terraform supply chain).
- **Module READMEs:** every module documents purpose, inputs, and outputs in a table (NFR-011). Doc completeness is a review gate.
- **Comments explain why:** required at every security group rule, IAM condition block, wildcard exception (docs/05-security-model.md Section 5.5), and routing decision (P6). Comments that restate the code are review-rejectable.
- **No `depends_on` where a data dependency exists:** explicit `depends_on` is reserved for genuinely implicit dependencies (e.g., IAM propagation before first use) and requires a why-comment.
- **`prevent_destroy` lifecycle guards** on stateful resources whose destruction is irreversible or expensive: RDS instance, state bucket, KMS keys, CloudTrail bucket, ECR repository. Destroying these requires a deliberate two-step change (remove the guard, then destroy), each reviewed.
- **No provisioners.** `local-exec`/`remote-exec` embed imperative steps inside declarative applies, breaking idempotency (NFR-010). Anything imperative belongs in the pipeline (`scripts/`), not in Terraform.

---

## 13. Failure Scenarios

| Failure | Impact | Recovery | Mitigation |
|---|---|---|---|
| Partial `terraform apply` failure | Infrastructure in mixed state: some resources new, some prior (docs/03-system-architecture.md Section 4.26) | Infrastructure rollback runbook (FR-034, DR-006): stop pipeline, assess against Section 10 ordering, `git revert`, re-apply, validate | Module boundaries minimize per-apply blast radius; state versioning; post-apply validation catches silent partial failures |
| State file corruption | Plans diverge from reality; applies may duplicate or orphan resources | Restore prior state object version from S3 (FR-022 acceptance criteria), re-plan, reconcile | Bucket versioning; DynamoDB locking prevents the concurrent-write corruption class |
| Stale state lock | All applies for the environment blocked | Verify no apply in flight, `terraform force-unlock`, audit via CloudTrail | Lock timeout behavior; documented in runbooks |
| State bucket accidental deletion attempt | Total loss of state would require full re-import | `prevent_destroy` guard blocks Terraform-path deletion; bucket policy and boundary deny out-of-band deletion | Versioning + optional cross-region replication (DR-004 pattern) for the state bucket |
| Provider version regression | New provider version changes resource behavior mid-stream | Pinned versions + committed lock file mean upgrades are explicit PRs, testable in dev first | Version constraints; environment promotion order (dev → staging → production) |
| Drift accumulating unnoticed | Declared and actual state diverge; next apply produces surprise changes | Daily drift check (Section 11) bounds detection latency to 24h; Config detects immediately | NFR-019, NFR-021, COMP-002 |
| Bootstrap state lost before migration | Backend resources exist but are unmanaged | Re-import bootstrap resources (`terraform import`) — small, enumerable resource set | Bootstrap is three resources; import path documented in the bootstrap README |

---

## 14. Design Tradeoffs

| Decision | Alternative Considered | Choice | Rationale |
|---|---|---|---|
| Per-environment root directories | Terraform CLI workspaces | Per-directory roots with distinct state keys | Explicit target in path and pipeline job; no ambient workspace-selection risk; per-env backend keys visible in code. Satisfies the isolation intent of docs/01-vision.md Section 4.1. |
| One state file per environment | State-per-module (fine-grained state splitting) | One state per environment | State-per-module reduces blast radius but multiplies backend configs, cross-state data lookups, and apply orchestration. At CloudWalker's resource count (~1 VPC-scale environment), single-state applies remain fast and the module graph (Section 5) is enforceable within one plan. Revisit if apply time or team concurrency demands it. |
| `default_tags` at provider | Per-resource tag maps | Provider `default_tags` | Structural guarantee over convention; a forgotten tag block cannot exist (NFR-025). |
| Committed non-sensitive `.tfvars` | All tfvars untracked | Commit non-sensitive, exclude sensitive | Environment configuration is architecture of record and must be reviewable/reproducible (P1); the open-source constraint governs what qualifies as committable. |
| `prevent_destroy` on stateful resources | Rely on plan review alone | Lifecycle guards | Plan review is human; guards are structural. Two-step destroy makes irreversible actions deliberate (matches KMS deletion-window reasoning in docs/05-security-model.md Section 9.1). |
| No provisioners | Terraform-embedded scripts | Pipeline-owned scripts in `scripts/` | Preserves apply idempotency (NFR-010); imperative validation belongs to the pipeline stage that owns it (FR-030). |

---

## 15. Constraints

- **Terraform only; AWS provider only** (docs/03-system-architecture.md Section 14). No CDK, CloudFormation, Pulumi, or third-party providers in v1.
- **Terraform apply is not transactional.** Partial failure is a permanent characteristic to be managed (runbook, ordering documentation, validation), not eliminated (docs/03-system-architecture.md Section 4.26).
- **Single account.** Environment isolation is state + naming + IAM, not account boundaries (Section 7; remediation in docs/10-roadmap.md).
- **Public repository.** Module source, environment structure, and non-sensitive configuration are public; the configuration model (Section 8) exists to make that safe.
- **Bootstrap exception.** One documented local-state-then-migrate step per account (Section 6.3). This is the only permitted manual sequence in the platform, and it is executed once.

---

## 16. Future Enhancements

Sequencing governed by docs/10-roadmap.md:

- **Per-environment AWS accounts** (AWS Organizations): environment roots retarget per-account backends; module source is unchanged — the payoff of NFR-027 discipline.
- **State-per-module splitting** if apply duration or team concurrency justifies the orchestration cost (Section 14).
- **Policy-as-code gate** (OPA/Sentinel-style checks or `tflint` custom rules) in Stage 3, mechanically enforcing standards currently held by review: wildcard-exception documentation, SG rule shape, mandatory `prevent_destroy` coverage.
- **Terraform module registry publication** of individual modules, serving the partial-adoption goal (G7, docs/01-vision.md).
- **Automated drift remediation** for a whitelisted resource class (tags, log retention): drift check output feeds an auto-generated reconciliation PR rather than only an alert.

---

## 17. Infrastructure Summary

The infrastructure design maps the CloudWalker architecture onto ten Terraform units — nine modules plus a one-time bootstrap — connected by an acyclic output-to-input graph and applied per environment from identical source. State is remote, versioned, encrypted, and locked from the first post-bootstrap apply. Environment differences are confined to reviewed `.tfvars`; environment parity is a property of the layout, not a discipline. Naming and tagging are structurally enforced; drift is detected daily and attributed immediately; irreversible actions are gated twice.

The design's central bet, inherited from docs/01-vision.md: explicitness over abstraction. Modules are readable in isolation, dependencies are visible in root-module wiring, and every deviation-prone surface (tags, destroys, versions, secrets) is converted from convention into structure.

The next document, docs/07-ci-cd-design.md, specifies the pipeline that exercises this design: how code and configuration changes travel from commit through the twelve stages to a validated production deployment.

---

| Version | Date | Author | Summary |
|---|---|---|---|
| 1.0.0 | 2026-07-21 | CloudWalker Core Team | Initial infrastructure design specification |

---

*This document is authoritative for the Terraform implementation structure. Changes to module boundaries, state design, or environment strategy require an update to this document and a corresponding Architecture Decision Record before implementation begins. Any discrepancy between this document and the code under `terraform/` is treated as an implementation defect.*
