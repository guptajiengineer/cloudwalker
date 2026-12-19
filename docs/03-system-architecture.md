# CloudWalker System Architecture

**Project:** CloudWalker
**Document:** docs/03-system-architecture.md
**Version:** 1.0.0
**Status:** Active
**Owner:** CloudWalker Core Team
**Last Updated:** 2026-07-06

---

## Table of Contents

1. [Purpose](#1-purpose)
2. [Architectural Goals](#2-architectural-goals)
3. [High-Level Architecture](#3-high-level-architecture)
4. [Component Architecture](#4-component-architecture)
5. [Runtime Request Flow](#5-runtime-request-flow)
6. [Deployment Flow](#6-deployment-flow)
7. [Network Architecture](#7-network-architecture)
8. [Security Architecture](#8-security-architecture)
9. [High Availability Strategy](#9-high-availability-strategy)
10. [Scalability Strategy](#10-scalability-strategy)
11. [Observability Architecture](#11-observability-architecture)
12. [Failure Scenarios](#12-failure-scenarios)
13. [Design Tradeoffs](#13-design-tradeoffs)
14. [Architectural Constraints](#14-architectural-constraints)
15. [Future Architecture](#15-future-architecture)
16. [Architecture Summary](#16-architecture-summary)

---

## 1. Purpose

This document defines the logical and physical architecture of CloudWalker v1.0. It is the authoritative reference for how the platform's AWS components are structured, why each component exists in its current form, and how components interact under normal operation, failure conditions, and deployment events.

All implementation — every Terraform module, every IAM policy, every CI/CD pipeline stage — must conform to the architecture described here. Deviations from this document require an Architecture Decision Record approved by the CloudWalker Core Team before implementation proceeds. This document does not replace `docs/02-requirements.md` as the source of requirement definitions; it operationalizes those requirements into an implementable architectural design.

This document is sufficient for a qualified cloud engineering team to implement CloudWalker from scratch without reference to any external design artifacts, provided they also hold `docs/01-vision.md` and `docs/02-requirements.md`.

---

## 2. Architectural Goals

### High Availability

CloudWalker targets 99.9% monthly uptime on the ALB/ECS/RDS request path (NFR-001). Every component in the critical path — ALB, ECS tasks, RDS, ElastiCache — is deployed across two Availability Zones. No single instance failure or single AZ outage can produce extended service interruption. This goal drives Multi-AZ placement of all stateful resources, per-AZ NAT Gateways, and ALB distribution across both public subnets.

### Scalability

The compute layer is stateless and horizontally scalable. ECS Fargate tasks scale in and out via Application Auto Scaling target-tracking policies without manual intervention (FR-016, NFR-002). The design deliberately avoids state in the compute layer so that adding task replicas requires no coordination. Database read scaling is addressed via ElastiCache Redis as the caching tier, reducing read pressure on RDS.

### Security

Security is structural, not configurable. Network segmentation enforces compute isolation in private subnets. All ingress is funneled through CloudFront, WAF, and ALB in sequence with no bypass path to ECS tasks (NET-007, SEC-008). IAM roles follow least privilege with task execution and task roles as distinct entities (SEC-003, FR-046). No long-lived credentials exist in the system (SEC-001). Encryption at rest and in transit is enforced across all data stores (SEC-005, SEC-006).

### Observability

The platform ships observability as a core component. CloudWatch Logs, Metrics, Alarms, X-Ray distributed tracing, and ALB access log analysis via Athena are provisioned alongside the application infrastructure (FR-035 through FR-040, OPS-001 through OPS-009). An operator should be able to answer "what is the system doing right now" and "what happened at a specific past timestamp" without writing custom tooling.

### Modularity

Terraform is organized into discrete modules: `modules/network`, `modules/compute`, `modules/database`, `modules/security`, `modules/observability`, `modules/dns`, `modules/cdn`, `modules/iam`, and `bootstrap/`. Each module exposes well-defined inputs and outputs. Modules do not access each other's state directly; cross-module dependencies flow through output variables (NFR-003, NFR-004).

### Infrastructure as Code

No AWS resource is created manually. The AWS console is a read-only diagnostic surface. Every resource is declared in Terraform, committed to version control, and applied through the CI/CD pipeline. Console-originated drift is treated as an incident (NFR-019, NFR-021, COMP-006, FR-001).

### Cost Optimization

VPC Interface Endpoints and the S3 Gateway Endpoint eliminate NAT Gateway data processing charges for all AWS service traffic from ECS tasks (FR-010, COST requirements). ECR lifecycle policies prevent unbounded image storage growth. CloudWatch log retention policies are explicitly set per data class. Autoscaling minimum counts are configurable per environment, allowing dev and staging to run reduced task counts.

### Operational Simplicity

The platform is designed so that a new operator can be productive on day one. Runbooks exist for infrastructure rollback, RDS failover, ECS task troubleshooting, and secrets rotation failure (OPS-011). ECS deployment rollback is automatic via circuit breaker (FR-033, OPS-005). Infrastructure failures surface via SNS notifications with defined severity routing (OPS-010).

### Disaster Recovery

RDS automated backups with a minimum 7-day retention and point-in-time recovery are provisioned by default (DR-001, DR-002). AWS Backup provides scheduled backup management. S3 versioning on state, log, and artifact buckets enables recovery of overwritten objects (DR-003). Documented restore drills are a condition of v1 release (DR-005, DR-006).

### Maintainability

Terraform favors explicit, readable HCL over abstraction layers. Variable names are descriptive. Comments explain the reasoning for security group rules, IAM condition blocks, and routing decisions — not what the code does. All modules include READMEs with inputs/outputs tables (NFR-011).

---

## 3. High-Level Architecture

CloudWalker's architecture forms a layered, defense-in-depth stack across the full request path. Each layer serves a distinct function; removal of any layer degrades security, availability, or operability.

**User** initiates HTTPS requests to the application domain. DNS resolution is the first layer.

**Route 53** resolves the application domain via an alias record pointing to the CloudFront distribution. Route 53 is not a load balancer in this design; it performs only DNS resolution. There is no Route 53 health-check-based failover at this layer because CloudFront and ALB handle availability at lower layers.

**CloudFront** serves as the CDN and edge delivery layer. It terminates TLS from the client using an ACM certificate, caches static content at edge locations, and forwards dynamic requests to the ALB origin over HTTPS. CloudFront adds a custom origin verification header to every forwarded request. This header is a shared secret that the ALB validates to ensure it is only receiving traffic that originated from CloudFront.

**AWS WAF** is attached to the CloudFront distribution (not the ALB). WAF inspects every request at the edge before it reaches origin. AWS Managed Rule Groups handle common threat categories (SQLi, XSS, known-bad IP reputation, core rule set). WAF blocks or counts matched requests before forwarding. Placing WAF at the CloudFront layer means malicious traffic is dropped at the edge rather than consuming ALB or ECS capacity.

**Application Load Balancer** operates in the public subnets, spanning both Availability Zones. It performs TLS termination for the CloudFront-to-ALB leg (both legs use TLS; the ALB listener uses an ACM certificate). It evaluates target group health, routes requests to healthy ECS tasks, and enforces the WAF custom header secret via a listener rule that rejects requests missing the secret. The ALB security group restricts inbound to the CloudFront managed prefix list on ports 80 and 443 only.

**ECS Fargate** runs application containers in private application subnets A2 and B2. Tasks are stateless and distributed across both AZs. The ECS service maintains the desired task count, replaces failed tasks via the scheduler, and integrates with Application Auto Scaling for horizontal scale-out.

**RDS PostgreSQL** provides the relational data tier in private DB subnets A3 (primary) and B3 (standby). Multi-AZ deployment means AWS maintains a synchronous standby and manages automatic failover. ECS tasks connect via the RDS endpoint, which AWS updates transparently on failover.

**ElastiCache Redis** provides the caching tier in private DB subnets A4 (primary) and B4 (replica). Redis reduces read load on RDS for cacheable data and manages session state. Encryption in transit and at rest is enforced.

**CloudWatch** aggregates logs, metrics, and alarms from all platform components. It is the operational nerve center: ECS task logs, ALB access patterns, RDS performance metrics, and custom application metrics flow into CloudWatch and surface via dashboards, alarms, and SNS notifications.

This layered architecture means that at no point can a public client reach ECS tasks or data-tier resources directly. Every hop introduces a security control, and every control is provisioned by Terraform.

---

## 4. Component Architecture

### 4.1 Internet

**Purpose:** Public internet — the origination point for all user traffic.

**Architecture Role:** External boundary. CloudWalker accepts no inbound connections that do not pass through Route 53, CloudFront, WAF, and ALB in sequence. No resource in the VPC has a public IP address except NAT Gateway Elastic IPs (egress-only) and the ALB (ingress-only, restricted to CloudFront prefix list).

**Failure Modes:** Internet outage is outside platform control. CloudFront edge caching mitigates impact for cached responses. Dynamic request paths fail until connectivity restores.

---

### 4.2 Route 53

**Purpose:** Authoritative DNS for the application domain.

**Responsibilities:** Resolves the application's public domain to the CloudFront distribution via an alias record. Manages the hosted zone for the application domain.

**Architecture Role:** DNS-only. Route 53 is not used for health-check-based failover in v1; that function is delegated to CloudFront and ALB.

**Communication:** Inbound: DNS queries from clients. Outbound: Alias records resolved to CloudFront distribution domain.

**Dependencies:** ACM certificate (for CloudFront), CloudFront distribution domain name.

**Failure Modes:** Route 53 is a globally distributed managed service with no single-region dependency. Outage would prevent DNS resolution but does not affect in-flight requests. TTL-based caching in resolvers provides partial mitigation.

**Scaling Strategy:** Managed by AWS. No configuration required.

**Security Considerations:** DNS zone is provisioned exclusively via Terraform (FR-013). DNSSEC is not in v1 scope.

**Monitoring:** Route 53 health check metrics are available in CloudWatch but are not the primary availability signal in this architecture.

**Terraform Module:** `modules/dns`

**Implements:** FR-013, NET-008

---

### 4.3 CloudFront

**Purpose:** CDN, edge TLS termination, origin header injection.

**Responsibilities:** Terminates TLS from clients using ACM. Caches static assets at edge locations. Forwards dynamic requests to the ALB origin over HTTPS. Injects a custom origin verification header (shared secret) onto every forwarded request. Distributes WAF-inspected traffic globally.

**Architecture Role:** The first network hop after DNS resolution. CloudFront is the sole permitted path from the internet to the ALB. Any request that reaches the ALB without the origin verification header is rejected by the ALB listener rule, making direct ALB access attacks ineffective.

**Communication:** Inbound from clients on 443. Outbound to ALB on 443 with custom header. WAF attached at the CloudFront distribution level.

**Dependencies:** ACM certificate (us-east-1 for CloudFront), ALB origin, WAF Web ACL.

**Failure Modes:** CloudFront is a globally distributed service. Individual edge PoP failures are transparent to clients. Distribution-level failures are rare and managed by AWS. In a total CloudFront failure scenario, the ALB remains inaccessible by design (security precondition).

**Scaling Strategy:** Managed by AWS. No instance sizing required.

**Security Considerations:** Enforces `ViewerProtocolPolicy: https-only` or `redirect-to-https` (NET-009). Custom origin header secret prevents direct ALB access (SEC-008, SEC-011). TLS minimum version 1.2 (SEC-005).

**Monitoring:** CloudFront standard metrics (requests, error rates, cache hit ratio) forwarded to CloudWatch. WAF metrics attached at the distribution.

**Terraform Module:** `modules/cdn`

**Implements:** FR-012, NET-007, NET-009, SEC-008, SEC-011

---

### 4.4 AWS WAF

**Purpose:** Layer 7 threat inspection and filtering at the CloudFront edge.

**Responsibilities:** Evaluates every inbound request against AWS Managed Rule Groups (AWSManagedRulesCommonRuleSet, AWSManagedRulesSQLiRuleSet, AWSManagedRulesKnownBadInputsRuleSet, AWSManagedRulesAmazonIpReputationList). Blocks or counts matched requests before they reach the ALB or ECS. Logs WAF decisions to the S3 log bucket.

**Architecture Role:** Defense layer between CloudFront and ALB. WAF operates at the CloudFront distribution, not the ALB, meaning threat traffic is filtered at the edge and does not consume ALB request capacity or ECS CPU cycles.

**Communication:** Integrated with CloudFront distribution as a Web ACL. WAF decisions are transparent to CloudFront; blocked requests return 403 without forwarding to origin.

**Dependencies:** CloudFront distribution. S3 log bucket for WAF logging.

**Failure Modes:** WAF is a managed service; AWS manages availability. A WAF rule misconfiguration causing false positives would block legitimate traffic — this is mitigated by staging rule changes through count mode before enabling block mode.

**Scaling Strategy:** Managed by AWS. Scales with CloudFront edge capacity.

**Security Considerations:** Managed Rule Groups provide protection against common CVEs, OWASP Top 10 patterns, and known-bad IP ranges. Custom rules block direct ALB access attempts that bypass CloudFront (SEC-010). WAF logs provide forensic data for incident response (COMP-001 alignment).

**Monitoring:** WAF metrics in CloudWatch (AllowedRequests, BlockedRequests, CountedRequests per rule group). ALB access logs in S3 for Athena-based WAF tuning.

**Terraform Module:** `modules/security`

**Implements:** FR-014, SEC-010, SEC-011

---

### 4.5 Application Load Balancer

**Purpose:** Layer 7 load balancing, health-based routing, and TLS termination for origin traffic.

**Responsibilities:** Terminates TLS on the CloudFront-to-ALB leg using an ACM certificate. Validates the WAF custom origin header on every request; rejects requests missing the header. Distributes requests to healthy ECS Fargate tasks via target groups. Performs HTTP/HTTPS listener redirect (port 80 to 443). Delivers access logs to S3.

**Architecture Role:** Internal traffic distributor between the CDN layer and the compute layer. The ALB is the only permitted entry point into the VPC for application traffic. Its security group accepts inbound only from the CloudFront managed prefix list (`com.amazonaws.global.cloudfront.origin-facing`).

**Communication:** Inbound from CloudFront on port 443 (and 80 for redirect). Outbound to ECS Fargate tasks on the application port in private app subnets A2 and B2.

**Dependencies:** Public subnets A1, B1 for placement. ECS target groups. ACM certificate. CloudFront prefix list for security group source.

**Failure Modes:** ALB is a managed service spanning both AZs. Individual AZ infrastructure failure causes ALB to route exclusively to the surviving AZ until the failed AZ recovers. ALB itself has no single point of failure.

**Scaling Strategy:** ALB capacity scales automatically. No pre-provisioning required.

**Security Considerations:** Security group source restricted to CloudFront prefix list (SEC-012). Origin header secret validation blocks direct access not through CloudFront (SEC-011). Access logs retained in S3 for forensics (FR-039).

**Monitoring:** ALB CloudWatch metrics: `RequestCount`, `HTTPCode_ELB_5XX_Count`, `HTTPCode_Target_5XX_Count`, `TargetResponseTime`, `HealthyHostCount`, `UnHealthyHostCount`. Alarms on 5xx rate and unhealthy host count (FR-036).

**Terraform Module:** `modules/compute`

**Implements:** FR-011, FR-039, NET-010, SEC-011, SEC-012

---

### 4.6 Target Groups

**Purpose:** Dynamic membership list of healthy ECS task endpoints behind the ALB.

**Responsibilities:** Maintains the set of registered ECS task IP addresses and ports. Executes HTTP health checks against each registered target. Deregisters targets failing health checks. Participates in connection draining during task replacement.

**Architecture Role:** Decouples the ALB from individual ECS task lifecycle. When ECS replaces a task, the new task registers with the target group and passes health checks before the old task is deregistered. This is the mechanism that enables zero-downtime deployments.

**Communication:** Health check requests from ALB to ECS tasks on the health check path and port. ECS registers and deregisters targets automatically via the ECS service integration.

**Dependencies:** ALB. ECS Fargate service.

**Failure Modes:** If all targets are unhealthy, ALB returns 502 or 503 to clients. This scenario is triggered by a broken deployment, which the ECS circuit breaker detects and rolls back automatically (FR-033).

**Scaling Strategy:** Target group capacity scales with registered task count. No configuration ceiling.

**Security Considerations:** Health check path should not expose sensitive data. Target deregistration delay (connection draining) prevents in-flight request drops during rolling updates.

**Monitoring:** `HealthyHostCount` and `UnHealthyHostCount` metrics per target group. Alarm on `UnHealthyHostCount > 0` sustained.

**Terraform Module:** `modules/compute`

**Implements:** FR-011, FR-031, FR-032

---

### 4.7 VPC

**Purpose:** Isolated network boundary for all CloudWalker AWS resources.

**Responsibilities:** Provides a private IP address space (10.0.0.0/16) for all resources. Enforces network isolation between CloudWalker and other AWS workloads. Enables subnet tiering, route table isolation, and security group scoping.

**Architecture Role:** Network envelope. Every CloudWalker resource except Route 53 and CloudFront resides inside the VPC. The VPC boundary is the outermost layer of network-level access control.

**Dependencies:** None. VPC is the foundational network resource.

**Security Considerations:** DNS support and DNS hostnames enabled for VPC endpoint resolution. Flow Logs enabled for network forensics. CIDR 10.0.0.0/16 provides sufficient address space for all subnets across both AZs with room for future expansion.

**Terraform Module:** `modules/network`

**Implements:** FR-002, NET-001

---

### 4.8 Availability Zones

**Purpose:** Fault domain isolation for high availability.

**Architecture Role:** CloudWalker distributes resources across us-east-1a and us-east-1b. An outage in one AZ does not take down the platform, as each AZ contains independent compute (ECS tasks), networking (NAT Gateway, public subnet), and data tier resources (RDS standby, ElastiCache replica). AZ boundaries are the primary failure domains CloudWalker designs against.

**Terraform Module:** `modules/network` (AZ selection via data source)

**Implements:** NFR-001, DR requirements broadly

---

### 4.9 Public Subnets

**Purpose:** Internet-accessible subnet tier for ALB and NAT Gateway placement.

**Subnets:** A1 (10.0.1.0/24, us-east-1a), B1 (10.0.2.0/24, us-east-1b).

**Responsibilities:** Host the ALB and NAT Gateways. Resources in public subnets may have public IP addresses and route outbound to the Internet Gateway. No application compute or data-tier resources are placed in public subnets.

**Architecture Role:** DMZ tier. The only resources here are managed networking components (NAT Gateway, ALB). ECS tasks and data stores have no presence in this tier.

**Route Table:** Public route table with 0.0.0.0/0 → Internet Gateway for both A1 and B1.

**Security Considerations:** Auto-assign public IP is enabled at the subnet level to allow NAT Gateway Elastic IPs. ALB nodes receive public IPs but are protected by security group rules restricting inbound to the CloudFront prefix list.

**Terraform Module:** `modules/network`

**Implements:** FR-003, NET-002

---

### 4.10 Private App Subnets

**Purpose:** Isolated compute tier for ECS Fargate tasks.

**Subnets:** A2 (10.0.10.0/24, us-east-1a), B2 (10.0.20.0/24, us-east-1b).

**Responsibilities:** Host ECS Fargate task ENIs. Route outbound traffic to the AZ-local NAT Gateway. Route AWS service traffic through VPC Interface Endpoints.

**Architecture Role:** Compute isolation tier. No inbound internet access is possible to resources in these subnets. ECS tasks receive RFC 1918 private IPs only. Inbound connections originate exclusively from the ALB security group.

**Route Table:** Private route table per AZ: 10.0.0.0/16 → local, 0.0.0.0/0 → AZ-local NAT Gateway. AWS service prefixes routed via VPC endpoints rather than NAT.

**Security Considerations:** No public IP assignment. Inbound restricted by ECS task security group (source: ALB security group on application port only).

**Terraform Module:** `modules/network`

**Implements:** FR-004, NET-002, NET-005

---

### 4.11 Private DB Subnets

**Purpose:** Isolated data tier for RDS and ElastiCache.

**Subnets:** A3 (10.0.100.0/24, us-east-1a, RDS Primary), A4 (10.0.110.0/24, us-east-1a, ElastiCache Primary), B3 (10.0.120.0/24, us-east-1b, RDS Standby), B4 (10.0.130.0/24, us-east-1b, ElastiCache Replica).

**Responsibilities:** Isolate data-tier resources from compute and public tiers. Provide dedicated subnet groups for RDS DB Subnet Group and ElastiCache Subnet Group.

**Architecture Role:** Most restrictive tier. No internet route (not even via NAT Gateway). Inbound connections only from the ECS task security group on the specific data service port.

**Route Table:** Local route only (10.0.0.0/16 → local). Zero external routes.

**Security Considerations:** Absence of external routes provides defense-in-depth beyond security group rules. Even if an ECS task security group were misconfigured, the route table prevents data exfiltration via the internet.

**Terraform Module:** `modules/network`

**Implements:** FR-005, NET-002, NET-003

---

### 4.12 Route Tables

**Purpose:** Enforce traffic flow policy at the subnet level.

**Configuration:** Three distinct route table categories: Public (one, shared by A1 and B1, routes to IGW), Private App A (routes 0.0.0.0/0 to NAT Gateway A), Private App B (routes 0.0.0.0/0 to NAT Gateway B), Private DB (routes local only, no external route). Per-AZ NAT routing eliminates cross-AZ data transfer charges and prevents AZ failure in one AZ from disrupting outbound connectivity in the surviving AZ.

**Architecture Role:** First layer of network-level traffic enforcement. Route tables are a deterministic, non-bypassable control; security groups operate on top of routing decisions, not instead of them.

**Terraform Module:** `modules/network`

**Implements:** FR-008, NET-002, NET-003, NET-005

---

### 4.13 Internet Gateway

**Purpose:** Bi-directional internet access for public subnets.

**Architecture Role:** Sole internet attachment point for the VPC. One IGW per VPC (NET-004). Public route tables reference the IGW for 0.0.0.0/0. Private subnets have no path to the IGW.

**Terraform Module:** `modules/network`

**Implements:** FR-006, NET-004

---

### 4.14 NAT Gateway A / NAT Gateway B

**Purpose:** Outbound internet access for ECS tasks in private app subnets, without exposing task IP addresses to the internet.

**Placement:** NAT Gateway A in Public Subnet A1 (us-east-1a), NAT Gateway B in Public Subnet B1 (us-east-1b). Each has a dedicated Elastic IP.

**Architecture Role:** Private app subnets route 0.0.0.0/0 to their AZ-local NAT Gateway. This allows ECS tasks to reach external APIs, pull OS updates, or make egress HTTPS calls without any inbound internet path. Per-AZ placement ensures an AZ failure does not degrade outbound connectivity for tasks in the surviving AZ.

**Cost Considerations:** NAT Gateway charges per-GB processed. VPC endpoints for AWS services (ECR, Secrets Manager, CloudWatch Logs, etc.) bypass NAT entirely, which is the primary cost optimization for ECS workloads (FR-010, COST requirements).

**Failure Modes:** NAT Gateway failure in one AZ does not affect the other AZ due to AZ-local routing. There is no failover between NAT Gateways because private app subnets are AZ-specific.

**Terraform Module:** `modules/network`

**Implements:** FR-007, NET-005

---

### 4.15 Security Groups

**Purpose:** Stateful packet filtering at the ENI level for each resource type.

**Defined groups:**

- **ALB Security Group:** Inbound 80/443 from CloudFront managed prefix list (`com.amazonaws.global.cloudfront.origin-facing`) only. No other inbound.
- **ECS Task Security Group:** Inbound application port from ALB security group only. Outbound unrestricted (required for NAT egress and VPC endpoint access).
- **RDS Security Group:** Inbound 5432 from ECS Task security group only.
- **ElastiCache Security Group:** Inbound 6379 from ECS Task security group only.

**Architecture Role:** Innermost network control layer. Security groups enforce the principle that each resource accepts connections only from its immediate upstream in the architecture. Combining security group chaining with subnet isolation creates defense-in-depth; bypassing either requires compromising both controls.

**Security Considerations:** No 0.0.0.0/0 inbound rules on any resource except the ALB (SEC-012, FR-009). All rules are port-specific and source-specific. Security group rule changes are tracked in Terraform state and must go through the pipeline.

**Monitoring:** Security group changes are captured in CloudTrail. AWS Config rules evaluate against expected security group configurations.

**Terraform Module:** `modules/security`

**Implements:** FR-009, SEC-012, NFR-020

---

### 4.16 Network ACL

**Purpose:** Stateless subnet-level packet filtering as a secondary defense layer.

**Architecture Role:** NACLs provide a subnet-tier control that operates independently of security groups. In the default configuration, NACLs are permissive to avoid NACL-security group interaction complexity, with security groups serving as the primary enforcement point. NACLs are available for targeted use cases such as blocking specific CIDR ranges at the subnet level.

**Terraform Module:** `modules/network`

**Implements:** SEC-013 (where applicable)

---

### 4.17 VPC Endpoints

**Purpose:** PrivateLink access to AWS services from private subnets without traversing the internet or NAT Gateway.

**Provisioned Endpoints:**
- **S3 Gateway Endpoint** (gateway type, no cost): Routes S3 traffic within the AWS network.
- **ECR API Interface Endpoint:** ECS task image pull authentication.
- **ECR DKR Interface Endpoint:** Docker image layer pull.
- **Secrets Manager Interface Endpoint:** Secret retrieval at task startup.
- **CloudWatch Logs Interface Endpoint:** Log stream writes from ECS tasks.
- **SSM Interface Endpoint:** Systems Manager access.
- **SSM Messages Interface Endpoint:** SSM Session Manager.
- **KMS Interface Endpoint:** Encryption key operations.

**Architecture Role:** Eliminates NAT Gateway as a dependency for all AWS API calls from ECS tasks. Traffic to these services routes via PrivateLink through ENIs in the private app subnets, never leaving the AWS network. This has both a cost impact (no NAT data processing charges for AWS service traffic) and a security impact (no internet exposure of AWS API calls).

**Security Considerations:** Interface endpoint ENIs are in private subnets with their own security groups restricting inbound to ECS task security group on HTTPS (443). Endpoint policies can be applied to restrict which IAM principals can use each endpoint.

**Terraform Module:** `modules/network`

**Implements:** FR-010, NET-006, COST requirements

---

### 4.18 ECS Cluster

**Purpose:** Logical grouping for ECS Fargate services and tasks.

**Architecture Role:** The cluster provides the namespace for ECS services in this environment. Fargate launch type means AWS manages the underlying compute infrastructure; the cluster has no EC2 instances to manage. One cluster per environment.

**Monitoring:** Cluster-level metrics (CPUUtilization, MemoryUtilization aggregated) in CloudWatch.

**Terraform Module:** `modules/compute`

**Implements:** FR-015

---

### 4.19 ECS Service

**Purpose:** Maintains the desired count of running tasks, manages rolling deployments, and integrates with the ALB target group.

**Responsibilities:** Schedules tasks across private app subnets A2 and B2. Registers tasks with the ALB target group. Executes rolling updates with minimum healthy percent and maximum percent constraints. Enforces the deployment circuit breaker. Integrates with Application Auto Scaling for horizontal scaling.

**Architecture Role:** Operational controller for the application compute tier. The ECS service is the object that ties together task definition (what to run), task placement (where to run), load balancer integration (how to route traffic), and auto scaling (how many to run).

**Communication:** Registers task ENIs with the ALB target group. Calls ECS control plane via VPC endpoint. Writes deployment events to CloudWatch Events.

**Failure Modes:** If a rolling update produces unhealthy tasks, the circuit breaker halts the deployment and rolls back to the previous stable task definition (FR-033). If tasks exit unexpectedly, the ECS scheduler replaces them automatically.

**Scaling Strategy:** Application Auto Scaling target tracking on ECSServiceAverageCPUUtilization and/or ECSServiceAverageMemoryUtilization. Min/max/desired task counts are environment-specific variables.

**Security Considerations:** Service-level IAM is not applicable; IAM is enforced at the task role and task execution role level.

**Monitoring:** Service-level CloudWatch metrics: `RunningTaskCount`, `PendingTaskCount`, deployment events. Alarm on task count below minimum.

**Terraform Module:** `modules/compute`

**Implements:** FR-015, FR-016, FR-031, FR-032, FR-033, NFR-006, OPS-005

---

### 4.20 Task Definition

**Purpose:** Immutable specification of what runs inside each ECS task.

**Responsibilities:** Declares the container image URI (ECR, commit SHA tag). Defines CPU and memory allocations. References Secrets Manager secret ARNs in the `secrets` block (not environment variable plaintext). Configures the `awslogs` log driver pointing to the CloudWatch log group. Specifies X-Ray daemon sidecar configuration. References task execution role and task role ARNs.

**Architecture Role:** The task definition is the versioned unit of deployment. New application versions produce new task definitions. ECS service updates reference the new task definition revision. Circuit breaker rollback targets the previous task definition revision.

**Security Considerations:** Container images are tagged with the commit SHA (immutable) (FR-027). No secrets in environment variables; all secrets fetched from Secrets Manager via the `secrets` block at task startup (FR-019, SEC-009). Image is pulled from ECR via the ECR DKR VPC endpoint.

**Terraform Module:** `modules/compute`

**Implements:** FR-015, FR-019, FR-025, FR-035, FR-046, SEC-009

---

### 4.21 Task Execution Role

**Purpose:** IAM role assumed by the ECS agent (not the application) to perform infrastructure bootstrap operations.

**Permissions:** Pull container image from ECR (`ecr:GetAuthorizationToken`, `ecr:BatchGetImage`, `ecr:GetDownloadUrlForLayer`). Read secrets from Secrets Manager (`secretsmanager:GetSecretValue` scoped to the task's secret ARNs). Create and write to CloudWatch Logs log streams.

**Architecture Role:** The execution role is the infrastructure face of the task. It exists so the ECS agent can set up the container environment before application code runs. It has no permissions relevant to the application's business logic.

**Security Considerations:** Strictly scoped to the three functions listed. Permissions boundaries applied. No application-facing AWS permissions (SEC-003, FR-046). Separate from task role — permissions do not overlap beyond incidental AWS-managed policy inclusions.

**Terraform Module:** `modules/iam`

**Implements:** FR-046, SEC-003, SEC-007, NFR-020

---

### 4.22 Task Role

**Purpose:** IAM role assumed by the application code running inside the container.

**Permissions:** Application-specific. Examples: read/write DynamoDB tables, publish to SQS, access specific S3 paths, write custom CloudWatch metrics. Explicitly does not include ECR, Secrets Manager (for other services' secrets), or CloudWatch Logs group creation.

**Architecture Role:** The application face of the task. This role is what the application's AWS SDK calls use. Its scope is defined by the application's specific resource access requirements and must be reviewed for each application adopting CloudWalker.

**Security Considerations:** Least privilege scoped to specific resource ARNs and required actions (SEC-007). Permissions boundaries applied. Reviewed separately from the execution role.

**Terraform Module:** `modules/iam`

**Implements:** FR-046, SEC-003, SEC-007

---

### 4.23 Application Container

**Purpose:** The primary workload container within each ECS task.

**Architecture Role:** Application logic runs here. The container has no knowledge of the infrastructure around it except what is injected via environment variables (non-sensitive configuration) or Secrets Manager (credentials). It connects to RDS on the endpoint DNS name and to ElastiCache on the Redis endpoint. It writes structured logs to stdout, which the `awslogs` driver ships to CloudWatch Logs. It emits X-Ray trace segments if instrumented with the X-Ray SDK.

**Terraform Module:** Task definition in `modules/compute`; image is built and pushed by the CI/CD pipeline, not by Terraform.

---

### 4.24 Amazon ECR

**Purpose:** Private container registry for application images.

**Responsibilities:** Stores Docker images tagged with immutable commit SHAs. Enforces tag immutability to prevent overwriting existing image tags (FR-027). Runs native image vulnerability scanning. Applies lifecycle policies to expire untagged images and cap tagged image count (FR-043).

**Architecture Role:** Source of truth for container images deployed to ECS. The CI/CD pipeline builds, scans (Trivy), and pushes images here. ECS pulls images via the ECR DKR VPC endpoint from private subnets.

**Security Considerations:** Access from ECS is via VPC endpoint (no internet). Image pull requires valid task execution role credentials. Tag immutability means a given commit SHA always refers to the same image content.

**Terraform Module:** `modules/compute` (repository and lifecycle policy); image push from `.github/workflows/`.

**Implements:** FR-027, FR-043

---

### 4.25 GitHub Actions

**Purpose:** CI/CD pipeline execution engine.

**Responsibilities:** Executes the twelve-stage pipeline on every qualifying commit. Authenticates to AWS via OIDC (no stored access keys). Builds, scans, and pushes container images. Plans and applies Terraform. Runs post-apply validation. Triggers ECS rolling deployment. Sends SNS notifications.

**Architecture Role:** External orchestration layer. GitHub Actions has no persistent access to the AWS account; each pipeline run assumes an IAM role via OIDC for the duration of the run.

**Security Considerations:** OIDC trust policy scoped to the specific repository and branch/environment (SEC-002, FR-020). No AWS access keys in GitHub Secrets (SEC-001). Pipeline must fail on Trivy Critical/High findings before any image reaches ECR (FR-026).

**Terraform Module:** `.github/workflows/` (pipeline definitions, not Terraform-managed). IAM OIDC provider in `modules/iam`.

**Implements:** FR-020, FR-024 through FR-034, SEC-001, SEC-002

---

### 4.26 Terraform

**Purpose:** Infrastructure as Code engine for all AWS resource provisioning.

**Responsibilities:** Declares all AWS resources. Manages resource lifecycle (create, update, destroy). Plans changes before applying. Locks state during apply. Enforces deterministic infrastructure state.

**Architecture Role:** The single source of truth for infrastructure configuration. No resource exists outside Terraform state. Console-originated resources are treated as drift.

**Limitations:** Terraform apply is not transactional. A partial apply failure leaves infrastructure in an intermediate state. Recovery requires a documented manual runbook (FR-034, DR-006). Terraform cannot roll back infrastructure changes automatically in the way ECS rolls back task definitions; infrastructure rollback is a manual, git-revert-and-reapply process.

**Terraform Module:** All modules

**Implements:** FR-001, NFR-003, NFR-004, NFR-009, NFR-010

---

### 4.27 Terraform Remote State

**Purpose:** Centralized, versioned, locking-protected Terraform state storage.

**Architecture Role:** Remote state enables concurrent team usage, state versioning for recovery, and state sharing across pipeline runs. State is not committed to version control (FR-021). Each environment (dev, staging, production) uses an isolated state file in a separate Terraform workspace or state key prefix.

**Terraform Module:** `bootstrap/`

**Implements:** FR-021

---

### 4.28 S3 Backend

**Purpose:** Object storage for Terraform remote state files.

**Responsibilities:** Stores `.tfstate` files per environment. Versioning enabled to support recovery of overwritten state (FR-022, DR-003). SSE-KMS encryption at rest. Bucket policy restricts access to the GitHub Actions IAM role and authorized operators.

**Security Considerations:** State files may contain sensitive values (resource IDs, some configuration). SSE-KMS encryption protects at rest. Bucket access logging should be enabled for audit.

**Terraform Module:** `bootstrap/`

**Implements:** FR-022, DR-003, SEC-006

---

### 4.29 DynamoDB Lock

**Purpose:** Distributed locking for Terraform state to prevent concurrent apply corruption.

**Responsibilities:** Terraform acquires a lock item (`LockID` partition key) before apply and releases it on completion or failure. A second concurrent `terraform apply` against the same state fails to acquire the lock and exits.

**Architecture Role:** Operational safety control. Without locking, concurrent pipeline runs could interleave state writes and produce a corrupt state file. This is especially relevant in a team environment where multiple engineers or pipeline jobs might trigger applies simultaneously.

**Terraform Module:** `bootstrap/`

**Implements:** FR-023

---

### 4.30 RDS PostgreSQL

**Purpose:** Primary relational data store for application persistent state.

**Responsibilities:** Stores application data. Provides synchronous replication to a standby instance in us-east-1b (Multi-AZ). Manages automatic failover (approximately 60 second RTO per NFR-016). Performs automated backups with point-in-time recovery (DR-001, DR-002). Rotates database credentials via Secrets Manager native rotation on a 30-day cycle (SEC-004).

**Architecture Role:** Authoritative persistent data store. ECS tasks connect via the RDS endpoint DNS name, which AWS updates transparently on failover. Tasks must implement connection retry with exponential backoff to tolerate the approximately 60-second failover window.

**Communication:** Inbound from ECS Task security group on port 5432 only. Outbound to Secrets Manager for credential rotation (via VPC endpoint or NAT).

**Failure Modes:** Primary instance failure triggers automatic Multi-AZ failover. The standby in AZ-B is promoted; DNS is updated to point to the new primary. Application connections that do not have retry logic will fail during the failover window.

**Scaling Strategy:** Vertical scaling via instance class change (requires brief maintenance window or Multi-AZ failover). Read scaling via ElastiCache offloading in v1; RDS read replicas are a v2 consideration.

**Security Considerations:** Storage encrypted via KMS (SEC-006). Security group restricts to ECS task SG on 5432 (FR-009). Credentials rotated by Secrets Manager (SEC-004). Multi-AZ standby in private DB subnet B3.

**Monitoring:** CloudWatch metrics: `CPUUtilization`, `DatabaseConnections`, `FreeStorageSpace`, `ReadLatency`, `WriteLatency`, `ReplicaLag`. Alarms on CPU, connection count, and storage thresholds (FR-036).

**Terraform Module:** `modules/database`

**Implements:** FR-017, DR-001, DR-002, DR-005, NFR-016, SEC-004, SEC-006

---

### 4.31 ElastiCache Redis

**Purpose:** In-memory caching and session management tier.

**Responsibilities:** Caches application query results and session data to reduce RDS read load. Operates as a replication group with primary (Private DB Subnet A4) and replica (Private DB Subnet B4). Supports automatic failover to the replica if the primary fails.

**Architecture Role:** Optional caching layer interposed between ECS tasks and RDS for cacheable reads. Session state stored in Redis allows ECS tasks to remain stateless and freely replaced without session loss.

**Communication:** Inbound from ECS Task security group on port 6379 only. No outbound external communication.

**Failure Modes:** Primary Redis node failure triggers failover to the replica. Applications must handle brief connection interruptions during failover. Redis data is ephemeral by nature; cache misses fall through to RDS.

**Scaling Strategy:** Vertical scaling via node type change. Cluster mode (sharding) is a v2 consideration for datasets exceeding single-node memory.

**Security Considerations:** Encryption in transit (TLS) and at rest (KMS). Security group restricts to ECS task SG on 6379 (FR-009, SEC-006). Snapshot backups with defined retention (DR-007).

**Monitoring:** CloudWatch metrics: `CurrConnections`, `ReplicationLag`, `Evictions`, `CacheHits`, `CacheMisses`.

**Terraform Module:** `modules/database`

**Implements:** FR-018, DR-007, SEC-006

---

### 4.32 Secrets Manager

**Purpose:** Centralized, rotation-capable secret storage.

**Responsibilities:** Stores RDS credentials (with native RDS rotation on a 30-day cycle), API keys, and application secrets (with Lambda-based rotation). Provides secrets to ECS tasks via the `secrets` block in the task definition at container startup.

**Architecture Role:** The single permitted path for secret distribution to application containers. No credential may appear in Terraform state as a plaintext value, in task definition environment variable blocks, or in container logs (FR-019, SEC-009).

**Communication:** ECS task execution role reads secret values from Secrets Manager at task startup via the Secrets Manager VPC endpoint. Rotation Lambda function updates secret values on schedule.

**Failure Modes:** If Secrets Manager is unavailable at task startup, ECS cannot launch new tasks (secret injection fails). Running tasks are unaffected until they restart. VPC Interface Endpoint for Secrets Manager mitigates availability risk by removing internet dependency.

**Security Considerations:** Secrets encrypted via KMS (SEC-006). Access scoped to task execution role for specific secret ARNs (SEC-007). Rotation schedules meet SEC-004 requirements.

**Monitoring:** Secret rotation events visible in CloudWatch Logs (rotation Lambda logs) and CloudTrail (API calls).

**Terraform Module:** `modules/security`

**Implements:** FR-019, SEC-004, SEC-009

---

### 4.33 AWS KMS

**Purpose:** Key management for encryption at rest across all data services.

**Responsibilities:** Provides customer-managed or AWS-managed keys for RDS storage encryption, ElastiCache encryption (where supported), S3 bucket encryption (state, logs, artifacts), and Secrets Manager secret encryption.

**Architecture Role:** Foundational cryptographic service. All encryption-at-rest in CloudWalker traces to KMS. Using KMS-managed keys (rather than S3-managed or service-managed) enables key rotation, key access auditing via CloudTrail, and key policy control.

**Terraform Module:** `modules/security`

**Implements:** SEC-006

---

### 4.34 CloudWatch Logs

**Purpose:** Centralized log aggregation for all platform components.

**Responsibilities:** Receives ECS task application logs via the `awslogs` driver. Stores VPC flow logs. Receives rotation Lambda logs. Provides log retention enforcement per log group category (application: 30 days, access logs: 90 days, audit: 1 year per OPS-003). Supports metric filters to extract CloudWatch Metrics from structured log output.

**Architecture Role:** Primary operational log store. All investigative workflows begin in CloudWatch Logs. Structured JSON log output from ECS tasks enables metric filter extraction without custom parsing infrastructure.

**Terraform Module:** `modules/observability`

**Implements:** FR-035, OPS-001, OPS-003, NFR-026

---

### 4.35 CloudWatch Metrics

**Purpose:** Operational telemetry for all platform components.

**Responsibilities:** Aggregates native AWS service metrics (ECS, ALB, RDS, ElastiCache, CloudFront). Receives custom application metrics via `PutMetricData` or via metric filters on structured logs. Provides the data source for CloudWatch Alarms and Dashboards.

**Terraform Module:** `modules/observability`

**Implements:** OBS requirements, OPS-001, OPS-009

---

### 4.36 CloudWatch Alarms

**Purpose:** Threshold-based alerting on platform metrics.

**Defined Alarms (minimum):** ECS CPU utilization above threshold; ECS memory utilization above threshold; ALB 5xx error rate above threshold; ALB unhealthy host count above 0; RDS CPU above threshold; RDS storage below threshold; RDS connection count above threshold; ElastiCache replication lag above threshold.

**Architecture Role:** Operational signal layer. Alarms transition to ALARM state and publish to SNS, which routes to Slack, Email, and PagerDuty. Alarm severity separation (OPS-010) means critical alarms go to PagerDuty, warning-level alarms go to Slack.

**Terraform Module:** `modules/observability`

**Implements:** FR-036, OPS-002, OPS-010

---

### 4.37 SNS

**Purpose:** Fan-out notification delivery for alarms and pipeline events.

**Responsibilities:** Receives alarm state transitions from CloudWatch Alarms. Receives pipeline failure notifications from GitHub Actions post-apply validation. Distributes to subscribed endpoints (Email, Slack via Lambda subscriber, PagerDuty).

**Architecture Role:** Alert routing bus. All operational events route through SNS for consistent delivery. Subscriptions are managed as Terraform resources.

**Terraform Module:** `modules/observability`

**Implements:** FR-037, OPS-004

---

### 4.38 AWS X-Ray

**Purpose:** Distributed tracing across the ALB-ECS-RDS/Redis request path.

**Responsibilities:** Collects trace segments from the X-Ray SDK or X-Ray daemon sidecar in ECS tasks. Provides a service map showing request flow, latency, and error rates across component boundaries. Enables identification of latency hotspots in the request chain.

**Architecture Role:** Latency and error attribution tool. X-Ray is the component that answers "where in the stack is latency being introduced" — a question that CloudWatch Metrics alone cannot answer with request-level granularity.

**Terraform Module:** `modules/observability`

**Implements:** FR-038

---

### 4.39 CloudTrail

**Purpose:** Account-wide API audit log for all AWS management and data plane events.

**Responsibilities:** Records every AWS API call (console, SDK, CLI, Terraform) with caller identity, timestamp, source IP, and request parameters. Stores logs in S3 with SSE-KMS encryption. Retention minimum 1 year (COMP-005).

**Architecture Role:** Compliance and forensic audit trail. CloudTrail is the mechanism that makes every infrastructure change traceable to a specific IAM principal, which in this architecture traces back to a specific GitHub Actions pipeline run and commit (COMP-006).

**Terraform Module:** `modules/compliance`

**Implements:** COMP-001, COMP-005, COMP-006

---

### 4.40 AWS Config

**Purpose:** Continuous configuration recording and compliance rule evaluation.

**Responsibilities:** Records resource configuration state for all in-scope resource types. Evaluates managed and custom Config rules against recorded configuration. Flags non-compliant resources (unencrypted volumes, untagged resources, public S3 buckets).

**Architecture Role:** Configuration compliance enforcement. Config provides evidence that resource configurations match declared policy over time, not just at deployment time. Required for COMP-002 and supports COMP-007 traceability.

**Terraform Module:** `modules/compliance`

**Implements:** COMP-002, COMP-007

---

### 4.41 GuardDuty

**Purpose:** Continuous threat detection via ML-based anomaly analysis.

**Responsibilities:** Analyzes CloudTrail, VPC Flow Logs, and DNS query logs for threat indicators. Produces findings for anomalous behavior (credential exfiltration, C2 communication, unusual API patterns). Findings visible in GuardDuty console and Security Hub.

**Terraform Module:** `modules/compliance`

**Implements:** COMP-003

---

### 4.42 Security Hub

**Purpose:** Aggregated security posture management and compliance standards evaluation.

**Responsibilities:** Aggregates findings from GuardDuty, Inspector (if enabled), and Config. Evaluates resources against the AWS Foundational Security Best Practices standard. Provides a single pane for security posture across the account.

**Terraform Module:** `modules/compliance`

**Implements:** COMP-004

---

### 4.43 Athena

**Purpose:** Ad hoc SQL query engine over ALB access logs stored in S3.

**Responsibilities:** Provides a table schema over the ALB access log S3 bucket. Enables forensic analysis of historical traffic patterns, WAF rule tuning, and incident investigation without requiring export to a separate analytics system.

**Architecture Role:** Forensic and operational analysis tool. Not in the real-time serving path. Used by operators for post-incident investigation and periodic WAF tuning.

**Terraform Module:** `modules/observability`

**Implements:** FR-040

---

### 4.44 ALB Access Logs / S3 Log Bucket

**Purpose:** Persistent storage for raw ALB access logs.

**Responsibilities:** ALB delivers access logs to the S3 log bucket at configurable intervals. Bucket has versioning enabled (FR-045), SSE-KMS encryption (SEC-006), and a lifecycle policy defining retention (OPS-003). The bucket policy permits write access from the ALB log delivery service principal only.

**Terraform Module:** `modules/observability`

**Implements:** FR-039, FR-045, OPS-003

---

### 4.45 AWS Backup

**Purpose:** Managed backup orchestration for RDS.

**Responsibilities:** Defines a backup plan with scheduled backup jobs and a retention policy. Stores backups in a Backup Vault. Supports cross-region backup copy as an optional toggle (DR-004). Provides a centralized view of backup job history.

**Architecture Role:** Operational assurance layer over RDS automated backups. AWS Backup adds managed scheduling, retention enforcement, and cross-region copy capability beyond what RDS automated backups alone provide.

**Terraform Module:** `modules/database`

**Implements:** FR-044, DR-001, DR-004, DR-005

---

## 5. Runtime Request Flow

This section traces a single user request through every hop from DNS resolution to response delivery.

**Step 1 — DNS Resolution.** The client resolves the application domain via its configured resolver, which queries Route 53. Route 53 returns the CloudFront distribution's domain name via an alias record. Client DNS cache TTL applies for subsequent requests.

**Step 2 — TLS Handshake with CloudFront.** The client establishes a TLS connection with the nearest CloudFront edge PoP using the ACM certificate associated with the distribution. TLS 1.2 minimum (SEC-005). The client validates the certificate against the application domain. All subsequent data is encrypted in transit between client and CloudFront edge.

**Step 3 — WAF Inspection.** CloudFront passes the request to AWS WAF before forwarding. WAF evaluates the request against all configured managed rule groups. If a rule matches with Block action, WAF returns a 403 directly to the client; the request does not proceed to origin. If the request passes all rules, it is forwarded.

**Step 4 — CloudFront Cache Evaluation.** For GET/HEAD requests on cacheable paths, CloudFront checks its edge cache. A cache hit returns the cached response without forwarding to origin; this is the lowest-latency path. A cache miss proceeds to origin forwarding.

**Step 5 — CloudFront to ALB Forwarding.** CloudFront forwards the request to the ALB origin over HTTPS (port 443) with the origin verification header injected. The header name and value are stored as a CloudFront origin custom header, sourced from Secrets Manager. The ALB has a valid ACM certificate; CloudFront validates this certificate.

**Step 6 — ALB Header Validation.** The ALB listener rule evaluates the incoming request for the presence of the origin verification header. Requests missing or presenting the wrong header value are rejected with a fixed 403 response. This prevents direct ALB access attempts that bypass CloudFront. Requests with valid headers proceed to the default listener rule.

**Step 7 — ALB Target Group Routing.** The ALB selects a healthy ECS task from the target group using the configured load balancing algorithm (round robin by default). The selected task must be in `healthy` state per the target group health check. If no healthy tasks are available, ALB returns 502 or 503.

**Step 8 — ECS Task Processing.** The request arrives at the ECS task ENI in a private app subnet. The application code processes the request. If Redis caching is applicable, the task checks the Redis primary (read) first. Cache hit returns without an RDS query. Cache miss proceeds to RDS.

**Step 9 — Redis Cache Check (Optional).** The ECS task connects to ElastiCache Redis on port 6379 via the Redis endpoint (private DNS). Redis connection uses TLS. Cache hit: data returned to the application. Cache miss: application queries RDS and populates cache on return.

**Step 10 — RDS Query (if required).** The ECS task connects to the RDS PostgreSQL endpoint on port 5432. Connection uses the credentials fetched from Secrets Manager at task startup. Query executes on the primary RDS instance in Private DB Subnet A3. Response data returned to the application.

**Step 11 — Response Path.** The application constructs the HTTP response. Response travels back through the ALB to CloudFront. CloudFront may cache the response at the edge based on Cache-Control headers set by the application. CloudFront forwards the response to the client over the established TLS session.

**Step 12 — Logging.** ALB writes the access log entry to S3. ECS task writes the request log to CloudWatch Logs via the `awslogs` driver. X-Ray daemon (if configured) flushes the trace segment. CloudFront access logging is available but optional in v1.

---

## 6. Deployment Flow

The CI/CD pipeline executes twelve ordered stages. The ordering is deterministic and non-negotiable; no stage may be bypassed except where explicit conditional gates are defined.

**Stage 1 — Code Commit.** Developer pushes to a feature branch. Pull request review gates merges to the main or release branch. Branch protection rules require at minimum one approval and passing CI checks (NFR-022). Push to the release branch triggers the pipeline.

**Stage 2 — Checkout.** GitHub Actions runner checks out the repository at the trigger commit SHA. All subsequent stages operate on this exact commit, ensuring reproducibility.

**Stage 3 — Lint and Test.** `terraform validate` and `terraform fmt -check` run against all Terraform code. `tflint` evaluates against configured rules. Application unit tests execute. This stage runs before any AWS interaction. A failure here indicates a code quality problem, not an infrastructure problem, and fails fast with low cost (OPS-006, NFR-012, NFR-013).

**Stage 4 — Docker Build.** The application Dockerfile is built from the checked-out source. The resulting image is tagged with the commit SHA. Build failure fails the pipeline; the image is not pushed.

**Stage 5 — Trivy Image Scan.** Trivy scans the built image for OS and language runtime vulnerabilities. Critical and High severity findings fail the pipeline (FR-026). The scan report is archived as a pipeline artifact regardless of outcome. No image with unacceptable vulnerabilities reaches ECR. This stage gates image promotion; its position before ECR push is intentional.

**Stage 6 — Push Image to ECR.** The pipeline authenticates to ECR via the GitHub OIDC IAM role (SEC-002). The image is pushed with the commit SHA as the immutable tag. ECR tag immutability means the same SHA tag cannot be overwritten (FR-027). The image is now available for ECS to pull via VPC endpoint.

**Stage 7 — Terraform Plan.** The pipeline runs `terraform plan` against the target environment workspace. The plan output is posted as a pipeline artifact and, where configured, as a pull request comment. The plan file is saved for use in the apply stage. Plan failure (invalid configuration, missing variables, provider error) fails the pipeline before any infrastructure is modified.

**Stage 8 — Terraform Apply (with Manual Approval for Production).** For production environments, a manual approval gate requires a human reviewer to approve the plan output before apply proceeds (FR-029). `terraform apply <planfile>` applies the exact plan from Stage 7 — no re-plan at apply time. This ensures the reviewed plan is what is applied (FR-029). Apply failure leaves infrastructure in a potentially partial state; the documented manual recovery runbook (FR-034, DR-006) governs remediation.

**Stage 9 — Post-Apply Infrastructure Validation.** Automated checks run after every apply (FR-030, OPS-007):

- ALB target group health: verify healthy target count matches expected minimum.
- ECS service stable: poll until service reaches stable state or timeout.
- Security group rule assertions: verify expected ingress rules exist for critical security groups.
- VPC endpoint reachability: confirm ECS tasks can reach Secrets Manager and ECR via VPC endpoints.
- Secrets Manager access: verify the ECS task execution role can read the expected secret ARNs.
- RDS connectivity: verify database is reachable from within the VPC on port 5432.

Any single check failure halts the pipeline and publishes to SNS. The ECS deploy stage does not execute if validation fails.

**Stage 10 — Rolling ECS Deployment.** The ECS service is updated to reference the new task definition revision. ECS executes a rolling update: new tasks are launched alongside existing tasks. New tasks are registered with the target group and must pass health checks before old tasks are deregistered. `minimumHealthyPercent >= 100` and `maximumPercent <= 200` ensure at least the current task count is always serving (FR-031). The deployment circuit breaker monitors task health. If new tasks consistently fail health checks, the circuit breaker halts the rollout and reverts to the previous stable task definition revision (FR-033, OPS-005).

**Stage 11 — Health Check.** Post-deployment smoke test sends an HTTP request to the application's health endpoint via the public URL. A successful response confirms the new version is serving traffic through the full stack (CloudFront → WAF → ALB → ECS). Failure triggers SNS notification and marks the pipeline run as failed (OPS-008).

**Stage 12 — SNS Notification.** Pipeline completion (success or failure) publishes a status notification to the configured SNS topic. The notification includes pipeline run ID, stage of failure (if applicable), commit SHA, and a link to the pipeline logs. Subscribed endpoints receive the notification within 60 seconds (FR-037, OPS-004).

**Rollback Strategy:**
- ECS-level: Automatic via deployment circuit breaker. No manual intervention required (FR-033). RTO: within 10 minutes (OPS-005).
- Infrastructure-level: Terraform apply failures are not automatically reversible. The runbook requires: stop the pipeline, assess the partial state, revert the Terraform source to the last known-good commit via `git revert`, run `terraform apply` to reconcile state, validate infrastructure. This is a manual process with human judgment required at each step (FR-034, DR-006).

**Terraform Limitation:** Terraform apply is not atomic. A failure mid-apply leaves some resources in the desired new state and others in the prior state. This is a fundamental characteristic of Terraform's execution model, not a CloudWalker defect. The mitigation is a documented runbook, Terraform state versioning in S3 (FR-022), and module design that minimizes cross-resource dependencies within a single apply.

---

## 7. Network Architecture

### CIDR Allocation

The VPC uses 10.0.0.0/16 (FR-002, NET-001). All subnets are /24 allocations providing 251 usable host addresses each. Current allocation uses 8 /24 blocks, leaving the majority of the 10.0.0.0/16 space available for future expansion.

### Subnet Layout

| Subnet | CIDR | AZ | Tier | Resources |
|---|---|---|---|---|
| A1 | 10.0.1.0/24 | us-east-1a | Public | ALB nodes, NAT Gateway A |
| B1 | 10.0.2.0/24 | us-east-1b | Public | ALB nodes, NAT Gateway B |
| A2 | 10.0.10.0/24 | us-east-1a | Private App | ECS Fargate tasks |
| B2 | 10.0.20.0/24 | us-east-1b | Private App | ECS Fargate tasks |
| A3 | 10.0.100.0/24 | us-east-1a | Private DB | RDS Primary |
| A4 | 10.0.110.0/24 | us-east-1a | Private DB | ElastiCache Primary |
| B3 | 10.0.120.0/24 | us-east-1b | Private DB | RDS Standby |
| B4 | 10.0.130.0/24 | us-east-1b | Private DB | ElastiCache Replica |

### Route Table Configuration

Three independent route table categories enforce strict traffic flow policy (FR-008, NET-002):

**Public (A1, B1):** 10.0.0.0/16 → local; 0.0.0.0/0 → Internet Gateway. Enables inbound internet traffic to ALB and outbound for NAT Gateway Elastic IP return paths.

**Private App A (A2):** 10.0.0.0/16 → local; 0.0.0.0/0 → NAT Gateway A. AWS service prefixes bypass NAT via VPC endpoint route entries added automatically for the S3 Gateway endpoint.

**Private App B (B2):** 10.0.0.0/16 → local; 0.0.0.0/0 → NAT Gateway B.

**Private DB (A3, A4, B3, B4):** 10.0.0.0/16 → local. No external route of any kind (NET-003).

### NAT Gateway AZ Affinity

Per-AZ NAT Gateways enforce that a failure in one AZ does not affect outbound connectivity in the surviving AZ. Private App Subnet A2 routes exclusively through NAT Gateway A; Private App Subnet B2 routes exclusively through NAT Gateway B (FR-007, NET-005). Cross-AZ routing is explicitly absent. This design also eliminates cross-AZ data transfer charges on NAT traffic.

### VPC Endpoints

Eight VPC endpoints eliminate NAT Gateway as a dependency for AWS service traffic (FR-010, NET-006). Interface endpoint ENIs are placed in private app subnets A2 and B2, accessible from ECS tasks via private DNS resolution. The S3 Gateway endpoint adds route table entries automatically for S3 prefix lists in the public and private app route tables.

### Traffic Isolation

Three-tier subnet design combined with route table isolation and security group chaining creates four distinct failure and security domains: public (internet-accessible networking), private app (compute), private DB (data), and management/services (VPC endpoints). Resources in a lower tier cannot be reached from a higher tier except via explicitly defined security group rules.

### AZ Failure Domain

An AZ failure affects resources in that AZ only. The surviving AZ continues to serve traffic via ALB (which routes to remaining healthy tasks), RDS (standby promotion if primary is in failed AZ), ElastiCache (replica promotion if primary is in failed AZ), and independent NAT Gateway. No cross-AZ dependency exists in the data path.

---

## 8. Security Architecture

### IAM and OIDC Federation

GitHub Actions authenticates to AWS via OIDC federation (FR-020, SEC-001, SEC-002). The IAM OIDC Identity Provider trusts `token.actions.githubusercontent.com`. The federated IAM role's trust policy restricts the `sub` claim to the specific repository and target branch/environment, preventing other repositories from assuming the role. The role is assumed transiently for each pipeline run; no long-lived credentials are stored in GitHub Secrets.

### Task Role Separation

ECS task execution role and task role are distinct IAM entities with non-overlapping permission scopes (FR-046, SEC-003). The execution role is the ECS infrastructure role; the task role is the application code role. This separation means a vulnerability in application code cannot be used to escalate to infrastructure-level permissions (ECR push, Secrets Manager write, CloudWatch log group creation) — the application role simply does not have those permissions.

### Secret Distribution

Secrets are distributed exclusively via Secrets Manager and the ECS task definition `secrets` block (FR-019, SEC-009). At task startup, the ECS agent uses the task execution role to call `GetSecretValue` for each referenced secret ARN. Values are injected as environment variables inside the container. They are never stored in the image, in Terraform state as plaintext, in task definition JSON in source control, or written to stdout.

### Encryption

All data at rest is encrypted via KMS (SEC-006): RDS storage, ElastiCache at rest, S3 buckets (state, logs, artifacts), Secrets Manager secrets. All data in transit uses TLS 1.2 minimum: client-to-CloudFront, CloudFront-to-ALB, ECS-to-RDS (SSL mode), ECS-to-Redis (TLS), ECS-to-Secrets-Manager (HTTPS via VPC endpoint) (SEC-005).

### Ingress Security Chain

WAF custom header secret → ALB origin verification header → ALB listener rule rejection. Three independent controls must all succeed for a request to reach ECS tasks. A network attacker bypassing CloudFront reaches the ALB directly but cannot present the origin verification header (they do not have the secret). The ALB rejects the request. An attacker who somehow obtains the header secret still faces WAF inspection on all CloudFront-originating requests. Defense-in-depth rather than reliance on any single control (SEC-008, SEC-011, SEC-012).

### CloudFront Prefix List Enforcement

The ALB security group inbound rule references the AWS-managed prefix list `com.amazonaws.global.cloudfront.origin-facing`. This prefix list contains the IP ranges of CloudFront origin-facing nodes. AWS maintains this list; no manual IP management is required. Any source not in this prefix list cannot connect to the ALB on ports 80 or 443, even if they somehow know the ALB DNS name and the origin header secret.

### Least Privilege Enforcement

IAM policies scope to specific resource ARNs and required actions. Wildcard `*` resource or action combinations are prohibited except where AWS requires them (e.g., `ecr:GetAuthorizationToken` has no resource scope option) and must be documented with a code comment explaining the exception (SEC-007, NFR-020).

### Secret Rotation

RDS credentials use native Secrets Manager RDS rotation on a 30-day cycle. API keys and application secrets use Lambda-based rotation functions provisioned per secret. Rotation ensures that credential compromise has a bounded impact window and that stale credentials do not accumulate (SEC-004).

### Audit Logging

CloudTrail captures every AWS API call including Terraform apply operations, ECS task definition registrations, IAM role assumptions, and S3 object writes. Every infrastructure change is traceable to a specific IAM principal, which in CloudWalker maps to a specific GitHub Actions pipeline run and commit SHA (COMP-001, COMP-006). Retention minimum 1 year (COMP-005).

---

## 9. High Availability Strategy

### Multi-AZ Distribution

Every component in the critical serving path spans us-east-1a and us-east-1b. ALB nodes in public subnets A1 and B1. ECS tasks in private app subnets A2 and B2. RDS primary in A3 with synchronous standby in B3. ElastiCache primary in A4 with replica in B4. NAT Gateway A in A1, NAT Gateway B in B1.

### NAT Gateway per AZ

Per-AZ NAT Gateways eliminate a cross-AZ dependency in the outbound path (FR-007, NET-005). An AZ-A failure does not affect outbound internet access for resources in AZ-B.

### RDS Multi-AZ

RDS maintains a synchronous standby in a separate AZ. AWS manages failover automatically. The RDS endpoint DNS is updated to point to the promoted standby. Application RTO is approximately 60 seconds (NFR-016), dominated by the DNS propagation and TCP reconnect time. Applications must implement connection retry to tolerate the failover window (FR-017).

### ElastiCache Redis Replication

Redis replication group with primary and replica in separate AZs. Automatic failover to the replica if the primary node fails. Redis data is ephemeral; cache misses fall through to RDS, degrading performance temporarily but not causing data loss.

### ALB Availability

ALB is a fully managed multi-AZ service. No single node failure or AZ failure takes down the ALB. ALB routes to healthy targets in the surviving AZ when an AZ fails.

### ECS Task Distribution

ECS service uses the SPREAD placement strategy on availability zones, distributing tasks across A2 and B2. An AZ failure removes the tasks in that AZ; surviving tasks continue serving at reduced capacity. Auto Scaling may scale up to compensate if CPU/memory thresholds are breached.

### Auto Scaling

Application Auto Scaling target-tracking policies on ECS CPU and memory utilization scale task count between configured minimum and maximum. Scale-out occurs within 5 minutes of threshold breach (FR-016, NFR-002). Scale-in is subject to a cooldown period to avoid oscillation.

### Health Checks

Two independent health check layers ensure failed tasks do not receive traffic: ALB target group HTTP health check (active polling), and ECS container health check (`HEALTHCHECK` directive in Dockerfile or task definition override). A task must pass both to be considered healthy. The combination prevents a task that is running but unresponsive from remaining in service.

### Deployment Circuit Breaker

The ECS deployment circuit breaker monitors new task health during rolling updates. If a configured number of consecutive health check failures occur for new tasks, the circuit breaker halts the deployment and reverts the service to the prior task definition revision. No manual intervention is required (FR-033, OPS-005).

---

## 10. Scalability Strategy

### Horizontal Scaling

ECS Fargate is the primary horizontal scaling axis. Tasks are stateless; scaling out adds copies without coordination overhead. Target tracking auto scaling responds to CPU and memory signals. The statelessness assumption is enforced architecturally: no local disk writes for persistent data, session state in ElastiCache Redis, database connections made fresh (or via a connection pool with bounded size) per task (FR-016, NFR-002).

### Vertical Scaling

Task CPU and memory are declared in the task definition. Vertical scaling requires a new task definition revision and a rolling deployment. RDS instance class changes require a maintenance window or Multi-AZ failover. Vertical scaling in CloudWalker v1 is a deliberate, planned change, not an automatic response.

### Auto Scaling Policies

Target tracking on ECSServiceAverageCPUUtilization with a defined target percentage. Scale-out threshold should be set conservatively (e.g., 60% CPU) to allow headroom before tasks become saturated. Scale-in uses a cooldown period (300 seconds default) to prevent thrashing. Min/max task counts are environment-specific Terraform variables.

### Stateless Compute

ECS Fargate tasks have ephemeral local storage. Persistent data lives in RDS (authoritative) and ElastiCache (cache). Session data lives in Redis. No task-local state means any task can be terminated and replaced without user impact beyond the request-in-flight.

### State Management

RDS handles persistent relational state. ElastiCache handles session and cache state. The separation of stateless compute from stateful data allows the compute tier to scale independently of the data tier. The data tier scales via ElastiCache node size upgrade (cache) and RDS instance class upgrade or read replica addition (read scaling — a v2 addition).

### Database Scaling

Read offloading via ElastiCache reduces RDS read pressure for cacheable queries. RDS write throughput is bounded by the single-primary architecture in v1. High-write workloads approaching RDS limits require architectural changes (read replicas for read distribution, application-level sharding, or migration to a horizontally scalable store) that are explicitly out of v1 scope.

### Caching Strategy

Application code is responsible for cache key design, TTL selection, and cache invalidation logic. CloudWalker provisions the ElastiCache infrastructure; it does not define application-level caching policy. Operators should monitor `CacheHitRate`, `Evictions`, and `CurrConnections` to assess whether cache configuration is appropriate for the workload.

---

## 11. Observability Architecture

### CloudWatch Logs

ECS application logs: structured JSON output from containers via `awslogs` driver. Log group per service/environment. Retention per OPS-003 (application: 30 days, access logs: 90 days, audit logs: 1 year). Metric filters extract application-level signals (error counts, request latencies) from structured log output. VPC Flow Logs written to a dedicated log group for network forensics.

### CloudWatch Metrics

Native metrics from ALB (`RequestCount`, `HTTPCode_*`, `TargetResponseTime`, `HealthyHostCount`), ECS (`CPUUtilization`, `MemoryUtilization`), RDS (`CPUUtilization`, `DatabaseConnections`, `FreeStorageSpace`, `ReadLatency`, `WriteLatency`), ElastiCache (`CurrConnections`, `ReplicationLag`, `Evictions`, `CacheHits`), CloudFront (`Requests`, `4xxErrorRate`, `5xxErrorRate`, `BytesDownloaded`). Custom application metrics via `PutMetricData` or metric filters.

### CloudWatch Dashboards

Operational dashboard aggregating key metrics from all components in a single view. Enables an on-call engineer to assess platform health at a glance without navigating individual service consoles.

### CloudWatch Alarms and SNS

Alarms defined per FR-036 on all key metrics. Alarm state transitions publish to SNS. SNS distributes to severity-appropriate endpoints: critical (PagerDuty), warning (Slack), informational (email). Operators receive actionable alerts with links to relevant dashboards and runbooks.

### X-Ray Distributed Tracing

X-Ray daemon runs as a sidecar container in the ECS task or as a standalone daemon. The application uses the X-Ray SDK to create segments and subsegments for each request. The X-Ray service map shows the ALB → ECS → RDS/ElastiCache call graph with latency and error annotations at each node. Sampling rules control trace volume to balance observability with cost.

### Athena for ALB Log Analysis

ALB access logs in S3 are queryable via an Athena table with schema matching the ALB log format (FR-040). Use cases: WAF rule tuning (query blocked vs allowed requests by user agent, IP, path), security forensics (query all requests from a suspect IP in a time window), capacity planning (query request rates by hour and path).

### CloudTrail

Management event trail covering all API calls in us-east-1. Stored in S3 with SSE-KMS and 1-year minimum retention (COMP-001, COMP-005). CloudTrail events are the authoritative record of "who changed what and when" for infrastructure. Every Terraform apply run is recorded as a series of CloudTrail events attributed to the GitHub Actions OIDC role.

### AWS Config

Config recorder captures resource configuration snapshots on change. Config rules evaluate compliance continuously — not just at deploy time. Provides evidence that security controls (encryption, tagging, no public S3 buckets, no unrestricted security groups) remain in effect over time, not only at the moment Terraform applied them (COMP-002).

### GuardDuty and Security Hub

GuardDuty operates continuously on CloudTrail, VPC Flow Logs, and DNS logs. Findings appear in Security Hub alongside Config rule violations and Inspector findings. Security Hub evaluates against AWS Foundational Security Best Practices. Operators review the Security Hub posture as part of regular operational hygiene, not only in response to incidents (COMP-003, COMP-004).

### Operational Workflow

Day-to-day: CloudWatch Dashboard → Alarms → SNS → Slack/PagerDuty. Incident investigation: CloudWatch Logs (application logs) + X-Ray (trace) + ALB Athena (access pattern) + CloudTrail (API calls) + GuardDuty findings. Compliance review: Security Hub posture + Config compliance report + CloudTrail audit.

---

## 12. Failure Scenarios

| Component | Failure | Impact | Mitigation | Recovery |
|---|---|---|---|---|
| CloudFront | Distribution-level outage | All user traffic fails; no path to ALB | Managed AWS service; SLA >99.99%. Cached content served from edge during partial failures. | AWS-managed recovery. No operator action available. |
| ALB | Node failure in one AZ | ALB routes to surviving AZ nodes. No application impact under normal load. | ALB spans both AZs. Managed service. | Automatic. AWS replaces failed nodes. |
| ECS Task | Individual task failure | ALB deregisters failed task from target group. Remaining tasks absorb load. ECS scheduler replaces failed task. | Health checks detect failure. ECS maintains desired count. | Automatic replacement within NFR-015 RTO (5 min). |
| AZ Failure | Full us-east-1a or us-east-1b outage | Tasks in failed AZ lost. RDS/Redis failover triggered. NAT Gateway in failed AZ unavailable. | Multi-AZ placement. Per-AZ NAT. RDS Multi-AZ. | ECS scales in surviving AZ. RDS promotes standby (~60 sec). Redis promotes replica. Surviving AZ's NAT unaffected. |
| NAT Gateway Failure | Single NAT Gateway unavailable | Outbound internet access fails for the affected AZ's private app subnet. VPC endpoint traffic is unaffected. | Per-AZ NAT design isolates failure to one AZ. VPC endpoints provide AWS service access without NAT. | ECS tasks in affected AZ lose internet egress. AWS-managed NAT recovery. Consider task migration to surviving AZ. |
| RDS Primary Failure | Primary instance failure | Database writes unavailable. Application returns errors until failover completes. | Multi-AZ standby. AWS-managed failover. | AWS promotes standby (~60 sec). Application reconnects via retry logic. NFR-016 RTO: 10 min. |
| ElastiCache Redis Failure | Primary node failure | Cache unavailable. All reads fall through to RDS. Performance degrades; RDS load increases. Data not lost (Redis is cache, not system of record). | Replica in separate AZ. Automatic failover to replica. | Cache failover completes. Application reconnects. Cache warms organically. |
| Secrets Manager Unavailability | Service endpoint unavailable | New ECS tasks fail to start (secret injection fails at task launch). Running tasks unaffected. | VPC Interface Endpoint reduces blast radius vs internet dependency. | Task launch retries resume when Secrets Manager recovers. No running task impact. |
| Terraform Apply Failure | Partial infrastructure apply | Infrastructure in inconsistent intermediate state. Some resources at new desired state, others at prior state. | S3 state versioning. Manual runbook (FR-034, DR-006). | Stop pipeline. Assess partial state. Revert source via `git revert`. Re-apply to reconcile. Manual judgment required. |
| GitHub Actions Failure | Pipeline unavailable | New deployments and infrastructure changes cannot be applied. Running infrastructure unaffected. | Platform serving continues independently of pipeline. Secrets rotation and ECS auto scaling continue. | Pipeline-level recovery (GitHub-managed). Emergency changes via documented break-glass direct Terraform apply with full audit trail. |
| Internet Failure | Regional or provider internet outage | User traffic cannot reach CloudFront or Route 53. ECS tasks lose NAT egress. VPC endpoint traffic unaffected. | Outside platform control. CloudFront edge caching provides partial mitigation for cached assets. | Recover when internet connectivity restores. No platform-side remediation available. |

---

## 13. Design Tradeoffs

| Decision | Alternative Considered | Choice | Rationale |
|---|---|---|---|
| ECS Fargate vs EKS | Kubernetes via EKS | ECS Fargate | ECS satisfies container orchestration requirements at substantially lower operational overhead. EKS requires cluster node management, Kubernetes version upgrades, CNI plugin selection, and in-cluster service account configuration. For a single-service v1 architecture, EKS adds complexity without proportional benefit. EKS is documented as a v2 option. |
| Terraform vs CloudFormation | AWS CloudFormation | Terraform | Terraform is provider-agnostic, supports a larger module ecosystem, and is more widely adopted in the open-source infrastructure community. CloudWalker targets open-source adoption; Terraform lowers the barrier to contribution. CloudFormation's deeper AWS integration (Change Sets, drift detection) does not outweigh community reach and module ecosystem for this use case. |
| ElastiCache Redis vs No Cache | Direct RDS reads only | ElastiCache Redis | Redis reduces RDS read pressure for cacheable queries and provides a session store that allows ECS tasks to remain stateless. The architectural benefit (stateless tasks, RDS offloading) justifies the operational cost of a second data tier. Cache misses fall through to RDS gracefully; Redis is not on the critical write path. |
| CloudFront vs Direct ALB | Publicly accessible ALB | CloudFront | CloudFront provides TLS termination at the edge (reduced origin TLS overhead), global caching, and the WAF attachment point. Direct ALB access eliminates caching, moves WAF to the ALB (higher latency for blocked requests), and exposes the ALB IP to attackers. CloudFront also enables the origin verification header mechanism that prevents direct ALB bypass. |
| Rolling Deployments vs Blue/Green | CodeDeploy Blue/Green with separate target group | ECS Rolling Update | Rolling deployments satisfy the zero-downtime requirement (NFR-017) with no additional infrastructure (no second target group or CodeDeploy configuration). Blue/Green with CodeDeploy provides a cleaner traffic switch and instant rollback but requires a second target group, CodeDeploy configuration, and more complex pipeline integration. Deferred to v2. |
| Single Region vs Multi-Region | Active/Active across two regions | Single Region (us-east-1) | Multi-region Active/Active requires data replication strategy, Route 53 latency routing, and conflict resolution at the application layer. These concerns are out of scope for v1. Multi-AZ within us-east-1 provides the required 99.9% availability SLA. Multi-region is a v2 roadmap item. |
| NAT Gateway vs NAT Instance | Self-managed EC2 NAT instance | NAT Gateway | NAT Instances require OS patching, instance sizing, and failover scripting. NAT Gateway is a managed, highly available service with no operational overhead. NAT Instance cost savings are insufficient to justify the operational complexity. |
| Remote State vs Local State | Local `terraform.tfstate` | Remote State (S3 + DynamoDB) | Local state is incompatible with team collaboration (no locking, no shared access) and pipeline execution (state is not persisted between pipeline runs). Remote state with DynamoDB locking is required for any multi-user or pipeline-driven Terraform workflow. |
| GitHub Actions vs Jenkins | Self-hosted Jenkins | GitHub Actions | GitHub Actions requires no separate CI infrastructure to operate. OIDC federation support is native. For an open-source project where contributors use GitHub, GitHub Actions provides the lowest barrier to contribution. Jenkins provides more control over runner infrastructure but adds operational overhead that is not justified by v1 requirements. |

---

## 14. Architectural Constraints

### Single Region

CloudWalker v1 operates exclusively in us-east-1. All resources are deployed in this region. Route 53 and CloudFront are global services but their origin and distribution configurations reference us-east-1 resources. Multi-region deployment is explicitly out of scope (01-vision.md Section 6).

### AWS Only

All infrastructure is AWS-native. No multi-cloud or hybrid dependencies. This constraint is intentional: it allows the architecture to use AWS-native features (IAM, VPC endpoints, Secrets Manager rotation, RDS Multi-AZ, ECS Fargate) without abstraction layers. Adopting CloudWalker on another cloud provider would require a significant redesign.

### Terraform Only

Infrastructure provisioning is exclusively via Terraform. No CDK, CloudFormation, Pulumi, or console click-ops. This constraint enables the reproducibility, auditability, and pipeline integration that are core to CloudWalker's design philosophy. Third-party Terraform providers (beyond the AWS provider) are not used in v1.

### GitHub Actions

CI/CD pipeline is exclusively GitHub Actions. Operators using other CI systems (GitLab CI, CircleCI, Jenkins) cannot adopt the pipeline as-is and would need to re-implement the twelve-stage flow in their CI system, using the GitHub Actions YAML as a reference specification. The OIDC federation is configured for GitHub's OIDC provider; other CI systems would require separate OIDC or IAM credential configuration.

### Open Source

CloudWalker is a publicly accessible repository. The architecture must assume that the repository contents — including Terraform code, pipeline definitions, and documentation — are publicly readable. No secrets, credentials, account IDs, or environment-specific values may be committed to the repository. All sensitive configuration flows via Terraform variables (`.tfvars` files, not committed) and CI/CD environment secrets.

### Cost Constraints

v1 targets a production-viable architecture without assuming enterprise budget. NAT Gateways (approximately $32/month each plus data transfer), RDS Multi-AZ, and ElastiCache are cost-significant line items. The architecture provides variable toggles to disable second NAT Gateway and Multi-AZ options for dev and staging environments (NFR-023). Production configurations should not disable HA features.

### Operational Constraints

CloudWalker is operated by a small team without dedicated NOC. Observability and automation are designed to reduce toil: automatic ECS rollback, automatic health checks, SNS alerting to Slack/PagerDuty, and defined runbooks. The architecture avoids components that require continuous manual tuning (e.g., self-managed Kubernetes, self-managed Jenkins).

### Compliance Constraints

CloudTrail, Config, GuardDuty, and Security Hub are enabled as baseline compliance controls (COMP-001 through COMP-004). The architecture does not target a specific compliance framework (SOC2, PCI-DSS, HIPAA) in v1, but the controls provisioned are necessary preconditions for those certifications. Teams adopting CloudWalker for regulated workloads must evaluate additional controls beyond what v1 provides.

---

## 15. Future Architecture

### Multi-Region Active/Passive (Route 53 Failover)

v2 near-term: Add a passive standby region (e.g., us-west-2) with RDS read replica promoted to primary on failover. Route 53 health-check-based routing switches traffic to the standby region if the primary region health check fails. This reduces RTO from "operator-initiated" to "automatic within Route 53 health check interval." Requires careful data consistency strategy during failover.

### Multi-Region Active/Active

v2 longer-term: Full active/active across two regions with Route 53 latency routing. Requires a data replication and conflict resolution strategy that is application-specific. Global DynamoDB or Aurora Global Database are candidate solutions depending on data model. This is a significant architectural uplift.

### EKS (Optional)

v2: If the application evolves to a multi-service microservices architecture or requires Kubernetes-native tooling (custom operators, Helm charts, network policies), the compute module can be replaced with an EKS module without modifying the networking, security, or observability modules. The modular Terraform structure is designed with this transition in mind.

### GitOps and ArgoCD

v2: Replace push-based ECS deployment with a pull-based GitOps workflow using ArgoCD. ArgoCD monitors the Git repository and reconciles the running state to match the declared state. This provides continuous drift detection and reconciliation at the application level, complementing the infrastructure-level drift detection at the Terraform level.

### OpenTelemetry, Prometheus, Grafana

v2: Replace or augment CloudWatch with an OpenTelemetry-based observability stack. ECS tasks emit OTLP traces and metrics to an OpenTelemetry Collector. Traces go to AWS X-Ray or a self-managed Jaeger instance. Metrics go to a managed Prometheus (Amazon Managed Service for Prometheus) and Grafana (Amazon Managed Grafana). This provides richer, more queryable observability at the cost of operational complexity.

### Service Mesh (AWS App Mesh)

v2: If inter-service mTLS, traffic shaping, or advanced observability of service-to-service communication is required, AWS App Mesh can be introduced without changing the network topology. App Mesh sidecar proxies (Envoy) are added to ECS task definitions. Evaluated when inter-service communication patterns are established.

### Cross-Account and AWS Organizations

v2: Separate AWS accounts per environment (dev, staging, production) using AWS Organizations with an AWS Control Tower landing zone. This provides stronger isolation between environments than Terraform workspace separation in a single account. Cross-account ECS image pull from a central ECR registry and cross-account Secrets Manager access via resource-based policies are the primary implementation considerations.

---

## 16. Architecture Summary

### Architecture Philosophy

CloudWalker v1 is a production-baseline, not a proof of concept. Every design decision — Multi-AZ placement, per-AZ NAT, defense-in-depth ingress security, immutable image tags, automatic deployment rollback, secrets rotation — reflects the principle that production concerns are addressed from day one rather than retrofitted. The platform accepts higher initial setup complexity in exchange for predictable operational behavior and a minimal gap between staging and production environments.

The architecture is deliberately conservative: ECS over EKS, rolling deployments over blue/green, CloudWatch over a full observability stack. Each decision trades advanced capability for reduced operational surface area. The v2 roadmap documents the deliberate expansion path as requirements mature.

### Strengths

Defense-in-depth security with no single bypassable control. Multi-AZ HA with no cross-AZ single points of failure in the critical path. Fully reproducible infrastructure from Terraform source with zero manual steps. Automatic ECS deployment rollback without operator intervention. Comprehensive observability from day one. Modular Terraform structure enabling partial adoption and isolated module replacement.

### Known Limitations

Terraform apply is not atomic — partial failures require manual recovery. Single region is a hard constraint for v1; a regional AWS outage affects the entire platform. RDS is a single write primary; high-write workloads approaching instance limits cannot scale out the write path without architectural changes. ECS rolling deployments have a longer traffic switchover window than blue/green; this is acceptable for the v1 zero-downtime requirement but may not satisfy very strict canary requirements. CloudWatch as the sole observability backend has query limitations compared to purpose-built systems like Prometheus or OpenSearch; this is acceptable at v1 log and metric volumes.

### Future Evolution

The architecture is designed to evolve toward multi-region, GitOps-managed deployments with richer observability and potentially EKS-based compute, without requiring a ground-up redesign. The modular Terraform structure, the separation of networking/compute/data/security/observability modules, and the documented v2 roadmap provide a clear path forward. Each v2 item should be implemented as an explicit Architecture Decision Record that updates this document before implementation begins.

---

*This document is version-controlled. Changes to the architecture must be reflected here before implementation proceeds. Discrepancies between this document and the Terraform implementation are treated as implementation defects.*

| Version | Date | Author | Summary |
|---|---|---|---|
| 1.0.0 | 2026-07-06 | CloudWalker Core Team | Initial system architecture document |
