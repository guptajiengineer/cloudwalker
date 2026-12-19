# CloudWalker: Vision and Architecture Overview

**Document:** docs/01-vision.md
**Version:** 1.0.0
**Status:** Active
**Owner:** CloudWalker Core Team
**Last Updated:** 2026-07-01

---

## Table of Contents

1. [Purpose of This Document](#1-purpose-of-this-document)
2. [Why CloudWalker Exists](#2-why-cloudwalker-exists)
3. [Project Goals](#3-project-goals)
4. [Design Philosophy](#4-design-philosophy)
5. [Scope (v1.0)](#5-scope-v10)
6. [Out of Scope (v1.0)](#6-out-of-scope-v10)
7. [Guiding Engineering Principles](#7-guiding-engineering-principles)
8. [Architecture Summary](#8-architecture-summary)
9. [Version History](#9-version-history)

---

## 1. Purpose of This Document

This document defines the engineering vision, design philosophy, project scope, and guiding principles for CloudWalker. It serves as the authoritative reference for architectural decisions and project boundaries. All contributors should read this document before engaging with any implementation detail. All architectural decisions that conflict with or extend what is written here must be resolved through an explicit Architecture Decision Record before implementation begins.

---

## 2. Why CloudWalker Exists

Deploying containerized applications to AWS in a secure, observable, and reproducible manner requires coordinating a large number of services, policies, and configurations. Most teams approaching this problem fall into one of three patterns:

**Manual console configuration.** Resources are created through the AWS console without version control, producing environments that are inconsistent across stages, difficult to audit, and impossible to reproduce. Operational incidents in these environments are hard to diagnose because there is no canonical definition of what the infrastructure is supposed to look like.

**Third party managed platforms.** Platforms such as Heroku, Render, or Railway abstract infrastructure concerns at the cost of visibility, control, and cost efficiency. Teams that grow beyond the defaults of these platforms typically face expensive migrations with no transferable infrastructure knowledge.

**Internal platform engineering from scratch.** Building a production ready internal platform requires significant upfront investment, ongoing maintenance ownership, and deep AWS expertise that many teams do not have at early stages.

CloudWalker addresses the space between manual click operations and a fully custom internal platform. It provides an opinionated, open source, Infrastructure as Code baseline for running containerized workloads on AWS. The platform makes deliberate decisions about networking topology, deployment strategy, secret management, observability, and security posture so that teams can focus on application logic rather than infrastructure primitives.

CloudWalker is not a service. It is a well-documented, forkable reference implementation that teams own and operate directly.

---

## 3. Project Goals

**G1. Provision a production ready AWS environment with zero manual steps.**
Every resource, configuration, and policy is declared in Terraform. After initial credentials and variable configuration, `terraform apply` produces a fully operational environment.

**G2. Automate the full application delivery lifecycle.**
From code commit through image build, security scanning, infrastructure provisioning, deployment, health validation, rollback, and notification. No step in the pipeline requires a human action except the explicit manual approval gate before `terraform apply` in production.

**G3. Enforce security by default at every layer.**
Network segmentation, identity federation, secret rotation, encryption at rest and in transit, and Web Application Firewall rules are active from the first deployment. Security is not a configuration option that can be disabled.

**G4. Provide meaningful observability without custom wiring.**
Logs, metrics, alarms, distributed tracing, and dashboards are provisioned as part of the platform. An operator joining the team on day one should be able to answer operational questions without writing instrumentation code.

**G5. Support zero downtime deployments with automatic rollback.**
The deployment mechanism uses ECS rolling updates with a circuit breaker that reverts to the previous task definition if the new version fails health checks. Infrastructure rollback is supported via a documented runbook when Terraform changes cause failures.

**G6. Remain auditable and fully reproducible.**
Any environment can be destroyed and recreated from source with identical configuration. There is no configuration that exists only in a running environment.

**G7. Expose clear extension points.**
Modules are independently usable. Teams can adopt networking, compute, or observability modules in isolation without taking the full platform. The platform grows with the team rather than requiring full adoption upfront.

---

## 4. Design Philosophy

### 4.1 Infrastructure as Code First

No AWS resource in CloudWalker is created manually. Every resource, including network configurations, security group rules, IAM policies, ECS task definitions, secret references, and monitoring alarms, is declared in Terraform and committed to version control.

The AWS console is treated as a read-only diagnostic interface for operators. Changes made directly in the console without corresponding Terraform state updates are treated as state drift and resolved as incidents, not as valid configuration paths.

Terraform state is stored remotely in an S3 bucket with versioning enabled. State locking is enforced via DynamoDB to prevent concurrent apply operations from producing corrupted state. Each environment (dev, staging, production) has an isolated state file in a separate Terraform workspace.

### 4.2 Production Readiness as a Baseline

CloudWalker does not offer a simplified or reduced mode that skips production concerns. High availability, Multi AZ deployment, secret management, health checks, and rollback capability are present from the first deployment, not added later when things break.

This is a deliberate tradeoff. The initial setup complexity is higher than a single AZ, manually configured environment. The benefit is that operational behavior is predictable from day one and the gap between staging and production environments is minimal.

### 4.3 Security by Default

Security controls are structural, not optional:

- All compute (ECS Fargate tasks) runs in private application subnets with no direct internet exposure
- All ingress routes through CloudFront, WAF with managed rule groups, and the Application Load Balancer in that order
- The ALB security group accepts traffic only from the CloudFront managed prefix list and validates a WAF custom header secret to block direct ALB access attempts
- No long lived AWS credentials exist anywhere in the system. GitHub Actions authenticates via OIDC federation and assumes a scoped IAM role for each pipeline run
- All secrets are stored in AWS Secrets Manager. RDS credentials rotate on a 30 day cycle using native RDS rotation. API keys and application secrets rotate via dedicated Lambda rotation functions
- Encryption at rest is enforced via KMS. Encryption in transit requires TLS 1.2 minimum
- IAM roles follow least privilege. ECS task execution roles and task roles are separate entities with distinct permission scopes. Permissions boundaries are applied to all ECS roles
- Security group rules are port specific and source specific. No security group allows inbound traffic from 0.0.0.0/0 except the ALB on ports 80 and 443 from the CloudFront prefix list

### 4.4 Observability as a First Class Concern

A system that cannot be observed cannot be operated reliably. CloudWalker ships observability as a core platform component, not as an optional add-on.

The platform provisions CloudWatch log groups per service with defined retention policies, metric filters on structured log output, CloudWatch alarms connected to SNS for alerting, X-Ray distributed tracing across service boundaries, ALB access logs stored in S3, and Athena for querying access logs. Alarms integrate with Slack, Email, and PagerDuty via SNS subscriptions.

Operators should be able to answer two questions without writing custom tooling: "what is the system doing right now" and "what happened at a specific time in the past."

### 4.5 Maintainability Over Abstraction

CloudWalker favors explicit, readable Terraform over clever abstractions. A module should be understandable by an engineer who did not write it and who has not read any other part of the codebase.

Variable names are descriptive. Output names match what they represent. Comments explain why a decision was made, not what the code does. This is especially important for security group rules, IAM condition blocks, and routing decisions where the reasoning is not obvious from the syntax alone.

### 4.6 Modularity and Composability

The platform is organized into discrete Terraform modules: networking, compute, data, security, observability, and CI/CD. Each module exposes well defined input variables and outputs. Modules do not reach into each other's state directly.

This structure allows teams to adopt individual modules without taking the entire platform. It also allows modules to be replaced independently when requirements change. For example, replacing the ECS compute module with an EKS module in v2 should not require changes to the networking or observability modules.

### 4.7 Scalability by Design

Stateless compute scales horizontally. ECS Fargate tasks are distributed across two Availability Zones and scale out via target tracking autoscaling policies keyed on CPU and memory utilization. The application layer does not require vertical scaling of individual tasks to handle increased load.

Stateful components are deployed with redundancy. RDS PostgreSQL uses Multi AZ with automatic failover managed by AWS (approximately 60 second RTO). ElastiCache Redis runs with a primary in AZ A and a replica in AZ B. Autoscaling policies define minimum, maximum, and desired task counts explicitly.

---

## 5. Scope (v1.0)

The following capabilities are in scope for the v1.0 release.

| Area | Implementation |
|---|---|
| Cloud Provider | AWS, us-east-1, single region |
| Infrastructure as Code | Terraform HCL, remote state on S3, state locking on DynamoDB, per-environment workspaces |
| Networking | VPC 10.0.0.0/16, public and private subnets across two Availability Zones, NAT Gateway per AZ, Internet Gateway, route tables per subnet tier |
| Container Orchestration | ECS Fargate, target tracking autoscaling (CPU and memory), tasks spanning two AZs |
| Ingress | Application Load Balancer (internet facing, public subnets), CloudFront CDN, AWS WAF with managed rule groups and custom header secret |
| DNS | Amazon Route 53 |
| TLS | ACM managed certificates, TLS 1.2 minimum enforcement |
| Container Registry | Amazon ECR, image scanning via Trivy in pipeline, ECR native scanning, lifecycle policy, tag immutability |
| Relational Database | RDS PostgreSQL, Multi AZ, automated backups, point in time recovery, storage encryption via KMS |
| Caching | ElastiCache Redis, primary in AZ A, replica in AZ B, encryption in transit and at rest |
| Secrets | AWS Secrets Manager, RDS native rotation (30 day cycle), Lambda rotation for API keys and application secrets (30 day cycle) |
| IAM | GitHub OIDC federation (no long lived keys), ECS task execution role, ECS task role (separate), least privilege policies, permissions boundaries |
| CI/CD Pipeline | GitHub Actions, 12 steps: <!-- FIXED: cell said "11 steps" but lists 12 items; §8, FR-024, and the diagram all define twelve stages --> code commit, checkout, lint and unit test, Docker build, Trivy image scan, push to ECR, Terraform plan, Terraform apply, post apply validation, ECS rolling update, health check, SNS notification |
| Post-Apply Validation | ALB target group health, ECS service stable check, security group rule assertions, VPC endpoint reachability, Secrets Manager access check, RDS connectivity check |
| Database Migrations | Zero downtime Expand and Contract pattern: expand schema with additive changes, deploy new application version, migrate data via backfill, contract and remove old columns, verify and cleanup |
| Rollback | ECS automatic rollback via circuit breaker on health check failure, Infrastructure manual rollback runbook for Terraform level failures (stop pipeline, revert via Git and Terraform apply, validate infra state) |
| Observability | CloudWatch logs (per service log groups with retention), metrics, alarms, dashboards, SNS notifications, X-Ray distributed tracing, ALB access logs to S3, Athena for log analysis |
| VPC Endpoints | S3 Gateway endpoint, PrivateLink interface endpoints for ECR API, ECR DKR, Secrets Manager, CloudWatch Logs, SSM, SSM Messages, KMS, STS |
| Cost Optimization | VPC endpoints (eliminates NAT charges for AWS service traffic), ECS autoscaling (min/max/desired), ECR lifecycle policies, CloudWatch log retention policies, right-sizing |
| Compliance Controls | AWS CloudTrail (audit logs), AWS Config (configuration compliance), GuardDuty (threat detection), Security Hub (compliance posture) |
| Environments | Dev (non prod), Staging (pre prod), Production, with separate Terraform workspaces and isolated state files |
| Backup and DR | RDS automated backups with retention policy, daily snapshots, cross-region S3 copy (optional), S3 versioning for logs and artifacts |
| Security Baseline | KMS encryption at rest, TLS in transit, NACLs at subnet boundaries, security groups at resource level, WAF at ingress |

---

## 6. Out of Scope (v1.0)

The following are explicitly not addressed in v1.0. Items in this list were considered and deliberately deferred, not overlooked.

| Item | Rationale |
|---|---|
| Multi Region Active / Active | Adds significant architectural and operational complexity. Requires Route 53 latency or failover routing, data replication strategy, and conflict resolution at the application layer. Targeted for v2. |
| Kubernetes via EKS | ECS Fargate satisfies container orchestration requirements at substantially lower operational overhead for the current scope. EKS is noted as optional in the v2 roadmap. |
| Service Mesh (AWS App Mesh) | Not required for the current service count. Service to service mTLS and advanced traffic management will be evaluated in v2 when inter-service communication patterns are established. |
| Blue / Green Deployments via CodeDeploy | ECS rolling update with circuit breaker satisfies rollback requirements for v1.0. CodeDeploy blue / green with a separate target group and configurable traffic shift is scheduled for v2. |
| Centralized Logging with OpenSearch | CloudWatch satisfies observability requirements for v1.0. OpenSearch adds cost and operational overhead that is deferred until log volume justifies it. |
| Global DynamoDB Tables | No multi region write requirement exists in v1.0 scope. |
| Advanced ML / AI Services | Outside the platform's core responsibility. |
| Cross-Account Deployment | Single account architecture for v1.0. AWS Organizations with separate accounts per environment is a v2 consideration. |

---

## 7. Guiding Engineering Principles

These principles govern all architectural and implementation decisions. When two valid approaches are in conflict, these principles serve as the tiebreaker.

### P1: Reproducibility

Any environment must be fully reproducible from source code and a set of input variables. If reproducing an environment requires a manual step, that step must be eliminated or documented as a known gap with a tracking issue opened against it. An environment that cannot be recreated from scratch is a liability.

### P2: Least Privilege

Every IAM entity is granted only the permissions required for its specific function. Permission boundaries are applied to all ECS roles. No wildcard resource permissions (`*`) are used without explicit justification documented in a code comment at the point of declaration.

### P3: Fail Explicitly

The CI/CD pipeline fails loudly and early. A failed Terraform plan, a failed Trivy scan finding above the configured severity threshold, a failed post-apply validation check, or a failed health check must halt the pipeline and trigger an SNS notification. Silent failures are a design defect, not a minor issue.

### P4: No Manual Infrastructure Changes

Infrastructure changes must travel through the Terraform pipeline. Direct console edits that create drift between actual AWS state and Terraform state are treated as incidents. The pipeline includes drift detection as part of the Terraform plan output.

### P5: Observability Before Optimization

No component ships without defined log output, metrics, and at least one alarm. Performance optimization work is deferred until there is observable data to justify the specific optimization being considered.

### P6: Document the Why

Code comments and module documentation explain the reasoning behind a decision, not what the code does. This is especially critical for security group rules, IAM condition blocks, routing configurations, and any place where the logic is not immediately obvious to an engineer reading the file for the first time.

### P7: Explicit Tradeoffs

Architectural tradeoffs are documented at the point of decision. Single region vs Multi region, rolling vs blue/green, NAT Gateway vs VPC endpoint, cost vs redundancy. "We chose X over Y because Z" is required for any significant design decision. Undocumented tradeoffs become technical debt that is difficult to revisit because the original context is lost.

### P8: Extension Over Modification

When a team needs behavior that the platform does not provide, the preference is to extend via module inputs or a new module rather than modifying core platform modules in place. Modifications to core modules must be reviewed against downstream effects on all consumers of that module.

---

## 8. Architecture Summary

The following is a high-level description of the v1.0 architecture. Each component area is covered in detail in subsequent documents.

### Traffic Path (Ingress)

End users resolve application DNS via Route 53. Traffic is routed through CloudFront for CDN caching and edge delivery. AWS WAF with managed rule groups inspects requests at the CloudFront distribution level. Requests that pass WAF rules are forwarded over HTTPS to the Application Load Balancer in public subnets A1 and B1. The ALB distributes traffic to ECS Fargate tasks in private application subnets A2 and B2.

The ALB security group accepts inbound traffic on ports 80 and 443 only from the CloudFront managed prefix list (`com.amazonaws.global.cloudfront.origin-facing`). An additional WAF custom header secret is required on all requests, blocking any attempt to reach the ALB directly via its DNS name, bypassing CloudFront and WAF.

### Compute

ECS Fargate runs the application as a single service spanning private application subnets A2 and B2. Tasks scale horizontally via target tracking autoscaling. Each task assumes two IAM roles with distinct scopes: a task execution role (used by the ECS agent to pull images from ECR, fetch secrets from Secrets Manager, and write logs to CloudWatch Logs) and a task role (used by the application code for its specific AWS API access requirements). Secrets are fetched from Secrets Manager at task startup and are never stored in image layers or task definition environment variable blocks.

### Data Tier

Amazon RDS PostgreSQL Primary runs in Private DB Subnet A3. AWS manages synchronous replication to a standby instance in Private DB Subnet B3 with automatic failover at approximately 60 second RTO. Teams do not manage the standby directly. ElastiCache Redis Primary runs in Private DB Subnet A4 with a replica in Private DB Subnet B4. All data tier security groups allow inbound connections exclusively from the ECS Task security group on the relevant port (5432 for PostgreSQL, 6379 for Redis).

### Outbound Traffic

Private subnets route outbound internet traffic to the NAT Gateway in their local Availability Zone (NAT Gateway A for AZ A subnets, NAT Gateway B for AZ B subnets). This AZ local routing ensures that an AZ failure does not affect outbound connectivity for resources in the surviving AZ. AWS service traffic (ECR, Secrets Manager, CloudWatch Logs, SSM, KMS, STS, S3) routes through VPC endpoints and PrivateLink, bypassing NAT Gateway entirely and eliminating the associated data processing charge.

### CI/CD Pipeline

GitHub Actions executes an ordered pipeline:

1. Code Commit (push to GitHub)
2. Checkout Code
3. Lint and Unit Test
4. Docker Build
5. Trivy Image Scan
6. Push Image to ECR
7. Terraform Plan
8. Terraform Apply (with manual approval gate for production)
9. Post Apply Validation (ALB target group health, ECS service stable, security group assertions, VPC endpoint reachability, Secrets Manager access, RDS connectivity)
10. Deploy / Update ECS Service (rolling update with circuit breaker)
11. Health Check (validate application health endpoint)
12. SNS Notification (success or failure)

On ECS health check failure, the circuit breaker automatically rolls back to the previous task definition. On Terraform Apply failure, a documented manual runbook governs infrastructure state recovery.

### Database Migrations

Application schema changes follow the Expand and Contract pattern to support zero downtime deployments during ECS rolling updates:

1. Expand: deploy additive schema changes (new columns, new tables) that are compatible with both old and new application code
2. Deploy new application version alongside old version during rolling update
3. Migrate data (backfill new columns, transform data) as a background step
4. Contract: remove old schema elements once the new version is fully deployed and stable
5. Verify and clean up

### Observability Stack

CloudWatch aggregates structured application logs, ECS task logs, and VPC flow logs into per-service log groups with defined retention policies. Metric filters produce CloudWatch metrics from structured log output. Alarms are defined on key metrics (ECS task failure rate, ALB 5xx error rate, RDS CPU, Redis replication lag) and connect to SNS, which distributes alerts to Slack, Email, and PagerDuty. X-Ray provides distributed tracing across service call boundaries. ALB access logs are stored in S3 and queryable via Athena for forensic analysis and WAF rule tuning.

---

## 9. Version History

| Version | Date | Author | Summary |
|---|---|---|---|
| 1.0.0 | 2026-07-01 | CloudWalker Core Team | Initial architecture vision document |

---

*This document is a living artifact. Significant architectural changes require an update to this document and a corresponding Architecture Decision Record before implementation begins. Do not implement changes that contradict this document without first revising it through the standard review process.*
