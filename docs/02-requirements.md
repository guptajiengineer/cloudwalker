# CloudWalker Requirements Specification

Project: CloudWalker
Document: docs/02-requirements.md
Version: 1.0.0
Status: Active
Owner: CloudWalker Core Team
Last Updated: 2026-07-06

---

## Table of Contents
<!-- FIXED: Table of Contents was missing; document standard requires one -->

1. [Purpose](#1-purpose)
2. [Requirement Classification](#2-requirement-classification)
3. [Functional Requirements](#3-functional-requirements)
4. [Non-Functional Requirements](#4-non-functional-requirements)
5. [Security Requirements](#5-security-requirements)
6. [Operational Requirements](#6-operational-requirements)
7. [Networking Requirements](#7-networking-requirements)
8. [Observability Requirements](#8-observability-requirements)
9. [Disaster Recovery Requirements](#9-disaster-recovery-requirements)
10. [Cost Optimization Requirements](#10-cost-optimization-requirements)
11. [Compliance Requirements](#11-compliance-requirements)
12. [Requirement Traceability](#12-requirement-traceability)
13. [Definition of Done](#13-definition-of-done)

---

## 1. Purpose

This document defines the complete set of functional and non-functional requirements that the CloudWalker implementation must satisfy. It serves as the binding engineering contract between the approved Vision Document (docs/01-vision.md), the approved Architecture Diagram, and the Terraform/CI-CD implementation that follows.

Every unit of implementation — every Terraform module, every CI/CD pipeline stage, every IAM policy, every monitoring configuration — must trace back to a documented requirement in this specification. Implementation that cannot be traced to a requirement ID is out of scope for v1 and must not be merged. Requirements that are not implemented must be explicitly tracked as open items in Section 12 (Requirement Traceability). <!-- FIXED: section renumbered after OBS/COST requirement sections were added -->

This document is the source of truth for "done." Section 13 (Definition of Done) governs release readiness. <!-- FIXED: section renumbered -->

---

## 2. Requirement Classification

| Prefix | Category |
|---|---|
| FR | Functional Requirement |
| NFR | Non-Functional Requirement |
| SEC | Security Requirement |
| OPS | Operational Requirement |
| NET | Networking Requirement |
| OBS | Observability Requirement |
| DR | Disaster Recovery Requirement |
| COST | Cost Optimization Requirement |
| COMP | Compliance Requirement |

Each requirement is assigned a Priority of Critical, High, Medium, or Low. Critical and High requirements are mandatory for v1 completion per Section 13. <!-- FIXED: section renumbered -->

---

## 3. Functional Requirements

### FR-001
**Title:** Infrastructure as Code Provisioning
**Description:** All AWS infrastructure defined in the Architecture Diagram shall be provisioned exclusively through Terraform. No infrastructure component in scope shall be created or modified through the AWS Console.
**Priority:** Critical
**Verification:** Terraform plan/apply run against a clean AWS account produces the full architecture with zero manual steps.
**Dependencies:** None
**Acceptance Criteria:** `terraform apply` on a clean account provisions VPC, subnets, ECS, RDS, ElastiCache, ALB, CloudFront, WAF, and IAM roles with zero console intervention.

### FR-002
**Title:** VPC Provisioning
**Description:** Terraform must provision a single VPC with CIDR block 10.0.0.0/16 in the us-east-1 region.
**Priority:** Critical
**Verification:** `terraform plan` output shows one `aws_vpc` resource with the specified CIDR.
**Dependencies:** FR-001
**Acceptance Criteria:** VPC exists with CIDR 10.0.0.0/16 and DNS support/hostnames enabled.

### FR-003
**Title:** Public Subnet Provisioning
**Description:** Terraform must provision two public subnets (10.0.1.0/24, 10.0.2.0/24) across two Availability Zones.
**Priority:** Critical
**Verification:** `aws ec2 describe-subnets` returns two public subnets in distinct AZs.
**Dependencies:** FR-002
**Acceptance Criteria:** Both subnets auto-assign public IPs and route to the Internet Gateway.

### FR-004
**Title:** Private Application Subnet Provisioning
**Description:** Terraform must provision two private application subnets (10.0.10.0/24, 10.0.20.0/24) across two Availability Zones for ECS Fargate task placement.
**Priority:** Critical
**Verification:** Subnets exist and have no route to the Internet Gateway.
**Dependencies:** FR-002
**Acceptance Criteria:** ECS tasks scheduled in these subnets have no public IP and route outbound only via NAT Gateway.

### FR-005
**Title:** Private Database Subnet Provisioning
**Description:** Terraform must provision four private database subnets (10.0.100.0/24, 10.0.110.0/24, 10.0.120.0/24, 10.0.130.0/24) for RDS and ElastiCache across two AZs.
**Priority:** Critical
**Verification:** DB Subnet Group and ElastiCache Subnet Group reference these subnets exclusively.
**Dependencies:** FR-002
**Acceptance Criteria:** No route table associated with these subnets contains a 0.0.0.0/0 route to an Internet Gateway or NAT Gateway.

### FR-006
**Title:** Internet Gateway Provisioning
**Description:** Terraform must provision and attach one Internet Gateway to the VPC.
**Priority:** Critical
**Verification:** `aws ec2 describe-internet-gateways` shows attachment state "available."
**Dependencies:** FR-002
**Acceptance Criteria:** Public route tables contain a 0.0.0.0/0 route targeting the IGW.

### FR-007
**Title:** NAT Gateway per Availability Zone
**Description:** Terraform must provision one NAT Gateway per Availability Zone (NAT Gateway A, NAT Gateway B), each with its own Elastic IP, placed in the corresponding public subnet.
**Priority:** High
**Verification:** Two NAT Gateways exist, one per AZ, each in "available" state.
**Dependencies:** FR-003
**Acceptance Criteria:** Private App Subnet A routes 0.0.0.0/0 to NAT Gateway A; Private App Subnet B routes 0.0.0.0/0 to NAT Gateway B.

### FR-008
**Title:** Route Table Configuration
**Description:** Terraform must provision distinct route tables for public subnets, private app subnets, and private DB subnets as shown in the architecture diagram, with correct per-AZ NAT targets.
**Priority:** Critical
**Verification:** Route table associations match subnet-to-table mapping in the diagram.
**Dependencies:** FR-006, FR-007
**Acceptance Criteria:** No cross-AZ NAT dependency exists (AZ-A subnets never route through AZ-B's NAT Gateway).

### FR-009
**Title:** Security Group Provisioning
**Description:** Terraform must provision least-privilege Security Groups for ALB, ECS tasks, RDS, and ElastiCache, permitting only required protocol/port/source combinations.
**Priority:** Critical
**Verification:** Security group rule audit shows no 0.0.0.0/0 ingress on RDS, ElastiCache, or ECS task security groups.
**Dependencies:** FR-002
**Acceptance Criteria:** RDS SG allows ingress only from ECS task SG on port 5432; ElastiCache SG allows ingress only from ECS task SG on port 6379.

### FR-010
**Title:** VPC Endpoint Provisioning
**Description:** Terraform must provision a Gateway Endpoint for S3 and Interface Endpoints for ECR API, ECR DKR, Secrets Manager, CloudWatch Logs, SSM, SSM Messages, KMS, and STS. <!-- FIXED: STS endpoint is in scope per docs/01-vision.md Section 5 (source of truth); was omitted here -->
**Priority:** High
**Verification:** `aws ec2 describe-vpc-endpoints` lists all nine endpoints in "available" state. <!-- FIXED: count updated for STS -->
**Dependencies:** FR-002, FR-004
**Acceptance Criteria:** ECS tasks can pull images and read secrets without traversing the NAT Gateway, verified via VPC Flow Logs.

### FR-011
**Title:** Application Load Balancer Provisioning
**Description:** Terraform must provision an internet-facing Application Load Balancer spanning both public subnets, forwarding to ECS Fargate target groups.
**Priority:** Critical
**Verification:** ALB state is "active" with listeners on port 443 (and 80 redirecting to 443).
**Dependencies:** FR-003, FR-015
**Acceptance Criteria:** ALB target group health checks report healthy targets within 60 seconds of task start.

### FR-012
**Title:** CloudFront Distribution Provisioning
**Description:** Terraform must provision a CloudFront distribution with the ALB as origin, enforcing HTTPS and injecting a custom origin verification header.
**Priority:** High
**Verification:** CloudFront distribution status is "Deployed"; origin request includes custom header.
**Dependencies:** FR-011
**Acceptance Criteria:** Direct requests to the ALB without the custom header are rejected (see SEC-010).

### FR-013
**Title:** Route53 DNS Provisioning
**Description:** Terraform must provision Route53 hosted zone records routing the application domain to the CloudFront distribution.
**Priority:** Medium
**Verification:** DNS resolution of the configured domain returns a CloudFront alias target.
**Dependencies:** FR-012
**Acceptance Criteria:** `dig` against the domain returns a CNAME/ALIAS record pointing to the CloudFront distribution.

### FR-014
**Title:** AWS WAF Provisioning
**Description:** Terraform must provision an AWS WAF Web ACL with AWS Managed Rule Groups and custom rules, associated with the CloudFront distribution.
**Priority:** Critical
**Verification:** Web ACL is associated with the CloudFront distribution; managed rule groups are enabled.
**Dependencies:** FR-012
**Acceptance Criteria:** Known malicious request patterns (SQLi, XSS test payloads) are blocked and logged.

### FR-015
**Title:** ECS Fargate Service Provisioning
**Description:** Terraform must provision an ECS Cluster and Fargate Service spanning both private app subnets across two AZs.
**Priority:** Critical
**Verification:** ECS service `desiredCount` tasks reach `RUNNING` state across both AZs.
**Dependencies:** FR-004, FR-009
**Acceptance Criteria:** Service maintains minimum task count with tasks distributed across both AZs under normal operation.

### FR-016
**Title:** ECS Auto Scaling
**Description:** Terraform must configure ECS Service Auto Scaling using Application Auto Scaling with target-tracking policies (CPU and/or memory).
**Priority:** High
**Verification:** Load test triggers scale-out; scale-in occurs after load subsides.
**Dependencies:** FR-015
**Acceptance Criteria:** Task count increases within 5 minutes of sustained CPU utilization exceeding target threshold.

### FR-017
**Title:** RDS PostgreSQL Provisioning
**Description:** Terraform must provision an RDS PostgreSQL instance in Multi-AZ configuration across the private DB subnets, encrypted at rest.
**Priority:** Critical
**Verification:** RDS instance status is "available" with `MultiAZ: true` and `StorageEncrypted: true`.
**Dependencies:** FR-005, FR-009
**Acceptance Criteria:** Forced failover test (`reboot --force-failover`) completes with application reconnect within the defined RTO (see NFR-016).

### FR-018
**Title:** ElastiCache Redis Provisioning
**Description:** Terraform must provision an ElastiCache Redis replication group with a primary and at least one replica across AZs.
**Priority:** High
**Verification:** Replication group status is "available" with primary and replica in distinct AZs.
**Dependencies:** FR-005, FR-009
**Acceptance Criteria:** Primary node failure triggers automatic failover to replica within the defined RTO.

### FR-019
**Title:** Secrets Manager Integration
**Description:** Terraform must provision AWS Secrets Manager secrets for database credentials, API keys, and application secrets, injected into ECS tasks at runtime.
**Priority:** Critical
**Verification:** ECS task definition references secrets via `secrets` block, not plaintext environment variables.
**Dependencies:** FR-015
**Acceptance Criteria:** No credential appears in plaintext in Terraform state, task definition, or container logs.

### FR-020
**Title:** GitHub OIDC Federation
**Description:** Terraform must provision an IAM OIDC Identity Provider trusting GitHub Actions, with a federated IAM role scoped to the CloudWalker repository.
**Priority:** Critical
**Verification:** GitHub Actions workflow assumes the role via `aws-actions/configure-aws-credentials` using OIDC, with no stored AWS access keys.
**Dependencies:** None
**Acceptance Criteria:** Repository secrets contain no `AWS_ACCESS_KEY_ID` or `AWS_SECRET_ACCESS_KEY`.

### FR-021
**Title:** Terraform Remote State
**Description:** Terraform state must be stored remotely rather than locally.
**Priority:** Critical
**Verification:** `terraform show` against the configured backend returns current state.
**Dependencies:** FR-022
**Acceptance Criteria:** No `terraform.tfstate` file is committed to version control.

### FR-022
**Title:** S3 Backend Provisioning
**Description:** Terraform must provision an S3 bucket for remote state storage with versioning and encryption enabled.
**Priority:** Critical
**Verification:** S3 bucket has `Versioning: Enabled` and default SSE-KMS encryption.
**Dependencies:** None
**Acceptance Criteria:** Accidental `terraform destroy` of state-consuming resources can be recovered via a prior S3 object version.

### FR-023
**Title:** DynamoDB State Lock
**Description:** Terraform must provision a DynamoDB table for state locking to prevent concurrent apply operations.
**Priority:** High
**Verification:** Concurrent `terraform apply` invocations result in a lock-acquisition failure for the second process.
**Dependencies:** FR-022
**Acceptance Criteria:** Table has a partition key `LockID`; lock item is created/removed automatically during apply.

### FR-024
**Title:** CI/CD Pipeline Definition
**Description:** A GitHub Actions pipeline must implement all twelve stages defined in the Architecture Diagram, from Code Commit through Notify.
**Priority:** Critical
**Verification:** Pipeline run completes all stages sequentially on a merge to main.
**Dependencies:** FR-020
**Acceptance Criteria:** Pipeline YAML defines all twelve stages with correct ordering and conditional gates.

### FR-025
**Title:** Docker Image Build
**Description:** The pipeline must build a container image from the application Dockerfile on every commit to the release branch.
**Priority:** Critical
**Verification:** Build stage produces an image artifact tagged with the commit SHA.
**Dependencies:** FR-024
**Acceptance Criteria:** Image build fails the pipeline if the Dockerfile fails to build.

### FR-026
**Title:** Trivy Vulnerability Scanning
**Description:** The pipeline must scan the built container image using Trivy and fail the build on Critical or High severity findings.
**Priority:** Critical
**Verification:** Injecting a known-vulnerable base image causes the pipeline to fail at the scan stage.
**Dependencies:** FR-025
**Acceptance Criteria:** Scan report is archived as a pipeline artifact regardless of pass/fail outcome.

### FR-027
**Title:** Push Image to ECR
**Description:** The pipeline must push the scanned, passing container image to Amazon ECR with immutable tags.
**Priority:** Critical
**Verification:** ECR repository shows the new image digest tagged with commit SHA.
**Dependencies:** FR-026
**Acceptance Criteria:** ECR repository has `imageTagMutability: IMMUTABLE`; duplicate tag push is rejected.

### FR-028
**Title:** Terraform Plan Stage
**Description:** The pipeline must run `terraform plan` and post the plan output for review prior to apply.
**Priority:** Critical
**Verification:** Pipeline run shows a plan artifact/log preceding the apply stage.
**Dependencies:** FR-021
**Acceptance Criteria:** Apply stage is blocked if the plan stage fails or produces an error.

### FR-029
**Title:** Terraform Apply Stage
**Description:** The pipeline must run `terraform apply` using the reviewed plan, applying infrastructure changes only after successful CI stages.
**Priority:** Critical
**Verification:** Apply stage consumes the exact plan artifact produced by FR-028 (no re-plan at apply time).
**Dependencies:** FR-028
**Acceptance Criteria:** `terraform apply <planfile>` is used, not a bare `terraform apply`.

### FR-030
**Title:** Post-Apply Infrastructure Validation
**Description:** The pipeline must validate ALB target group health, ECS service stability, security group rules, VPC endpoint reachability, secrets accessibility, and RDS connectivity after every apply.
**Priority:** Critical
**Verification:** Validation stage produces a pass/fail result for each listed check.
**Dependencies:** FR-029
**Acceptance Criteria:** Any single failed check halts the pipeline before the deploy stage and triggers SNS notification (FR-037).

### FR-031
**Title:** Rolling Deployment to ECS
**Description:** The pipeline must deploy new task definitions to ECS using a rolling update strategy with minimum healthy percent and maximum percent configured to avoid downtime.
**Priority:** Critical
**Verification:** During deployment, ALB continues serving traffic with zero 5xx spike attributable to the deployment.
**Dependencies:** FR-015, FR-030
**Acceptance Criteria:** `minimumHealthyPercent >= 100` and `maximumPercent <= 200` configured on the ECS service.

### FR-032
**Title:** Deployment Health Checks
**Description:** ECS deployments must use ALB target group health checks and ECS container health checks to determine deployment success.
**Priority:** Critical
**Verification:** A deliberately failing health check endpoint causes the deployment to be marked unhealthy.
**Dependencies:** FR-011, FR-031
**Acceptance Criteria:** Unhealthy task is deregistered from the target group within the configured health check interval.

### FR-033
**Title:** Automatic ECS Rollback
**Description:** The ECS Deployment Circuit Breaker must automatically roll back to the previous stable task definition when health checks fail during deployment.
**Priority:** Critical
**Verification:** A deployment with a broken image triggers automatic rollback without manual intervention.
**Dependencies:** FR-032
**Acceptance Criteria:** `deploymentCircuitBreaker.enable = true` and `rollback = true` on the ECS service.

### FR-034
**Title:** Manual Infrastructure Rollback Procedure
**Description:** A documented, repeatable manual rollback procedure must exist for Terraform apply failures that cannot be resolved by ECS-level rollback.
**Priority:** High
**Verification:** Runbook exists in `docs/runbooks/infra-rollback.md` and has been executed successfully in a drill.
**Dependencies:** FR-029
**Acceptance Criteria:** Runbook restores infrastructure to the last known-good Terraform state within the defined RTO (DR-006).

### FR-035
**Title:** CloudWatch Logging
**Description:** All ECS tasks must ship application logs to CloudWatch Logs via the `awslogs` driver.
**Priority:** Critical
**Verification:** CloudWatch Logs group contains log streams for each running task.
**Dependencies:** FR-015
**Acceptance Criteria:** Log group retention policy is explicitly set (see NFR-025).

### FR-036
**Title:** CloudWatch Alarms
**Description:** CloudWatch Alarms must be provisioned for ECS CPU/memory utilization, ALB 5xx rate, ALB target health, and RDS CPU/storage/connections.
**Priority:** High
**Verification:** Alarm list includes all specified metrics with defined thresholds.
**Dependencies:** FR-035
**Acceptance Criteria:** Triggering a threshold breach (e.g., synthetic load) transitions the alarm to `ALARM` state.

### FR-037
**Title:** SNS Notification
**Description:** CloudWatch Alarms and pipeline validation failures must publish to an SNS topic with subscribed notification endpoints.
**Priority:** High
**Verification:** Alarm state transition produces an SNS notification delivered to the subscribed endpoint.
**Dependencies:** FR-036
**Acceptance Criteria:** End-to-end test message is received within 60 seconds of publish.

### FR-038
**Title:** X-Ray Distributed Tracing
**Description:** ECS tasks must run the X-Ray daemon sidecar or use the X-Ray SDK to emit distributed traces for application requests.
**Priority:** Medium
**Verification:** X-Ray service map displays the ALB-to-ECS-to-RDS/ElastiCache trace path.
**Dependencies:** FR-015
**Acceptance Criteria:** A sampled request produces a complete trace segment set with no missing subsegments.

### FR-039
**Title:** ALB Access Logging
**Description:** ALB access logs must be delivered to a dedicated S3 bucket.
**Priority:** Medium
**Verification:** S3 bucket receives access log objects at the configured interval.
**Dependencies:** FR-011
**Acceptance Criteria:** Log delivery bucket policy restricts write access to the ALB log delivery service principal only.

### FR-040
**Title:** Athena Log Analysis
**Description:** An Athena table must be defined over the ALB access log S3 bucket to enable ad hoc querying.
**Priority:** Low
**Verification:** Sample Athena query against the table returns parsed log rows.
**Dependencies:** FR-039
**Acceptance Criteria:** Table schema matches the ALB access log format without parsing errors.

### FR-041
**Title:** Database Migration Strategy
**Description:** Schema changes must follow a documented expand/contract migration strategy to support zero-downtime deployments.
**Priority:** High
**Verification:** Migration runbook documents the five-step expand/contract process referenced in the architecture diagram.
**Dependencies:** FR-017
**Acceptance Criteria:** A sample additive migration (new nullable column) is deployed with zero application downtime.

### FR-042
**Title:** Expand/Contract Migration Execution
**Description:** The migration process must execute in the order: expand (additive changes), deploy new application version, migrate/backfill data, contract (remove old columns), verify and clean up.
**Priority:** High
**Verification:** Migration pipeline enforces this ordering and blocks contract-phase execution until the new application version is confirmed stable.
**Dependencies:** FR-041
**Acceptance Criteria:** Contract-phase script cannot execute unless a "new version stable" flag has been set by a prior stage.

### FR-043
**Title:** ECR Image Lifecycle Policy
**Description:** ECR repositories must have a lifecycle policy that expires untagged images and limits retained tagged image count.
**Priority:** Medium
**Verification:** Lifecycle policy JSON is attached to the repository and evaluated on schedule.
**Dependencies:** FR-027
**Acceptance Criteria:** Untagged images older than the configured threshold are automatically deleted.

### FR-044
**Title:** AWS Backup Integration
**Description:** AWS Backup must be configured to take scheduled backups of RDS per the defined retention policy.
**Priority:** High
**Verification:** Backup plan shows completed backup jobs on schedule.
**Dependencies:** FR-017
**Acceptance Criteria:** A restore-from-backup drill produces a usable RDS instance within the defined RTO.

### FR-045
**Title:** S3 Versioning for Access Log and Artifact Buckets
**Description:** All S3 buckets storing logs, artifacts, or Terraform state must have versioning enabled.
**Priority:** Medium
**Verification:** `aws s3api get-bucket-versioning` returns `Enabled` for all in-scope buckets.
**Dependencies:** FR-022, FR-039
**Acceptance Criteria:** Overwriting an object preserves the prior version, retrievable via version ID.

### FR-046
**Title:** IAM Role Separation for ECS
**Description:** ECS Task Execution Role and Task Role must be provisioned as distinct IAM roles with distinct permission scopes.
**Priority:** Critical
**Verification:** IAM policy review confirms Execution Role is limited to image pull/secrets retrieval/log writing, and Task Role is limited to application-specific resource access.
**Dependencies:** FR-015
**Acceptance Criteria:** Task Role has zero permissions related to ECR, Secrets Manager retrieval for other services' secrets, or CloudWatch Logs group creation.

---

## 4. Non-Functional Requirements

### NFR-001
**Title:** Availability
**Description:** The production environment shall maintain a minimum of 99.9% monthly uptime for the ALB/ECS/RDS request path.
**Priority:** High
**Verification:** CloudWatch composite alarm / uptime monitor over a 30-day window.
**Acceptance Criteria:** Measured downtime does not exceed 43 minutes per 30-day period.

### NFR-002
**Title:** Scalability
**Description:** ECS Fargate service shall scale from minimum to maximum configured task count without manual intervention under load.
**Priority:** High
**Verification:** Load test drives CPU utilization above target threshold.
**Acceptance Criteria:** Additional tasks reach `RUNNING` and `HEALTHY` state within 5 minutes of threshold breach.

### NFR-003
**Title:** Maintainability
**Description:** Terraform modules shall be organized by logical component (network, compute, database, security, CI/CD) to allow isolated changes.
**Priority:** Medium
**Verification:** Module directory structure review.
**Acceptance Criteria:** A change to one module does not require modification of unrelated modules to apply successfully.

### NFR-004
**Title:** Modularity
**Description:** All Terraform resources shall be defined within reusable modules accepting input variables, not hardcoded values.
**Priority:** Medium
**Verification:** `grep` audit for hardcoded ARNs, CIDRs, or account IDs in module source.
**Acceptance Criteria:** Zero hardcoded environment-specific values found outside `.tfvars` files.

### NFR-005
**Title:** Performance
**Description:** ALB shall route requests to healthy ECS targets with p95 added latency under 50ms.
**Priority:** Medium
**Verification:** ALB target response time CloudWatch metric.
**Acceptance Criteria:** p95 `TargetResponseTime` overhead attributable to ALB routing is below 50ms.

### NFR-006
**Title:** Reliability
**Description:** The ECS service shall self-heal by replacing unhealthy tasks without manual intervention.
**Priority:** High
**Verification:** Manually kill a task process; observe ECS scheduler behavior.
**Acceptance Criteria:** Replacement task reaches `RUNNING`/`HEALTHY` within the configured health check grace period.

### NFR-007
**Title:** Portability
**Description:** Terraform configuration shall use variables for region, environment name, and account ID to support deployment to a new AWS account with configuration changes only.
**Priority:** Medium
**Verification:** Deploy to a secondary sandbox AWS account using only variable file changes.
**Acceptance Criteria:** No source code changes required to redeploy the full stack to a new account.

### NFR-008
**Title:** Recoverability
**Description:** The platform shall support restoration of RDS data and Terraform-managed infrastructure to a known-good state following failure.
**Priority:** Critical
**Verification:** Restore drill per DR-002 and FR-034.
**Acceptance Criteria:** Full restore completes within the RTO defined in NFR-016.

### NFR-009
**Title:** Reproducibility
**Description:** Running `terraform apply` against identical input variables shall produce an identical infrastructure state with zero drift.
**Priority:** High
**Verification:** `terraform plan` after apply shows zero pending changes.
**Acceptance Criteria:** Plan output shows "No changes" on a re-run with unchanged inputs.

### NFR-010
**Title:** Idempotency
**Description:** Repeated execution of `terraform apply` and CI/CD pipeline stages shall not produce duplicate resources or side effects.
**Priority:** Critical
**Verification:** Run apply twice in succession; run pipeline twice against the same commit.
**Acceptance Criteria:** Second run produces zero new resources and zero duplicate deployments.

### NFR-011
**Title:** Documentation
**Description:** Every Terraform module shall include a README describing inputs, outputs, and purpose.
**Priority:** Medium
**Verification:** Documentation completeness audit.
**Acceptance Criteria:** 100% of modules contain a README with an inputs/outputs table.

### NFR-012
**Title:** Code Quality
**Description:** All Terraform code shall pass `terraform validate` and a linter (`tflint`) with zero errors.
**Priority:** High
**Verification:** CI stage runs `terraform validate` and `tflint`.
**Acceptance Criteria:** Pipeline fails on any validate or lint error.

### NFR-013
**Title:** Terraform Standards
**Description:** All Terraform code shall follow consistent formatting enforced by `terraform fmt -check`.
**Priority:** Medium
**Verification:** CI stage runs `terraform fmt -check`.
**Acceptance Criteria:** Pipeline fails if any file is not `fmt`-compliant.

### NFR-014
**Title:** Deployment Time
**Description:** A standard application deployment (image build through ECS rollout) shall complete within 15 minutes under nominal conditions.
**Priority:** Medium
**Verification:** Pipeline run duration measurement across 10 sample deployments.
**Acceptance Criteria:** p90 pipeline duration from commit to healthy deployment is under 15 minutes.

### NFR-015
**Title:** Recovery Time Objective (RTO) — Application
**Description:** Following an ECS-level failure, the application shall automatically recover to a healthy serving state within 5 minutes.
**Priority:** High
**Verification:** Chaos test: terminate all running tasks simultaneously.
**Acceptance Criteria:** Healthy tasks are serving traffic again within 5 minutes.

### NFR-016
**Title:** Recovery Time Objective (RTO) — Database
**Description:** Following an RDS failover or restore event, the database shall return to a serving state within 10 minutes.
**Priority:** Critical
**Verification:** Forced Multi-AZ failover test.
**Acceptance Criteria:** Application successfully reconnects to RDS within 10 minutes of failover initiation.

### NFR-017
**Title:** Maximum Downtime — Deployment
**Description:** Application deployments shall introduce zero downtime as measured by ALB 5xx error rate.
**Priority:** Critical
**Verification:** Monitor ALB 5xx metric during 10 consecutive deployments.
**Acceptance Criteria:** No deployment-attributable 5xx spike exceeds baseline error rate by more than 0.1%.

### NFR-018
**Title:** Maximum Deployment Duration
**Description:** A single CI/CD pipeline run shall not exceed 30 minutes end-to-end under nominal conditions.
**Priority:** Medium
**Verification:** Pipeline run duration logging.
**Acceptance Criteria:** p99 pipeline duration is under 30 minutes.

### NFR-019
**Title:** Infrastructure Drift Detection
**Description:** A scheduled job shall run `terraform plan` against production and alert on detected drift.
**Priority:** High
**Verification:** Manual console change followed by scheduled drift check execution.
**Acceptance Criteria:** Drift check detects the manual change and triggers an SNS notification within one scheduled cycle.

### NFR-020
**Title:** Least Privilege (Infrastructure-Wide)
**Description:** All IAM roles, security groups, and NACLs shall grant only the minimum access required for function.
**Priority:** Critical
**Verification:** IAM Access Analyzer and security group audit.
**Acceptance Criteria:** Zero findings of unused or overly broad permissions in Access Analyzer report.

### NFR-021
**Title:** No Manual Console Changes
**Description:** Production infrastructure shall not be modified via the AWS Console outside of documented break-glass emergency procedures.
**Priority:** Critical
**Verification:** CloudTrail audit correlated with drift detection (NFR-019).
**Acceptance Criteria:** Any console-originated change is flagged by drift detection and requires reconciliation via Terraform.

### NFR-022
**Title:** Version Control
**Description:** All Terraform code, CI/CD pipeline definitions, and application source code shall be stored in version control with a documented branching strategy.
**Priority:** Critical
**Verification:** Repository structure and branch protection rule review.
**Acceptance Criteria:** Main branch requires pull request review and passing CI checks before merge.

### NFR-023
**Title:** Cost Awareness
**Description:** Terraform modules shall support toggling of non-essential high-availability components (second NAT Gateway, RDS Multi-AZ, ElastiCache replica) via variables to support lower-cost environments.
**Priority:** Medium
**Verification:** Deploy with cost-optimized variable set; confirm reduced resource count.
**Acceptance Criteria:** Setting `enable_multi_az = false` and `nat_gateway_count = 1` produces a valid, functioning stack.

### NFR-024
**Title:** Naming Conventions
**Description:** All AWS resources shall follow the naming convention `cloudwalker-<environment>-<component>-<qualifier>`.
**Priority:** Low
**Verification:** Resource name audit via AWS Config or tagging report.
**Acceptance Criteria:** 100% of provisioned resources conform to the naming pattern.

### NFR-025
**Title:** Tagging Standards
**Description:** All resources shall be tagged with `Project`, `Environment`, `ManagedBy`, and `Owner` tags.
**Priority:** Medium
**Verification:** AWS Config tagging compliance rule.
**Acceptance Criteria:** Zero untagged or partially tagged resources in the compliance report.

### NFR-026
**Title:** Log Retention Definition
**Description:** CloudWatch Log Groups shall have an explicit retention period; the default "Never Expire" setting is prohibited.
**Priority:** Medium
**Verification:** `aws logs describe-log-groups` retention field audit.
**Acceptance Criteria:** 100% of log groups have `retentionInDays` explicitly set.

### NFR-027
**Title:** Configuration Consistency Across Environments
**Description:** Terraform modules shall use the same source across environments (dev/staging/prod), differing only by variable values.
**Priority:** Medium
**Verification:** Diff module source between environment directories.
**Acceptance Criteria:** Zero source-level differences between environment module invocations.

---

## 5. Security Requirements

### SEC-001
**Title:** No Long-Lived AWS Credentials
**Description:** No IAM user access keys shall be used for CI/CD or application authentication.
**Priority:** Critical
**Verification:** IAM Credential Report audit.
**Acceptance Criteria:** Zero active access keys exist for CI/CD-related IAM principals.

### SEC-002
**Title:** OIDC-Only Authentication for CI/CD
**Description:** GitHub Actions shall authenticate to AWS exclusively via OIDC federation.
**Priority:** Critical
**Verification:** Workflow file review; IAM trust policy review.
**Acceptance Criteria:** IAM role trust policy restricts `sub` claim to the specific repository and branch/environment.

### SEC-003
**Title:** ECS Task Execution Role / Task Role Separation
**Description:** ECS Task Execution Role and Task Role shall be distinct IAM roles as defined in FR-046.
**Priority:** Critical
**Verification:** IAM policy diff between the two roles.
**Acceptance Criteria:** No permission overlaps beyond what is functionally required by both roles.

### SEC-004
**Title:** Secrets Rotation
**Description:** RDS credentials shall use native automatic rotation; API keys and application secrets shall use custom rotation where supported.
**Priority:** High
**Verification:** Secrets Manager rotation configuration review.
**Acceptance Criteria:** RDS secret shows a configured rotation schedule (e.g., 30 days) with successful rotation history.

### SEC-005
**Title:** TLS Enforcement
**Description:** All traffic between clients and CloudFront, and between CloudFront and ALB, shall use TLS 1.2 or higher.
**Priority:** Critical
**Verification:** SSL Labs or equivalent scan against the public endpoint.
**Acceptance Criteria:** TLS 1.0 and 1.1 are disabled; scan reports minimum TLS 1.2 support.

### SEC-006
**Title:** Encryption at Rest via KMS
**Description:** RDS storage, ElastiCache (where supported), S3 buckets, and Secrets Manager secrets shall be encrypted using KMS-managed keys.
**Priority:** Critical
**Verification:** Resource-level encryption configuration audit.
**Acceptance Criteria:** 100% of in-scope data stores show `Encrypted: true` with a customer-managed or AWS-managed KMS key.

### SEC-007
**Title:** Least Privilege IAM Policies
**Description:** All IAM policies shall be scoped to specific resource ARNs and actions; wildcard (`*`) resource/action combinations are prohibited except where AWS mandates them.
**Priority:** Critical
**Verification:** IAM Access Analyzer policy review.
**Acceptance Criteria:** Zero policies combine `"Action": "*"` with `"Resource": "*"`.

### SEC-008
**Title:** Mandatory CloudFront
**Description:** All public application traffic shall be routed through CloudFront; direct ALB access from the public internet shall be prohibited.
**Priority:** Critical
**Verification:** Attempt direct HTTP request to the ALB DNS name from a public client.
**Acceptance Criteria:** Direct ALB requests without the CloudFront custom header return HTTP 403.

### SEC-009
**Title:** Mandatory AWS WAF
**Description:** AWS WAF shall be attached to the CloudFront distribution with managed and custom rule groups active, per FR-014.
**Priority:** Critical
**Verification:** WAF association and rule group status check.
**Acceptance Criteria:** WAF is in `Active` association state with at least one managed rule group enabled in blocking mode.

### SEC-010
**Title:** ALB Restricted to CloudFront Managed Prefix List
**Description:** The ALB security group shall permit inbound HTTP/HTTPS only from the AWS-managed CloudFront origin-facing prefix list.
**Priority:** Critical
**Verification:** Security group rule inspection.
**Acceptance Criteria:** ALB security group ingress rule references `com.amazonaws.global.cloudfront.origin-facing` prefix list, not `0.0.0.0/0`.

### SEC-011
**Title:** WAF Custom Header Validation
**Description:** The ALB shall reject requests that do not include a CloudFront-injected secret custom header, enforced via a listener rule.
**Priority:** Critical
**Verification:** Send request directly to ALB without the header.
**Acceptance Criteria:** Request without the correct header value is rejected with HTTP 403 by the ALB listener rule.

### SEC-012
**Title:** No Publicly Accessible Database
**Description:** RDS and ElastiCache instances shall not be publicly accessible and shall reside exclusively in private DB subnets.
**Priority:** Critical
**Verification:** `PubliclyAccessible` attribute check; subnet group review.
**Acceptance Criteria:** `PubliclyAccessible: false` on RDS; ElastiCache has no public endpoint.

### SEC-013
**Title:** Private Subnet Isolation
**Description:** ECS tasks and database resources shall run exclusively in private subnets with no direct route to an Internet Gateway.
**Priority:** Critical
**Verification:** Route table review for private subnets.
**Acceptance Criteria:** Zero private subnet route tables contain an IGW target.

### SEC-014
**Title:** Security Group Least Privilege
**Description:** Security groups shall permit traffic only from specific source security groups or CIDRs, never `0.0.0.0/0`, except where the resource is intentionally internet-facing (ALB).
**Priority:** Critical
**Verification:** Security group audit.
**Acceptance Criteria:** Only the ALB security group contains a `0.0.0.0/0` ingress rule, and only on ports 80/443.

### SEC-015
**Title:** Network ACLs
**Description:** NACLs shall be applied at the subnet level as a secondary defense layer, denying traffic not explicitly required.
**Priority:** Medium
**Verification:** NACL rule review per subnet tier.
**Acceptance Criteria:** DB subnet NACLs deny inbound traffic from public subnet CIDRs on all ports except the database port from app subnets.

### SEC-016
**Title:** Container Image Scanning
**Description:** All container images shall be scanned for vulnerabilities using Trivy prior to being pushed to ECR, per FR-026.
**Priority:** Critical
**Verification:** Pipeline log review confirming scan execution on every build.
**Acceptance Criteria:** Zero images with unresolved Critical-severity CVEs exist in the production ECR repository.

### SEC-017
**Title:** Dependency Scanning
**Description:** Application dependencies shall be scanned for known vulnerabilities as part of the CI pipeline lint/test stage.
**Priority:** High
**Verification:** Pipeline stage log confirming dependency scan execution and results artifact.
**Acceptance Criteria:** Pipeline fails when a dependency with a Critical-severity known vulnerability is introduced.

### SEC-018
**Title:** IAM Permission Boundaries
**Description:** IAM roles created by Terraform for application/CI use shall have a permission boundary policy limiting maximum grantable permissions.
**Priority:** High
**Verification:** IAM role configuration review for attached `PermissionsBoundary`.
**Acceptance Criteria:** All CI/CD and application IAM roles have a permission boundary attached.

### SEC-019
**Title:** Audit Logging
**Description:** All AWS API activity shall be logged via CloudTrail with log file validation enabled.
**Priority:** Critical
**Verification:** CloudTrail trail configuration review.
**Acceptance Criteria:** Trail is multi-region, logs to a dedicated S3 bucket, and has `LogFileValidationEnabled: true`.

### SEC-020
**Title:** Secrets Never in Source Control or Logs
**Description:** No secret value shall appear in Terraform source, CI/CD logs, or application logs.
**Priority:** Critical
**Verification:** Repository secret-scanning tool and log-sampling audit.
**Acceptance Criteria:** Zero secret-pattern matches found across repository history and sampled log output.

### SEC-021
**Title:** ECS Task Role Scoped to Application Resources Only
**Description:** The ECS Task Role shall grant access only to the specific Secrets Manager secrets, S3 prefixes, and other resources the application requires, identified by ARN.
**Priority:** Critical
**Verification:** IAM policy resource ARN review against actual application resource usage.
**Acceptance Criteria:** Zero unused resource grants identified in IAM Access Analyzer unused-access findings.

---

## 6. Operational Requirements

### OPS-001
**Title:** CloudWatch Dashboards
**Description:** A CloudWatch dashboard shall be provisioned displaying ECS, ALB, RDS, and ElastiCache key metrics in a single view.
**Priority:** Medium
**Verification:** Dashboard exists and renders all four component metric groups.
**Acceptance Criteria:** Dashboard is provisioned via Terraform, not manually created.

### OPS-002
**Title:** CloudWatch Alarm Coverage
**Description:** Alarms shall exist for all metrics listed in FR-036, each with a defined threshold and evaluation period.
**Priority:** High
**Verification:** Alarm inventory cross-checked against FR-036 metric list.
**Acceptance Criteria:** 100% of listed metrics have a corresponding alarm resource.

### OPS-003
**Title:** Log Retention Policy
**Description:** Log retention periods shall be defined per log group based on data classification (application: 30 days, access logs: 90 days, audit: 1 year minimum).
**Priority:** Medium
**Verification:** Retention setting audit per log group category.
**Acceptance Criteria:** Each log group category matches its defined retention period exactly.

### OPS-004
**Title:** SNS Notification Delivery
**Description:** Operational alerts shall be delivered via SNS to at least one subscribed channel (email, Slack, or PagerDuty integration).
**Priority:** High
**Verification:** Test alarm triggers a received notification.
**Acceptance Criteria:** Notification is received by the subscribed endpoint within 60 seconds.

### OPS-005
**Title:** Automatic ECS Rollback Operation
**Description:** ECS deployment circuit breaker rollback (FR-033) shall operate without requiring on-call intervention.
**Priority:** Critical
**Verification:** Simulated bad deployment; observe automatic rollback without manual action.
**Acceptance Criteria:** Service returns to previous stable task definition within 10 minutes with zero manual steps.

### OPS-006
**Title:** Terraform Validation Gate
**Description:** Every pipeline run shall execute `terraform validate`, `terraform fmt -check`, and `tflint` before any plan or apply stage.
**Priority:** Critical
**Verification:** Pipeline stage ordering review.
**Acceptance Criteria:** Plan/apply stages are unreachable if validation stage fails.

### OPS-007
**Title:** Infrastructure Health Validation
**Description:** Post-apply validation (FR-030) shall run automatically after every `terraform apply` in the pipeline, with no manual trigger required.
**Priority:** Critical
**Verification:** Pipeline execution log review.
**Acceptance Criteria:** Validation stage executes on 100% of apply runs.

### OPS-008
**Title:** Post-Deployment Verification
**Description:** After every ECS deployment, an automated smoke test shall confirm the application responds successfully via the public endpoint.
**Priority:** High
**Verification:** Pipeline log shows smoke test execution and result.
**Acceptance Criteria:** Deployment is marked failed if the smoke test does not receive a successful HTTP response within a defined timeout.

### OPS-009
**Title:** Monitoring Coverage
**Description:** All components in the architecture diagram (network, compute, database, cache, CDN, WAF) shall emit metrics visible in CloudWatch.
**Priority:** High
**Verification:** Metric inventory cross-check against architecture diagram components.
**Acceptance Criteria:** Zero architecture components without at least one corresponding CloudWatch metric namespace in use.

### OPS-010
**Title:** Alerting Escalation
**Description:** Critical alarms shall be distinguished from warning-level alarms via separate SNS topics or severity tagging.
**Priority:** Medium
**Verification:** SNS topic and alarm severity mapping review.
**Acceptance Criteria:** At least two distinct severity-based notification paths exist.

### OPS-011
**Title:** Operational Runbooks
**Description:** Runbooks shall exist for infrastructure rollback, RDS failover, ECS task troubleshooting, and secrets rotation failure.
**Priority:** High
**Verification:** `docs/runbooks/` directory content review.
**Acceptance Criteria:** All four listed runbooks exist and have been reviewed/tested at least once.

---

## 7. Networking Requirements

### NET-001
**Title:** VPC CIDR Allocation
**Description:** The VPC shall use CIDR 10.0.0.0/16, with all subnets allocated as non-overlapping /24 blocks within this range.
**Priority:** Critical
**Verification:** CIDR allocation table review.
**Acceptance Criteria:** No two subnets share overlapping address space.

### NET-002
**Title:** Subnet Tiering
**Description:** Subnets shall be tiered into public, private-app, and private-db categories, each with distinct route tables.
**Priority:** Critical
**Verification:** Subnet-to-route-table mapping review.
**Acceptance Criteria:** Each tier's route table configuration matches the architecture diagram exactly.

### NET-003
**Title:** Route Table Isolation
**Description:** Private-db route tables shall never contain a route to the Internet Gateway or NAT Gateway.
**Priority:** Critical
**Verification:** Route table rule inspection.
**Acceptance Criteria:** Zero IGW/NAT routes present in private-db route tables.

### NET-004
**Title:** Internet Gateway Singularity
**Description:** The VPC shall have exactly one Internet Gateway attached.
**Priority:** Medium
**Verification:** `aws ec2 describe-internet-gateways` count.
**Acceptance Criteria:** Exactly one IGW is attached to the VPC.

### NET-005
**Title:** NAT Gateway AZ Affinity
**Description:** Each private-app subnet shall route outbound traffic exclusively through the NAT Gateway in its own Availability Zone.
**Priority:** High
**Verification:** Route table target review per subnet.
**Acceptance Criteria:** Zero cross-AZ NAT routing exists.

### NET-006
**Title:** VPC Endpoint Coverage
**Description:** VPC endpoints shall cover S3, ECR API, ECR DKR, Secrets Manager, CloudWatch Logs, SSM, SSM Messages, KMS, and STS as defined in FR-010. <!-- FIXED: STS added per docs/01-vision.md Section 5 -->
**Priority:** High
**Verification:** VPC endpoint inventory cross-check.
**Acceptance Criteria:** 100% of listed services have an associated VPC endpoint.

### NET-007
**Title:** Traffic Flow Enforcement
**Description:** All inbound user traffic shall flow User → Route53 → CloudFront → ALB → ECS, with no bypass path available.
**Priority:** Critical
**Verification:** SEC-008 and SEC-011 verification combined.
**Acceptance Criteria:** No alternate ingress path to ECS tasks exists outside this flow.

### NET-008
**Title:** DNS Resolution
**Description:** Route53 shall resolve the application domain to the CloudFront distribution using an alias record.
**Priority:** Medium
**Verification:** DNS query against the domain.
**Acceptance Criteria:** Resolved target matches the CloudFront distribution domain name.

### NET-009
**Title:** CloudFront Origin Configuration
**Description:** CloudFront shall use the ALB as its sole origin and enforce HTTPS-only viewer protocol policy.
**Priority:** Critical
**Verification:** CloudFront distribution configuration review.
**Acceptance Criteria:** `ViewerProtocolPolicy: https-only` (or `redirect-to-https`) is configured.

### NET-010
**Title:** ALB Multi-AZ Placement
**Description:** The ALB shall span both public subnets across both Availability Zones.
**Priority:** Critical
**Verification:** ALB subnet mapping review.
**Acceptance Criteria:** ALB is associated with subnets in both AZ-A and AZ-B.

---

## 8. Disaster Recovery Requirements

### DR-001
**Title:** RDS Automated Backups
**Description:** RDS automated backups shall be enabled with a minimum retention period of 7 days.
**Priority:** Critical
**Verification:** RDS instance backup configuration review.
**Acceptance Criteria:** `BackupRetentionPeriod >= 7`.

### DR-002
**Title:** Point-in-Time Recovery
**Description:** RDS shall support point-in-time recovery within the automated backup retention window.
**Priority:** Critical
**Verification:** Perform a point-in-time restore drill to a timestamp within the retention window.
**Acceptance Criteria:** Restored instance reflects data state at the target timestamp within acceptable margin.

### DR-003
**Title:** S3 Versioning for Critical Buckets
**Description:** S3 buckets storing Terraform state, ALB access logs, and backup artifacts shall have versioning enabled, per FR-045.
**Priority:** High
**Verification:** Bucket versioning status check.
**Acceptance Criteria:** All three bucket categories show `Versioning: Enabled`.

### DR-004
**Title:** Cross-Region Backup (Optional)
**Description:** Cross-region copy of RDS backups may be enabled via a Terraform variable for environments requiring regional DR.
**Priority:** Low
**Verification:** Toggle variable and confirm cross-region backup copy job execution.
**Acceptance Criteria:** When enabled, a backup copy appears in the target region's AWS Backup vault.

### DR-005
**Title:** Restore Procedure Documentation
**Description:** A documented, tested procedure shall exist for restoring RDS from an automated backup or snapshot.
**Priority:** Critical
**Verification:** Runbook execution drill.
**Acceptance Criteria:** Restore drill produces a functioning RDS instance connectable by the application.

### DR-006
**Title:** Manual Infrastructure Recovery Procedure
**Description:** A documented procedure shall exist for recovering from a failed Terraform apply that leaves infrastructure in a partial or inconsistent state, per FR-034.
**Priority:** High
**Verification:** Runbook drill simulating a partial apply failure.
**Acceptance Criteria:** Infrastructure is returned to a consistent, fully-applied state within the defined RTO.

### DR-007
**Title:** ElastiCache Backup
**Description:** ElastiCache Redis shall have automatic snapshot backups enabled with a defined retention period.
**Priority:** Medium
**Verification:** Replication group snapshot configuration review.
**Acceptance Criteria:** `SnapshotRetentionLimit >= 1` day configured.

---

## 9. Compliance Requirements

### COMP-001
**Title:** CloudTrail Enablement
**Description:** CloudTrail shall be enabled account-wide, logging management and data events to a centralized, encrypted S3 bucket.
**Priority:** Critical
**Verification:** CloudTrail configuration and bucket encryption review.
**Acceptance Criteria:** Trail is active, multi-region, and log bucket has SSE-KMS encryption enabled.

### COMP-002
**Title:** AWS Config Enablement
**Description:** AWS Config shall be enabled to continuously record resource configuration state and evaluate compliance rules relevant to this specification (encryption, public access, tagging).
**Priority:** High
**Verification:** AWS Config recorder and rule status review.
**Acceptance Criteria:** Config recorder is active; at least one rule exists per compliance category (encryption, tagging, public access).

### COMP-003
**Title:** GuardDuty Enablement
**Description:** Amazon GuardDuty shall be enabled for continuous threat detection across the account.
**Priority:** High
**Verification:** GuardDuty detector status check.
**Acceptance Criteria:** GuardDuty detector is in `ENABLED` state with findings visible in the console/API.

### COMP-004
**Title:** Security Hub Enablement
**Description:** AWS Security Hub shall be enabled with the AWS Foundational Security Best Practices standard active.
**Priority:** Medium
**Verification:** Security Hub standards subscription check.
**Acceptance Criteria:** Foundational Security Best Practices standard shows status `READY` with findings populated.

### COMP-005
**Title:** Log Retention for Compliance
**Description:** CloudTrail and Config logs shall be retained for a minimum of 1 year to support audit requirements.
**Priority:** High
**Verification:** S3 lifecycle policy review on the CloudTrail/Config log buckets.
**Acceptance Criteria:** Lifecycle policy retains objects for at least 365 days before transition/expiration.

### COMP-006
**Title:** Auditability of Changes
**Description:** Every infrastructure change shall be traceable to a specific commit, pull request, and CI/CD pipeline run.
**Priority:** Critical
**Verification:** Sample infrastructure change traced from CloudTrail event back to originating commit.
**Acceptance Criteria:** 100% of sampled changes are traceable end-to-end.

### COMP-007
**Title:** Traceability to Requirements
**Description:** Every implemented Terraform resource shall map to at least one requirement ID in this document, per Section 10.
**Priority:** Critical
**Verification:** Traceability matrix completeness review.
**Acceptance Criteria:** Zero implemented resources without a corresponding requirement ID.

---

## 10. Requirement Traceability

| Requirement ID | Architecture Component | Terraform Module | Implementation Status | Verification Method |
|---|---|---|---|---|
| FR-002 | VPC | `modules/network` | Not Started | `terraform plan` |
| FR-003 | Public Subnets | `modules/network` | Not Started | `describe-subnets` |
| FR-004 | Private App Subnets | `modules/network` | Not Started | `describe-subnets` |
| FR-005 | Private DB Subnets | `modules/network` | Not Started | `describe-subnets` |
| FR-006 | Internet Gateway | `modules/network` | Not Started | `describe-internet-gateways` |
| FR-007 | NAT Gateway (per AZ) | `modules/network` | Not Started | `describe-nat-gateways` |
| FR-008 | Route Tables | `modules/network` | Not Started | `describe-route-tables` |
| FR-009 | Security Groups | `modules/security` | Not Started | SG rule audit |
| FR-010 | VPC Endpoints | `modules/network` | Not Started | `describe-vpc-endpoints` |
| FR-011 | ALB | `modules/compute` | Not Started | `describe-load-balancers` |
| FR-012 | CloudFront | `modules/cdn` | Not Started | `get-distribution` |
| FR-013 | Route53 | `modules/dns` | Not Started | `dig` |
| FR-014 | AWS WAF | `modules/security` | Not Started | `get-web-acl` |
| FR-015 | ECS Fargate Service | `modules/compute` | Not Started | `describe-services` |
| FR-016 | ECS Auto Scaling | `modules/compute` | Not Started | Load test |
| FR-017 | RDS PostgreSQL | `modules/database` | Not Started | `describe-db-instances` |
| FR-018 | ElastiCache Redis | `modules/database` | Not Started | `describe-replication-groups` |
| FR-019 | Secrets Manager | `modules/security` | Not Started | Task definition review |
| FR-020 | GitHub OIDC | `modules/iam` | Not Started | Workflow run review |
| FR-021–023 | Remote State / Lock | `bootstrap/` | Not Started | `terraform show` |
| FR-024–034 | CI/CD Pipeline | `.github/workflows/` | Not Started | Pipeline run logs |
| FR-035–040 | Observability Stack | `modules/observability` | Not Started | CloudWatch/X-Ray/Athena review |
| FR-041–042 | DB Migration Strategy | `docs/runbooks/` | Not Started | Migration drill |
| FR-043–046 | Supporting Controls | Various | Not Started | Per-requirement checks |
| SEC-001–021 | Security Controls | `modules/security`, `modules/iam` | Not Started | Per-requirement checks |
| OPS-001–011 | Operational Controls | `modules/observability` | Not Started | Per-requirement checks |
| NET-001–010 | Networking Controls | `modules/network` | Not Started | Per-requirement checks |
| DR-001–007 | DR Controls | `modules/database`, AWS Backup | Not Started | Restore drills |
| COMP-001–007 | Compliance Controls | `modules/compliance` | Not Started | Per-requirement checks |

This matrix shall be updated as implementation progresses. "Implementation Status" values: Not Started, In Progress, Implemented, Verified.

---

## 11. Definition of Done

CloudWalker v1 is considered complete only when the following conditions are met:

1. Every requirement in this document classified as **Critical** or **High** priority has an "Implemented" status in the Requirement Traceability matrix (Section 10) and has passed its defined Verification Method.
2. The full CI/CD pipeline (Sections 3, FR-024 through FR-034) executes end-to-end on a clean environment with zero manual steps.
3. All Security Requirements (Section 5) classified as Critical have zero open findings in IAM Access Analyzer, Security Hub, and GuardDuty at time of release.
4. A disaster recovery drill (DR-002, DR-005, DR-006) has been executed successfully within the prior 90 days.
5. The Traceability Matrix (Section 10) contains zero implemented infrastructure resources without a corresponding requirement ID.
6. Medium and Low priority requirements not yet implemented are explicitly logged as known gaps with a remediation timeline; they do not block v1 release but must be tracked.

No release shall be tagged v1.0.0 until all conditions above are satisfied and confirmed by the CloudWalker Core Team.
