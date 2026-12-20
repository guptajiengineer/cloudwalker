# CloudWalker Security Model

**Project:** CloudWalker
**Document:** docs/05-security-model.md
**Version:** 1.0.0
**Status:** Active
**Owner:** CloudWalker Core Team
**Last Updated:** 2026-07-21

---

## Table of Contents

1. [Purpose](#1-purpose)
2. [Security Design Goals](#2-security-design-goals)
3. [Threat Model](#3-threat-model)
4. [Trust Boundaries](#4-trust-boundaries)
5. [Identity and Access Management](#5-identity-and-access-management)
6. [Ingress Security Chain](#6-ingress-security-chain)
7. [Network Security Controls](#7-network-security-controls)
8. [Secrets Management](#8-secrets-management)
9. [Encryption Model](#9-encryption-model)
10. [Supply Chain Security](#10-supply-chain-security)
11. [Detective Controls](#11-detective-controls)
12. [Incident Response Model](#12-incident-response-model)
13. [Security Failure Scenarios](#13-security-failure-scenarios)
14. [Security Constraints](#14-security-constraints)
15. [Future Enhancements](#15-future-enhancements)
16. [Security Summary](#16-security-summary)

---

## 1. Purpose

This document consolidates the CloudWalker security architecture into a single authoritative specification. It defines the threat model, trust boundaries, identity model, secret lifecycle, encryption posture, supply chain controls, and detective control coverage for the v1.0 platform.

### Relationship with Prior Documents

- **docs/01-vision.md** — establishes Security by Default as a structural property (Section 4.3): controls are not configuration options and cannot be disabled.
- **docs/02-requirements.md** — defines the binding security requirements SEC-001 through SEC-021 and compliance requirements COMP-001 through COMP-007. Every control in this document traces to those IDs.
- **docs/03-system-architecture.md** — defines the component-level security responsibilities (Sections 4 and 8) that this document organizes into a coherent model.
- **docs/04-network-design.md** — specifies the network-layer enforcement (security groups, NACLs, route isolation, prefix lists) in Sections 11, 12, and 17. This document does not restate those rule tables; it references them.

This document adds the threat model, trust boundary analysis, secret lifecycle specification, and incident response model that no prior document holds. Where a control is already fully specified elsewhere, this document references it rather than duplicating it.

---

## 2. Security Design Goals

**Defense in Depth.** No resource is protected by a single control. Every attack path crosses at least two independent enforcement layers (docs/04-network-design.md Section 17). The compromise of any one control — a leaked origin header secret, a misconfigured security group, a WAF rule gap — does not by itself produce a breach.

**Least Privilege.** Every IAM principal, security group, and endpoint policy grants only the access its function requires (P2 in docs/01-vision.md, SEC-007, NFR-020). Wildcard grants require documented justification at the point of declaration.

**No Long-Lived Credentials.** The platform contains zero IAM user access keys (SEC-001). CI/CD authenticates via GitHub OIDC federation (SEC-002); ECS tasks authenticate via task roles; operators authenticate via their organization's federated identity. Credential theft as an attack class is structurally reduced to short-lived token theft.

**Bounded Compromise Windows.** All rotatable secrets rotate on a 30-day cycle (SEC-004). A stolen credential has a maximum useful lifetime of one rotation cycle; most (OIDC tokens, task role session credentials) expire within hours.

**Structural, Not Procedural.** Security properties are enforced by Terraform-declared infrastructure (route tables with no external routes, SG chaining, tag immutability), not by operational discipline. A control that depends on humans remembering to apply it is a design defect under this model.

**Auditable by Construction.** Every API call is recorded by CloudTrail and traceable to a commit and pipeline run (COMP-001, COMP-006). Every configuration state is recorded by AWS Config (COMP-002). The audit trail exists whether or not anyone is watching it.

---

## 3. Threat Model

The threat model enumerates the attack classes CloudWalker v1.0 defends against and the controls that address each. Attack classes are ordered by exposure: internet-facing surfaces first, internal surfaces last.

### 3.1 T1 — Direct Attacks on the Public Application Surface

**Vector:** SQLi, XSS, request smuggling, known-CVE exploitation, credential stuffing, and scanner traffic against the application domain.

**Controls:**
- AWS WAF managed rule groups at the CloudFront distribution (AWSManagedRulesCommonRuleSet, AWSManagedRulesSQLiRuleSet, AWSManagedRulesKnownBadInputsRuleSet, AWSManagedRulesAmazonIpReputationList) block matched requests at the edge before origin forwarding (FR-014, SEC-009).
- TLS 1.2 minimum on the client-to-CloudFront leg (SEC-005) eliminates downgrade-based interception.
- WAF logs and ALB access logs (S3 + Athena, FR-039, FR-040) provide the forensic record for rule tuning after novel attack patterns are observed.

**Residual risk:** Zero-day application vulnerabilities not covered by managed rule groups. Mitigation is application-layer responsibility plus the containment controls in T4.

### 3.2 T2 — Origin Bypass

**Vector:** An attacker discovers the ALB DNS name (trivially enumerable) and sends requests directly to the ALB, bypassing CloudFront and WAF inspection.

**Controls (three independent layers, per docs/03-system-architecture.md Section 8):**
1. ALB security group inbound restricted to the `com.amazonaws.global.cloudfront.origin-facing` managed prefix list — non-CloudFront SYN packets are dropped at the ENI (SEC-010).
2. ALB listener rule rejects any request missing the correct `X-Origin-Verify` header value with a fixed 403 (SEC-011).
3. WAF inspects all CloudFront-originating traffic, so even an attacker relaying through their own CloudFront distribution (which places their traffic inside the prefix list) is inspected — and still lacks the header secret.

**Residual risk:** Simultaneous compromise of the header secret and use of a CloudFront-relayed path. Bounded by 30-day rotation of the header secret (Section 8.4).

### 3.3 T3 — Credential Theft and Privilege Escalation

**Vector:** Theft of CI/CD credentials, ECS task credentials, or Terraform state access; escalation from application-level to infrastructure-level permissions.

**Controls:**
- No long-lived keys exist to steal (SEC-001). The GitHub OIDC trust policy restricts the `sub` claim to the CloudWalker repository and target branch/environment (SEC-002) — a stolen OIDC token from another repository cannot assume the role.
- Task execution role / task role separation (FR-046, SEC-003): application code compromise yields only the task role's application-scoped permissions, never ECR push, Secrets Manager write, or log group creation.
- Permissions boundaries on all ECS and CI/CD roles (SEC-018) cap the maximum grantable permissions even if a policy is later over-broadened.
- Terraform state bucket access is restricted to the GitHub Actions role and authorized operators; state is SSE-KMS encrypted (docs/03-system-architecture.md Section 4.28).

**Residual risk:** Compromise of the GitHub repository itself (malicious workflow modification). Mitigated by branch protection with mandatory review (NFR-022) and the production manual approval gate (FR-029).

### 3.4 T4 — Compromised Application Container

**Vector:** An attacker achieves remote code execution inside an ECS task via an application vulnerability.

**Containment (blast radius analysis):**
- **Lateral movement:** The ECS task security group has no inbound rule permitting task-to-task connections (docs/04-network-design.md Section 11.2). Pivoting between tasks at the network layer is not possible.
- **Data tier:** The attacker reaches RDS and Redis only on ports 5432/6379 with the credentials the task legitimately holds. This is the accepted maximum blast radius of an application compromise; database-level access controls and audit logging bound what those credentials can do.
- **AWS API:** The attacker holds the task role only — application-scoped ARNs, no infrastructure permissions (SEC-021).
- **Exfiltration:** Outbound is limited to 443 via NAT, DNS, and the data tier ports. VPC Flow Logs record the traffic; GuardDuty analyzes it for C2 and exfiltration indicators (COMP-003). FQDN-level egress filtering is a documented v1 gap (docs/04-network-design.md Section 23) addressed in the roadmap.
- **Persistence:** Tasks are immutable and ephemeral. Task replacement (deployment, scaling, failure) destroys any in-container persistence. There is no writable image, no SSH daemon, and no instance to backdoor.

### 3.5 T5 — Supply Chain Attacks

**Vector:** Malicious or vulnerable dependencies in the application image, base image CVEs, or tampered images in the registry.

**Controls:** Trivy scan gates every image before ECR push, failing on Critical/High findings (FR-026, SEC-016). Dependency scanning runs in the lint/test stage (SEC-017). ECR tag immutability guarantees a commit SHA tag always references the same image digest (FR-027) — an attacker cannot silently replace a deployed image. ECR native scanning provides continuous post-push scanning as new CVEs are published. Section 10 specifies the full chain.

### 3.6 T6 — Insider and Operational Threats

**Vector:** Well-intentioned or malicious console changes, drift from declared state, unauthorized infrastructure modification.

**Controls:** Console changes are structurally detectable: scheduled drift detection (NFR-019) plus AWS Config recording (COMP-002) plus CloudTrail attribution (COMP-006). All changes must travel through the pipeline with review (NFR-021, NFR-022). Break-glass procedures exist but produce a full CloudTrail audit trail (docs/03-system-architecture.md Section 12).

### 3.7 Explicit Non-Goals (v1)

The following are out of the v1 threat model, consistent with docs/01-vision.md Section 6:
- **DDoS beyond AWS Shield Standard.** Shield Standard (automatic, free) covers L3/L4. Shield Advanced is not provisioned in v1.
- **Service-to-service mTLS.** There is one application service; there is no service-to-service traffic to authenticate. Deferred with the service mesh evaluation (v2).
- **Formal compliance certification.** The provisioned controls are preconditions for SOC2/PCI-DSS/HIPAA but do not constitute certification (docs/03-system-architecture.md Section 14).

---

## 4. Trust Boundaries

CloudWalker defines five trust boundaries. Every boundary crossing is enforced by at least one preventive control and observed by at least one detective control.

| # | Boundary | What Crosses It | Preventive Controls | Detective Controls |
|---|---|---|---|---|
| TB-1 | Internet → CloudFront edge | All user traffic | TLS 1.2+, WAF managed rule groups | WAF logs, CloudFront metrics |
| TB-2 | CloudFront → VPC (ALB) | WAF-passed requests | CloudFront prefix list on ALB SG, `X-Origin-Verify` listener rule, TLS 1.2+ | ALB access logs (S3/Athena), VPC Flow Logs |
| TB-3 | ALB → Private App tier (ECS) | Header-validated requests | ECS Task SG (source: ALB SG only), no public IPs, no IGW route | VPC Flow Logs, ALB target metrics |
| TB-4 | Private App → Private DB tier | Application data queries | RDS/Redis SGs (source: ECS Task SG only), DB NACLs, local-only route table | VPC Flow Logs, RDS/Redis connection metrics |
| TB-5 | GitHub → AWS control plane | Pipeline-driven infrastructure changes | OIDC federation with repo/branch-scoped trust policy, permissions boundary, production approval gate | CloudTrail, drift detection, Config |

Two properties of this boundary model are deliberate:

**Boundaries are unidirectional.** Traffic initiation is permitted only in the direction shown. The data tier cannot initiate connections to the app tier, the app tier cannot initiate connections to the ALB, and nothing inside the VPC can initiate connections to CloudFront's origin-facing infrastructure. This is enforced by security group rule direction and, for TB-4, by the absence of any external route in the private DB route table (docs/04-network-design.md Section 7.4).

**TB-5 is a control-plane boundary, not a data-plane boundary.** GitHub Actions never touches application traffic. Its role permits infrastructure mutation only, and only for the duration of a pipeline run. The separation between control-plane identity (pipeline role) and data-plane identity (task roles) means a pipeline compromise and an application compromise yield disjoint permission sets.

---

## 5. Identity and Access Management

### 5.1 IAM Principal Inventory

CloudWalker v1.0 defines exactly five categories of IAM principals. No IAM users exist (SEC-001).

| Principal | Type | Assumed By | Permission Scope | Requirement |
|---|---|---|---|---|
| GitHub Actions pipeline role | Federated role (OIDC) | GitHub Actions runs from the CloudWalker repository | Terraform provisioning, ECR push, ECS deploy, post-apply validation reads | FR-020, SEC-002 |
| ECS task execution role | Service role | ECS agent | ECR image pull, `secretsmanager:GetSecretValue` on task secret ARNs, CloudWatch Logs stream writes | FR-046, SEC-003 |
| ECS task role | Service role | Application code (AWS SDK) | Application-specific resource ARNs only | FR-046, SEC-021 |
| Rotation Lambda execution roles | Service role | Secrets rotation Lambda functions | `secretsmanager:PutSecretValue`/`UpdateSecretVersionStage` on the rotated secret, target service credential update | SEC-004 |
| Flow Logs delivery role | Service role | VPC Flow Logs service | `logs:CreateLogStream`, `logs:PutLogEvents` scoped to the flow log group | docs/04-network-design.md Section 4 |

### 5.2 GitHub OIDC Federation

The IAM OIDC Identity Provider trusts `token.actions.githubusercontent.com`. The pipeline role's trust policy conditions:

- `aud` claim must equal `sts.amazonaws.com`.
- `sub` claim must match the CloudWalker repository and the specific branch or GitHub environment for the target deployment stage. Production applies uses the production GitHub environment `sub` pattern, which is gated by the manual approval configured on that environment (FR-029).

This design means the blast radius of a compromised workflow in any *other* repository is zero — the trust policy simply does not match. Within the CloudWalker repository, a malicious workflow on a feature branch cannot assume the production role because the `sub` claim will not match the production environment pattern.

**Why per-environment sub scoping exists:** a single role trusted by the whole repository would allow any branch — including an attacker's pull request branch, if workflows were misconfigured to run with credentials on PRs — to mutate production. Scoping the claim to protected branches/environments makes branch protection (NFR-022) a security control, not just a process control.

### 5.3 Execution Role vs Task Role Separation

The two-role model (specified in docs/03-system-architecture.md Sections 4.21–4.22) exists to make privilege escalation from application code structurally impossible rather than procedurally discouraged. The enforcement rule for reviews: **any permission that the ECS agent needs is execution-role-only; any permission the application needs is task-role-only; a permission needed by neither is granted to neither.** Overlap findings in IAM policy review are treated as defects (SEC-003 acceptance criteria).

### 5.4 Permissions Boundaries

All roles created for CI/CD and application use carry a permissions boundary policy (SEC-018). The boundary denies, regardless of attached policies:

- IAM principal creation and policy attachment outside the `cloudwalker-*` namespace
- Modification or deletion of CloudTrail trails, Config recorders, and GuardDuty detectors
- KMS key policy modification and key deletion scheduling
- Permissions boundary detachment (self-referential protection)

The boundary is the backstop against policy drift: even if a future policy change over-grants a role, the effective permissions remain capped. The pipeline role's boundary additionally scopes resource mutation to the deployment region (us-east-1) and the `cloudwalker-*` resource namespace.

### 5.5 Wildcard Policy Governance

Wildcard `Resource: "*"` grants are prohibited except where the AWS API provides no resource-level scoping (SEC-007). Each exception is documented with a code comment at the point of declaration (P6, docs/01-vision.md). The v1 accepted exceptions:

| Action | Reason |
|---|---|
| `ecr:GetAuthorizationToken` | AWS does not support resource-level scoping for this action |
| `xray:PutTraceSegments`, `xray:PutTelemetryRecords` | X-Ray trace ingestion has no resource-level scoping |
| `cloudwatch:PutMetricData` | Scoped by `cloudwatch:namespace` condition instead of resource ARN |

Any new wildcard requires the same treatment: condition-key scoping where available, documented justification always, and review in the pipeline (OPS-006 gates plus human review per NFR-022).

### 5.6 Human Operator Access

Operators access AWS through their organization's federated identity with read-only permissions for diagnostics (docs/01-vision.md Section 4.1: the console is a read-only diagnostic interface). Interactive access to running tasks uses ECS Exec over SSM Session Manager via the SSM Messages VPC endpoint — no SSH, no bastion, no VPN (docs/04-network-design.md Section 21). Session Manager sessions are logged, providing an audit trail for interactive access that SSH cannot provide without additional tooling. Break-glass write access follows the documented emergency procedure (NFR-021) and is reconciled through Terraform afterward.

---

## 6. Ingress Security Chain

The ingress chain is fully specified across docs/03-system-architecture.md (Section 8) and docs/04-network-design.md (Sections 14 and 17). This section defines only the control ownership and failure semantics of the chain, which no prior document consolidates.

| Order | Control | Enforced By | Fails Open or Closed | On Control Failure |
|---|---|---|---|---|
| 1 | TLS 1.2+ termination | CloudFront (ACM cert) | Closed | Handshake failure; no plaintext fallback |
| 2 | WAF managed rule groups | WAF at CloudFront distribution | Closed for blocked patterns | Rule misconfiguration can false-positive; staged via count mode first |
| 3 | CloudFront prefix list | ALB security group | Closed | Non-CloudFront sources dropped at ENI; no log entry beyond Flow Logs REJECT |
| 4 | `X-Origin-Verify` header validation | ALB listener rule | Closed | Missing/wrong header → fixed 403 |
| 5 | Target health routing | ALB target group | Closed | No healthy targets → 502/503, circuit breaker engaged if deployment-caused |
| 6 | Source SG restriction | ECS Task SG | Closed | Non-ALB sources dropped at task ENI |

Every control in the chain fails closed. There is no degraded mode in which traffic reaches ECS tasks with fewer than all six controls applied. This is the property that makes the chain a security guarantee rather than a best-effort filter: an outage in any control layer produces unavailability, never exposure. The tradeoff — CloudFront as a mandatory dependency — is accepted and documented in docs/04-network-design.md Section 23.

### Origin Header Secret Lifecycle

The `X-Origin-Verify` secret is generated at provisioning time, stored in Secrets Manager, injected into the CloudFront origin custom header configuration and the ALB listener rule by Terraform, and rotated on a 30-day cycle by a dedicated rotation Lambda (Section 8.4). Rotation is two-phased to avoid a validation gap: the ALB listener rule accepts both current and pending secret values during the rotation window, CloudFront is updated to the new value, then the old value is retired. A single-phase rotation would 403 all traffic between the CloudFront update and the ALB update; the two-phase design makes rotation invisible to users.

---

## 7. Network Security Controls

Network-layer controls are the authoritative domain of docs/04-network-design.md. This document does not restate the security group tables (Section 11), NACL rules (Section 12), or route isolation design (Section 7). The security model depends on the following properties established there:

- **Route-layer data tier isolation** (docs/04-network-design.md Section 7.4): the private DB route table contains only the local route. This control cannot be bypassed by any security group misconfiguration.
- **Security group chaining** (Section 11): all intra-VPC rules reference security group IDs, not CIDRs, so access control tracks resource identity through IP churn.
- **Prefix-list-restricted ALB** (Section 11.1): the ALB's public IP is unreachable except from CloudFront origin-facing ranges.
- **DB subnet NACLs** (Section 12): stateless CIDR-level backstop beneath the security group layer (SEC-015).
- **VPC Flow Logs** (Section 4): ENI-level traffic record feeding GuardDuty and forensic workflows.

One addition this document makes explicit: **network controls are also detective inputs.** Flow Log REJECT records against the DB subnets are an indicator of lateral movement attempts and feed the incident response model (Section 12). A security control that silently drops traffic without recording it would satisfy the preventive requirement but fail the auditability goal; CloudWalker's controls do both.

---

## 8. Secrets Management

### 8.1 Secret Inventory

| Secret | Store | Consumers | Rotation Mechanism | Cycle |
|---|---|---|---|---|
| RDS master credentials | Secrets Manager | ECS tasks (via `secrets` block), rotation infrastructure | Native RDS rotation | 30 days |
| Application secrets (session keys, signing keys) | Secrets Manager | ECS tasks | Lambda rotation function | 30 days |
| Third-party API keys | Secrets Manager | ECS tasks | Lambda rotation function (where the provider API supports programmatic rotation); manual runbook otherwise | 30 days |
| `X-Origin-Verify` header secret | Secrets Manager | CloudFront origin config, ALB listener rule | Lambda rotation function (two-phase, Section 6) | 30 days |

This inventory matches the rotation strategy defined in the Architecture Diagram (RDS: native 30d; API keys: Lambda rotation if supported; app secrets: Lambda rotation 30d) and SEC-004.

### 8.2 Distribution Path

Secrets reach application containers through exactly one path: the task definition `secrets` block, resolved by the ECS agent using the task execution role at container startup, over the Secrets Manager VPC Interface Endpoint (FR-019, docs/03-system-architecture.md Section 8). Prohibited paths, enforced by review and secret-scanning (SEC-020):

- Plaintext environment variables in task definitions
- Baked into container image layers
- Terraform state plaintext (secrets are created with generated values or referenced by ARN; values never transit `plan` output)
- CI/CD logs (GitHub Actions secret masking plus the structural absence of secret values from pipeline context)
- Application log output (structured logging discipline; log-sampling audit per SEC-020 verification)

### 8.3 Rotation Failure Handling

Rotation failure is an operational event, not a security event, provided the current secret remains valid. The rotation Lambda emits failure metrics to CloudWatch; an alarm publishes to SNS on rotation failure (OPS-004 path). The secrets rotation failure runbook (OPS-011) governs recovery. A secret that exceeds its rotation window without successful rotation is escalated at warning severity after one missed cycle and critical severity after two — stale credentials accumulating silently is the failure mode SEC-004 exists to prevent.

### 8.4 Rotation Impact on Running Tasks

Running tasks hold the secret values injected at startup. Rotation does not restart tasks. Consequences, by secret:

- **RDS credentials:** native rotation uses the multi-user strategy alternation so that the previous credential remains valid through one rotation cycle; tasks reconnecting with startup-injected credentials succeed until their natural replacement. Task churn (deployments, scaling) completes credential propagation well within the validity overlap.
- **Origin header secret:** the two-phase rotation (Section 6) keeps both values valid during the window; no task involvement — the header is validated by the ALB, not by application code.
- **Application secrets:** rotation functions maintain a one-version overlap where the consuming system permits. Where a third-party API invalidates the old key immediately on rotation, rotation is scheduled with a forced ECS service redeployment in the same maintenance operation.

---

## 9. Encryption Model

### 9.1 At Rest

All persistent data is encrypted via KMS (SEC-006). Key assignment:

| Data Store | Encryption | Key |
|---|---|---|
| RDS PostgreSQL storage, automated backups, snapshots | SSE via KMS | Customer-managed key (CMK), `cloudwalker-<env>-data-key` |
| ElastiCache Redis at rest | SSE via KMS | Same data CMK |
| Secrets Manager secrets | Envelope encryption via KMS | Dedicated CMK, `cloudwalker-<env>-secrets-key` |
| S3: Terraform state | SSE-KMS | Dedicated CMK, `cloudwalker-<env>-state-key` |
| S3: ALB access logs, WAF logs, artifacts | SSE-KMS | Logging CMK, `cloudwalker-<env>-logs-key` |
| S3: CloudTrail / Config buckets | SSE-KMS | Audit CMK, `cloudwalker-<env>-audit-key` |
| CloudWatch Logs groups | AWS-managed encryption (default); CMK association available per log group | AWS-managed |
| ECR images | SSE (AES-256 default) | AWS-managed |

**Why customer-managed keys for data, secrets, state, and audit:** CMKs provide key policies (restricting which principals can use the key independently of IAM identity policies), CloudTrail-visible key usage auditing, and annual automatic rotation. Separating keys by data class means a key policy error or key compromise is bounded to one class — the audit key's policy denies use by all principals except CloudTrail and Config, so no application or pipeline compromise can decrypt audit history.

**Key deletion protection:** all CMKs are provisioned with a 30-day deletion window and the permissions boundary (Section 5.4) denies deletion scheduling to all platform roles. Key deletion is the single most destructive reversible-looking action in AWS; it is gated accordingly.

### 9.2 In Transit

TLS 1.2 minimum on every hop that CloudWalker controls (SEC-005), as specified hop-by-hop in docs/04-network-design.md Section 14:

- Client → CloudFront: TLS 1.2+ (CloudFront security policy)
- CloudFront → ALB: TLS 1.2+ (ACM certificate on the ALB listener)
- ECS → RDS: `sslmode=require` on all connections
- ECS → Redis: ElastiCache in-transit encryption (TLS) enabled on the replication group
- ECS → AWS APIs: HTTPS over VPC Interface Endpoints
- ECS → external APIs: HTTPS via NAT; plaintext outbound calls carrying credentials are prohibited (docs/04-network-design.md Section 16)

AWS-managed replication paths (RDS primary→standby, Redis primary→replica) are encrypted by the respective service planes and are outside operator configuration.

### 9.3 Certificate Management

All public TLS certificates are ACM-managed with DNS validation via the Route 53 hosted zone, enabling automatic renewal with no operational action. The CloudFront certificate is provisioned in us-east-1 (a CloudFront requirement, noted in docs/04-network-design.md Section 13); the ALB certificate is provisioned in the deployment region — which is also us-east-1 in v1, but the Terraform declares them as distinct resources so a future multi-region deployment does not conflate them. Certificate expiry without renewal is structurally impossible while the DNS validation records exist; the records are Terraform-managed and their removal would surface in drift detection (NFR-019).

---

## 10. Supply Chain Security

The container supply chain has five enforcement points between source code and a running task:

1. **Dependency scanning (pipeline Stage 3).** Application dependencies are scanned during lint/test; a Critical-severity known vulnerability fails the pipeline before an image is built (SEC-017).
2. **Trivy image scan (pipeline Stage 5).** The built image is scanned for OS and language-runtime CVEs. Critical and High findings fail the pipeline; the report is archived as an artifact regardless of outcome (FR-026, SEC-016). Position before ECR push is deliberate: no vulnerable image ever enters the registry.
3. **ECR tag immutability (Stage 6).** Images are tagged with the commit SHA; the tag cannot be overwritten (FR-027). The task definition's image reference is therefore content-stable: redeploying a task definition revision always runs the same bytes.
4. **ECR native scanning (continuous).** ECR scan-on-push plus periodic rescans detect CVEs published *after* an image was pushed — the gap Trivy's point-in-time gate cannot cover. Findings surface through the observability stack; the response is a rebuild through the pipeline, which re-runs the Trivy gate against updated vulnerability data.
5. **Pull-path integrity.** ECS pulls images exclusively over the ECR API/DKR VPC endpoints (docs/04-network-design.md Section 10); image data never transits the public internet, eliminating the interception surface on the pull path.

**Terraform supply chain:** provider versions are pinned with explicit version constraints and the dependency lock file is committed. Third-party Terraform providers are not used in v1 (docs/03-system-architecture.md Section 14), which reduces the provider supply chain to the HashiCorp AWS provider alone. Third-party GitHub Actions used in workflows are pinned to full commit SHAs, not mutable version tags — the same immutability principle applied to ECR tags, applied to the pipeline's own dependencies.

**Base image policy:** application images build from minimal official base images (distroless or slim variants preferred). Rationale: every package not present is a CVE class that can never gate the pipeline. Base image updates flow through the normal pipeline and are subject to the same Trivy gate.

---

## 11. Detective Controls

Preventive controls stop known-bad actions; detective controls make every action — allowed or blocked — observable. CloudWalker provisions four account-level detective services (COMP-001 through COMP-004) plus the platform-level logging described in docs/03-system-architecture.md Section 11.

| Control | Input | Detects | Output Path |
|---|---|---|---|
| CloudTrail (multi-region, log file validation enabled) | All AWS API activity | Unauthorized API calls, break-glass usage, change attribution | S3 audit bucket (SSE-KMS, ≥1 year retention per COMP-005) |
| AWS Config | Resource configuration changes | Drift from declared posture: unencrypted stores, public access, missing tags, permissive SGs, non-compliant route tables | Config compliance dashboard; noncompliance → SNS |
| GuardDuty | CloudTrail, VPC Flow Logs, DNS query logs | Credential exfiltration, C2 communication, anomalous API patterns, known-bad IP contact | Findings → Security Hub; high-severity → SNS critical path |
| Security Hub | GuardDuty, Config, ECR scan findings | Aggregated posture vs AWS Foundational Security Best Practices | Single-pane posture review; release gate input (Definition of Done item 3) |
| VPC Flow Logs | All ENI traffic | Rejected connection attempts, unexpected flows, exfiltration volume anomalies | CloudWatch Logs (30-day retention); GuardDuty input |
| WAF logs + ALB access logs | Edge and origin request records | Attack patterns, rule tuning data, forensic timelines | S3 (90-day retention per OPS-003); Athena queries (FR-040) |

**Coverage rule:** every trust boundary in Section 4 maps to at least one detective control. TB-1/TB-2: WAF and ALB logs. TB-3/TB-4: Flow Logs. TB-5: CloudTrail plus drift detection. There is no boundary crossing in the architecture that leaves no record.

**Release gating:** the Definition of Done (docs/02-requirements.md Section 11) requires zero open Critical findings in IAM Access Analyzer, Security Hub, and GuardDuty at release time. Detective controls are therefore not passive telemetry — they gate v1 completion.

---

## 12. Incident Response Model

CloudWalker v1.0 defines a lightweight incident response model appropriate to a small team without a dedicated SOC (docs/03-system-architecture.md Section 14, Operational Constraints). The model defines severity, containment actions, and the forensic toolchain; it does not replicate a full enterprise IR framework.

### 12.1 Severity Classification

| Severity | Definition | Examples | Notification Path |
|---|---|---|---|
| SEV-1 | Confirmed compromise or active attack with data exposure risk | GuardDuty credential exfiltration finding; confirmed RCE; audit control tampering | PagerDuty (critical SNS topic, OPS-010) |
| SEV-2 | Suspicious activity requiring immediate investigation; no confirmed compromise | Anomalous GuardDuty finding; sustained WAF block spike from novel pattern; unexplained drift in security-relevant resources | PagerDuty |
| SEV-3 | Policy violation or control degradation without active threat | Rotation failure past one cycle; Config noncompliance finding; failed Trivy gate on a base image update | Slack (warning SNS topic) |

### 12.2 Containment Actions (Pre-Authorized)

The following containment actions are pre-authorized for on-call execution during SEV-1 without further approval, because each is reversible through the normal pipeline:

- **Rotate any secret immediately** via Secrets Manager (out-of-cycle rotation is always safe by the design of Section 8.4).
- **Force a new ECS deployment** to replace all running tasks (destroys in-container persistence; T4 containment).
- **Set the WAF to block a specific IP set or pattern** via a custom rule, applied through an expedited pipeline run.
- **Revoke pipeline access** by disabling the GitHub environment, severing TB-5 while investigation proceeds.

Containment actions that mutate infrastructure state outside the pipeline follow the break-glass procedure (NFR-021) and are reconciled through Terraform afterward.

### 12.3 Forensic Toolchain

The investigation workflow, consistent with docs/03-system-architecture.md Section 11 (Operational Workflow):

1. **Timeline:** Athena over ALB access logs and WAF logs — what requests, from where, when.
2. **Attribution:** CloudTrail — which principal performed which API calls; correlation to pipeline runs and commits (COMP-006).
3. **Network:** VPC Flow Logs — what actually moved between ENIs, including rejected attempts.
4. **Application:** CloudWatch Logs structured application logs; X-Ray traces for request-level reconstruction.
5. **Detection context:** GuardDuty finding details and Security Hub aggregation.

All forensic sources are retained on independent storage with independent access control (audit CMK, Section 9.1), so an attacker with application-tier or even pipeline-tier access cannot destroy the record of their activity — CloudTrail log file validation (SEC-019) makes tampering evident even with bucket write access.

### 12.4 Post-Incident Requirements

Every SEV-1 and SEV-2 incident produces: a timeline reconstruction, a control-gap analysis (which preventive control should have stopped this, which detective control caught it and how fast), and — where a gap is identified — a requirement change proposal against docs/02-requirements.md and an ADR if the fix is architectural. Incidents are the primary feedback loop for evolving the threat model in Section 3.

---

## 13. Security Failure Scenarios

Complementing the availability-oriented failure tables in docs/03-system-architecture.md Section 12 and docs/04-network-design.md Section 18, this table analyzes failures of the security controls themselves.

| Control Failure | Exposure Created | Compensating Controls | Detection |
|---|---|---|---|
| Origin header secret leaked | Direct-to-ALB requests possible from CloudFront-relayed paths only | Prefix list still restricts source to CloudFront ranges; WAF still inspects relayed traffic | ALB access logs show non-distribution traffic patterns; 30-day rotation bounds window |
| ALB SG rule accidentally widened | Direct internet SYN reaches ALB | Listener header rule still 403s requests without the secret | Config rule flags SG change; drift detection (NFR-019); CloudTrail attribution |
| WAF rule group disabled or misconfigured | Unfiltered L7 traffic reaches origin | Prefix list, header validation, and app-layer input validation remain | Config/Security Hub finding; WAF metric discontinuity |
| DB security group misconfigured (0.0.0.0/0) | None from outside the VPC | Private DB route table has no external route (docs/04-network-design.md Section 7.4); DB NACLs restrict to app subnet CIDRs | Config `vpc-sg-open-only-to-authorized-ports`; Security Hub |
| Task role over-permissioned | Application compromise gains excess AWS API scope | Permissions boundary caps maximum effective permissions | IAM Access Analyzer unused-access findings (SEC-021); review gate |
| OIDC trust policy widened | Other repos/branches could assume the pipeline role | Permissions boundary on the role; production approval gate on the GitHub environment | CloudTrail `sts:AssumeRoleWithWebIdentity` records show unexpected `sub` claims |
| Secrets rotation Lambda failure | Credential lifetime exceeds 30-day target | Current credentials remain valid; no exposure increase unless already compromised | Rotation failure alarm → SNS (Section 8.3) |
| CloudTrail tampering attempt | Audit blind spot | Log file validation detects modification (SEC-019); audit CMK policy denies decryption to platform roles; permissions boundary denies trail modification | Security Hub CloudTrail-enabled check; CloudTrail's own record of the attempt |
| Trivy gate bypassed (pipeline modification) | Unscanned image could reach ECR | Branch protection requires review of workflow changes (NFR-022); ECR native scanning provides post-push detection | ECR scan findings; pipeline change visible in PR review and git history |

The recurring pattern: every single-control failure leaves at least one preventive layer intact and at least one detective layer that surfaces the failure. This is the operational meaning of the Defense in Depth goal in Section 2.

---

## 14. Security Constraints

**Single account (v1).** Dev, staging, and production share one AWS account, separated by Terraform workspaces and naming (docs/04-network-design.md Section 23). The security consequence: IAM misconfiguration is the cross-environment risk surface, since no network path exists between environments. Per-environment accounts via AWS Organizations are the v2 remediation.

**No FQDN egress filtering (v1).** NAT Gateway egress is IP-level only; a compromised task can reach any internet endpoint on 443. Flow Logs and GuardDuty provide detection but not prevention. AWS Network Firewall is the documented v2 control (docs/04-network-design.md Section 22).

**Shield Standard only.** L3/L4 DDoS mitigation is AWS Shield Standard (automatic). Shield Advanced (cost: ~$3,000/month) is not justified at v1 scale; WAF rate-based rules are the available L7 volumetric control if needed.

**No mTLS between services.** With a single application service, there is no service-to-service traffic in v1. Intra-VPC traffic authentication is by security group identity; encryption is per Section 9.2. Service mesh evaluation is deferred (docs/01-vision.md Section 6).

**Public repository.** The repository is open source; Terraform code, pipeline definitions, and this documentation are public (docs/03-system-architecture.md Section 14). The security model must not depend on secrecy of the architecture — and does not: every control documented here remains effective with full knowledge of the design. Secrets, account IDs, and environment values are excluded from the repository structurally (`.tfvars` untracked, GitHub environment secrets, Secrets Manager).

**Compliance posture, not certification.** CloudTrail, Config, GuardDuty, and Security Hub are necessary preconditions for SOC2/PCI-DSS/HIPAA but are not sufficient. Regulated adopters must layer additional controls (docs/03-system-architecture.md Section 14).

---

## 15. Future Enhancements

Sequencing and release targets for these items are governed by docs/10-roadmap.md.

- **AWS Network Firewall** for FQDN-based egress allowlisting, closing the T4 exfiltration gap (docs/04-network-design.md Section 22).
- **Per-environment AWS accounts** under AWS Organizations, converting the single-account IAM risk surface into account-boundary isolation.
- **Service mesh (AWS App Mesh) with mTLS**, evaluated when a second service establishes inter-service communication patterns (docs/01-vision.md Section 6).
- **Image signing and verification** (Sigstore/cosign or AWS Signer) adding cryptographic provenance on top of ECR tag immutability, with deploy-time signature enforcement.
- **DNSSEC** on the Route 53 hosted zone, closing the unauthenticated-DNS note in docs/04-network-design.md Section 14 Hop 1.
- **Advanced security posture expansion** — GuardDuty additional protection plans (runtime monitoring, malware protection), Security Hub custom standards, and automated remediation via Config remediation actions — extending the v1 baseline enablement of these services (COMP-003, COMP-004) per the Architecture Diagram's v2.0+ roadmap entry.
- **WAF rate-based rules and bot control**, tuned from Athena analysis of v1 production traffic (FR-040 workflow).

---

## 16. Security Summary

CloudWalker's security model is structural. The platform's security properties — private-by-default compute, non-bypassable ingress inspection, credential-free CI/CD, bounded secret lifetimes, immutable deployment artifacts, tamper-evident audit — are consequences of the declared infrastructure, not of operational vigilance. The threat model (Section 3) maps six attack classes to layered controls; the trust boundary analysis (Section 4) confirms every boundary crossing is both enforced and observed; the failure analysis (Section 13) confirms no single control failure produces exposure without detection.

The deliberate v1 gaps — FQDN egress filtering, per-environment accounts, mTLS, image signing — are documented with their compensating controls and their remediation path. None is a silent omission; each is a scoped decision traceable to docs/01-vision.md Section 6 and carried forward in docs/10-roadmap.md.

The next document, docs/06-infrastructure-design.md, specifies how this security model — along with the network design in docs/04-network-design.md — is realized in Terraform: module boundaries, state management, environment strategy, and the provisioning order that brings these controls into existence.

---

| Version | Date | Author | Summary |
|---|---|---|---|
| 1.0.0 | 2026-07-21 | CloudWalker Core Team | Initial security model specification |

---

*This document is authoritative for the CloudWalker threat model, trust boundaries, and security control ownership. Changes to any security control require an update to this document and a corresponding Architecture Decision Record before implementation begins. Discrepancies between this document and the Terraform implementation are treated as implementation defects.*
