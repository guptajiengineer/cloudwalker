# CloudWalker Network Architecture Design

**Project:** CloudWalker
**Document:** docs/04-network-design.md
**Version:** 1.0.0
**Status:** Active
**Owner:** CloudWalker Core Team
**Last Updated:** 2026-07-11

---

## Table of Contents

1. [Purpose](#1-purpose)
2. [Network Design Goals](#2-network-design-goals)
3. [AWS Region Layout](#3-aws-region-layout)
4. [VPC Design](#4-vpc-design)
5. [IP Addressing Plan](#5-ip-addressing-plan)
6. [Subnet Design](#6-subnet-design)
7. [Route Table Design](#7-route-table-design)
8. [Internet Connectivity](#8-internet-connectivity)
9. [NAT Gateway Design](#9-nat-gateway-design)
10. [VPC Endpoints](#10-vpc-endpoints)
11. [Security Groups](#11-security-groups)
12. [Network ACL Design](#12-network-acl-design)
13. [DNS Architecture](#13-dns-architecture)
14. [End-to-End Traffic Flow](#14-end-to-end-traffic-flow)
15. [East-West Traffic](#15-east-west-traffic)
16. [North-South Traffic](#16-north-south-traffic)
17. [Network Security Model](#17-network-security-model)
18. [Failure Scenarios](#18-failure-scenarios)
19. [Network Performance](#19-network-performance)
20. [Cost Optimization](#20-cost-optimization)
21. [Network Constraints](#21-network-constraints)
22. [Future Enhancements](#22-future-enhancements)
23. [Network Summary](#23-network-summary)

---

## 1. Purpose

This document defines the complete network architecture for the CloudWalker platform running on AWS. It is written for experienced cloud network engineers and serves as the authoritative specification for every networking decision in the platform — from VPC CIDR allocation through security group rule design to traffic flow across every hop in the request path.

### Relationship with Prior Documents

This document operationalizes the networking decisions established in:

- **docs/01-vision.md** — defines the requirement that all compute runs in private subnets, all ingress passes through CloudFront and WAF, no direct internet exposure exists for application or data resources, and security is structural rather than configurable.
- **docs/02-requirements.md** — specifies exact CIDRs (NET-001), subnet tiering (NET-002), route table isolation (NET-003), Internet Gateway singularity (NET-004), NAT AZ affinity (NET-005), VPC endpoint coverage (NET-006), traffic flow enforcement (NET-007), and DNS architecture (NET-008 through NET-010), along with security requirements (SEC-008 through SEC-015) that directly constrain networking decisions.
- **docs/03-system-architecture.md** — defines the eight-subnet layout, three-tier security boundary model, specific security group rules, VPC endpoint inventory, and the role of each network component in the end-to-end request path.
- **Architecture Diagram** — provides the canonical visual representation of the subnet layout, route table associations, and traffic flow that this document formalizes.

No networking decision in this document deviates from or contradicts any of the above. Where this document adds specificity (port numbers, protocol details, security group rule direction), it is additive elaboration, not a redesign.

### Network Design Principles

- **Defense in depth**: no single network control protects any resource; every resource is protected by a stack of controls (CloudFront prefix list → WAF header → ALB listener rule → security group → subnet isolation → route table).
- **Least privilege at every layer**: route tables permit only the flows each subnet tier requires; security groups permit only the protocol/port/source combinations each resource requires.
- **AZ isolation**: every design decision avoids creating cross-AZ dependencies that would allow a single AZ failure to cascade into a full outage.
- **Private by default**: any resource that does not need internet exposure does not receive it — not via a public subnet, not via a public IP, and not via a permissive security group rule.
- **AWS-native controls**: the design uses AWS-managed prefix lists, VPC endpoints, and managed NAT Gateways rather than self-managed equivalents, eliminating operational overhead without sacrificing control.

---

## 2. Network Design Goals

### High Availability

Every network component in the critical path — Internet Gateway, NAT Gateways, ALB nodes, subnet ENIs — is either intrinsically multi-AZ (IGW, ALB) or deployed with AZ-redundant counterparts (NAT Gateway A and B). A single AZ outage removes no more than 50% of compute capacity and triggers automatic failover in stateful tiers. Per-AZ NAT Gateways eliminate the cross-AZ dependency that would otherwise make a single NAT Gateway a network-layer SPOF. This design satisfies the 99.9% monthly uptime target defined in NFR-001.

### Isolation

Three distinct subnet tiers — public, private application, private database — enforce hard network boundaries between the internet-facing load balancing tier, the compute tier, and the data tier. A misconfigured ECS task cannot reach the database directly without traversing a security group boundary; a database instance cannot initiate connections to the internet because its route table contains no external route. Isolation is enforced at the routing layer, not just the security group layer, providing defense-in-depth.

### Least Privilege

Every route table contains only the routes required for its subnet tier's function. Every security group contains only the rules required for its resource's function. No security group opens `0.0.0.0/0` inbound except the ALB on ports 80 and 443 from the CloudFront managed prefix list, not from the general internet. Least privilege is enforced as a structural property of the network, not a configuration option.

### Fault Isolation

Subnet tiers and per-AZ route tables create fault domains that contain blast radius. A NAT Gateway failure in AZ A does not affect egress for AZ B tasks. A misconfigured private DB route table cannot accidentally route database subnet traffic to the internet because no such route exists. Route tables are the network-layer circuit breaker.

### Scalability

The VPC CIDR 10.0.0.0/16 provides 65,536 addresses, with only 2,048 addresses (8 × /24) currently allocated. The remaining address space supports adding additional subnet tiers, new AZs, or expanded CIDR blocks for future workloads without VPC replacement. ECS task count scaling is handled by the 251 usable hosts per /24 private app subnet — well in excess of expected task counts.

### Low Latency

Per-AZ NAT routing and VPC endpoints eliminate unnecessary cross-AZ hops for both internet-bound and AWS service traffic. CloudFront edge PoPs terminate TLS close to the client, reducing round-trip time before requests reach origin. Interface endpoint ENIs in private subnets provide AWS API access with sub-millisecond additional latency compared to internet-routed calls.

### Cost Optimization

VPC Interface Endpoints for ECR, Secrets Manager, CloudWatch Logs, SSM, and KMS — and the S3 Gateway Endpoint — eliminate NAT Gateway data processing charges for all AWS service API calls from ECS tasks. Cross-AZ data transfer charges are minimized by routing each AZ's NAT traffic through the AZ-local NAT Gateway rather than a single shared gateway. CloudFront reduces origin data transfer volume via edge caching.

### Operational Simplicity

AWS-managed components (NAT Gateway, ALB, VPC endpoints) require no OS patching, no instance sizing decisions, and no failover scripting. The network topology is declared entirely in Terraform and can be rebuilt from scratch with `terraform apply`. Route tables and security group rules are explicit and auditable — no implicit routing policies, no stateful rule accumulation.

### Security

Network security is layered and non-bypassable. Internet traffic passes through CloudFront (TLS termination, WAF inspection), then the ALB (prefix list enforcement, header validation), before reaching ECS tasks in private subnets. Data tier resources are reachable only from the ECS task security group on explicit ports. VPC Flow Logs record all ENI-level traffic for forensic analysis. This design satisfies SEC-008 through SEC-015 in its structural properties, not through post-deployment configuration.

---

## 3. AWS Region Layout

### Selected Region

CloudWalker v1.0 deploys exclusively to **us-east-1 (N. Virginia)**. This region was selected as the primary deployment target in docs/01-vision.md and docs/02-requirements.md (FR-002). All VPC resources, compute, and data tier components reside in us-east-1. Route 53 and CloudFront are global services with no regional constraint; ACM certificates for CloudFront must be provisioned in us-east-1 regardless of where other certificates are issued.

### Availability Zones

CloudWalker uses exactly two Availability Zones:

| AZ Identifier | AWS AZ Name | Role |
|---|---|---|
| AZ A | us-east-1a | Primary compute, NAT Gateway A, RDS Primary, ElastiCache Primary |
| AZ B | us-east-1b | Redundant compute, NAT Gateway B, RDS Standby, ElastiCache Replica |

### AZ Selection Strategy

Two AZs were selected over three to balance high availability against cost and complexity. Two AZs satisfy the 99.9% monthly availability target (NFR-001) for a single-region architecture. A third AZ would add a third NAT Gateway ($32/month + data), a third set of VPC endpoint ENIs, and additional ECS subnet placement — cost increases that are not justified by the marginal improvement in availability for a single-region design. Multi-AZ expansion to three zones is addressed in the Future Enhancements section.

### Single Region Design

CloudWalker v1.0 is a single-region architecture by design (01-vision.md Section 6). The explicit rationale is that multi-region Active/Active requires a data replication strategy, Route 53 latency routing, and conflict resolution at the application layer that are out of scope for v1. Single-region Multi-AZ deployment within us-east-1 provides the 99.9% SLA with substantially lower operational complexity.

### Future Multi-Region Strategy

v2 targets Active/Passive with Route 53 failover routing to a standby region (us-west-2 candidate). This does not require redesigning the network topology documented here; the same VPC architecture would be replicated in the standby region with a different CIDR range to support Transit Gateway or VPC Peering if cross-region private connectivity is later required.

### Failure Domains

Within us-east-1, the platform's failure domains are:

- **AZ failure**: affects all resources in one AZ (ECS tasks in one subnet, one NAT Gateway, one RDS instance — primary or standby). The surviving AZ continues serving with automatic failover for stateful components.
- **VPC boundary**: all CloudWalker resources share a single VPC. There is no cross-VPC dependency, eliminating VPC peering or Transit Gateway as failure vectors in v1.
- **Regional failure**: a full us-east-1 outage affects the entire platform. There is no failover path in v1; this is an accepted constraint documented in 03-system-architecture.md Section 14.

---

## 4. VPC Design

### VPC

A single VPC is provisioned in us-east-1 for all CloudWalker resources. The VPC is the outermost network isolation boundary. Every AWS resource in the CloudWalker stack — ECS tasks, ALB, RDS, ElastiCache, NAT Gateways, VPC endpoint ENIs — resides inside this VPC. Route 53 and CloudFront are global AWS services that operate outside the VPC; they communicate with the ALB, which is the VPC entry point for inbound application traffic.

### CIDR

```
VPC CIDR: 10.0.0.0/16
```

This block provides 65,536 addresses. Current allocation uses 8 × /24 blocks (2,048 addresses, 3.1% of the VPC space). The remaining address space is available for future subnet expansion without CIDR modification or VPC replacement. The 10.0.0.0/16 CIDR satisfies FR-002 and NET-001.

### DNS Support

`enableDnsSupport = true` is required. This setting enables the Route 53 Resolver (formerly AmazonProvidedDNS) within the VPC, which is necessary for:

- VPC Interface Endpoint private DNS resolution — endpoint domain names resolve to the ENI private IPs within the VPC rather than public AWS service endpoints.
- RDS and ElastiCache endpoint hostname resolution within private subnets.
- ECS task hostname resolution for inter-service communication.

### DNS Hostnames

`enableDnsHostnames = true` is required. This setting assigns AWS-generated DNS hostnames to EC2 instances and ENIs with public IPs. While ECS Fargate tasks have no public IPs, this setting is a prerequisite for Interface Endpoint private DNS to function correctly. Without it, VPC endpoint DNS override does not take effect and ECS tasks would attempt to resolve AWS service endpoints via the public internet.

### Flow Logs

VPC Flow Logs are enabled and deliver to a dedicated CloudWatch Logs log group (`/cloudwalker/<environment>/vpc-flow-logs`). Flow log configuration:

- **Traffic type**: ALL (accepted and rejected)
- **Format**: Default AWS format capturing source/destination IP, port, protocol, action, and bytes
- **Retention**: 30 days (per OPS-003 application log policy)
- **IAM role**: dedicated `cloudwalker-<env>-flow-logs-role` with `logs:CreateLogGroup`, `logs:CreateLogStream`, `logs:PutLogEvents` scoped to the log group ARN

Flow Logs are the network forensics input for GuardDuty threat detection (COMP-003) and incident investigation workflows. They provide evidence of security group rule effectiveness and are required for demonstrating that private subnet isolation holds under actual traffic conditions.

### VPC Limits

CloudWalker operates well within default VPC service limits:

| Resource | Limit (Default) | CloudWalker Usage |
|---|---|---|
| VPCs per region | 5 | 1 |
| Subnets per VPC | 200 | 8 |
| Security groups per VPC | 500 | 5 |
| Route tables per VPC | 200 | 4 |
| Internet Gateways per VPC | 1 | 1 |
| NAT Gateways per AZ | 5 | 1 per AZ |
| VPC Endpoints per VPC | 50 | 8 |

### Expansion Strategy

Future expansion within the existing VPC follows a structured CIDR carving approach. The /16 parent block is divided logically by tier:

- `10.0.0.0/20` — public tier (reserved, currently using 10.0.1.0/24, 10.0.2.0/24)
- `10.0.10.0/20` — private application tier (reserved, currently using 10.0.10.0/24, 10.0.20.0/24)
- `10.0.100.0/20` — private database tier (reserved, currently using 10.0.100.0/24 through 10.0.130.0/24)
- `10.0.200.0/20` — reserved for future tiers (management, monitoring, additional AZs)

### Future CIDR Growth

If a third AZ is added in v2, the pattern extends naturally: Public Subnet C1 (10.0.3.0/24), Private App Subnet C2 (10.0.30.0/24), Private DB Subnets C3/C4 (10.0.140.0/24, 10.0.150.0/24). No CIDR modifications to existing subnets are required.

---

## 5. IP Addressing Plan

All subnets are /24 blocks. AWS reserves 5 addresses per subnet (network address, VPC router, DNS resolver, future use × 2, broadcast), leaving **251 usable host addresses** per subnet.

| Subnet Name | CIDR | Availability Zone | Tier | Purpose | Usable Hosts | Resources Placed | Future Expansion |
|---|---|---|---|---|---|---|---|
| Public Subnet A1 | 10.0.1.0/24 | us-east-1a | Public | Internet-facing DMZ — AZ A | 251 | ALB nodes (AWS-managed), NAT Gateway A (single ENI) | Additional internet-facing managed services |
| Public Subnet B1 | 10.0.2.0/24 | us-east-1b | Public | Internet-facing DMZ — AZ B | 251 | ALB nodes (AWS-managed), NAT Gateway B (single ENI) | Additional internet-facing managed services |
| Private App Subnet A2 | 10.0.10.0/24 | us-east-1a | Private App | ECS Fargate compute — AZ A | 251 | ECS task ENIs (one per task), VPC endpoint ENIs | Additional ECS services, Lambda ENIs |
| Private App Subnet B2 | 10.0.20.0/24 | us-east-1b | Private App | ECS Fargate compute — AZ B | 251 | ECS task ENIs (one per task), VPC endpoint ENIs | Additional ECS services, Lambda ENIs |
| Private DB Subnet A3 | 10.0.100.0/24 | us-east-1a | Private DB | RDS PostgreSQL primary | 251 | RDS primary instance ENI | RDS read replicas, additional DB engines |
| Private DB Subnet A4 | 10.0.110.0/24 | us-east-1a | Private DB | ElastiCache Redis primary | 251 | ElastiCache primary node ENI | ElastiCache cluster shards |
| Private DB Subnet B3 | 10.0.120.0/24 | us-east-1b | Private DB | RDS PostgreSQL standby (Multi-AZ) | 251 | RDS standby instance ENI | RDS read replicas |
| Private DB Subnet B4 | 10.0.130.0/24 | us-east-1b | Private DB | ElastiCache Redis replica | 251 | ElastiCache replica node ENI | ElastiCache cluster shards |

**Reserved address examples within 10.0.10.0/24 (Private App Subnet A2):**

| Address | Purpose |
|---|---|
| 10.0.10.0 | Network address (reserved by AWS) |
| 10.0.10.1 | VPC router (reserved by AWS) |
| 10.0.10.2 | Route 53 Resolver / DNS (reserved by AWS) |
| 10.0.10.3 | Future use (reserved by AWS) |
| 10.0.10.255 | Broadcast (reserved by AWS) |
| 10.0.10.4–10.0.10.254 | 251 usable addresses for ECS task ENIs and VPC endpoint ENIs |

This same structure applies to all eight subnets.

---

## 6. Subnet Design

### Public Subnets

**Subnets:** A1 (10.0.1.0/24, us-east-1a), B1 (10.0.2.0/24, us-east-1b)

Public subnets host the two categories of resources that require inbound internet connectivity: ALB nodes and NAT Gateways. These are both AWS-managed networking components — no application workload runs here. Auto-assign public IP is **enabled** at the subnet level, which is required for NAT Gateway Elastic IP assignment and ALB node IP assignment. ALB nodes receive public IPs but are protected by security group rules that restrict inbound to the CloudFront managed prefix list only — the public IP is not reachable from the general internet on any port except via CloudFront edge nodes.

The public subnets function as the DMZ tier: traffic enters from the internet through the Internet Gateway, hits the ALB, and is forwarded into the private application tier. No application code, container runtime, or data store has any presence in these subnets.

### Private App Subnets

**Subnets:** A2 (10.0.10.0/24, us-east-1a), B2 (10.0.20.0/24, us-east-1b)

Private application subnets host ECS Fargate task ENIs. Auto-assign public IP is **disabled**. Tasks receive RFC 1918 private addresses from the subnet CIDR. Inbound connections to ECS tasks originate exclusively from the ALB security group on the application port. Outbound traffic for internet-bound calls (external API integrations, OS-level TLS handshakes) exits via the AZ-local NAT Gateway. Outbound traffic for AWS service calls (ECR image pull, Secrets Manager, CloudWatch Logs, SSM, KMS) exits via Interface Endpoint ENIs in the same subnets, never touching NAT.

VPC endpoint ENIs for all Interface Endpoints are placed in A2 and B2, providing AZ-redundant access to AWS services from ECS tasks without leaving the private subnet tier.

### Private Database Subnets

**Subnets:** A3 (10.0.100.0/24), A4 (10.0.110.0/24), B3 (10.0.120.0/24), B4 (10.0.130.0/24)

Private database subnets host RDS and ElastiCache instances. These subnets have the most restrictive network posture in the VPC: their route tables contain **only the local VPC route**. There is no NAT Gateway route, no Internet Gateway route, and no VPC endpoint route in these route tables. Data tier resources have no ability to initiate outbound connections outside the VPC — not to the internet, not to AWS services, not anywhere.

An RDS subnet group references A3 and B3. An ElastiCache subnet group references A4 and B4. This separation ensures each data service has its own dedicated pair of AZ-specific subnets, preventing address space exhaustion and maintaining clear audit boundaries.

### Isolation Strategy

Three-tier subnet isolation is enforced at two independent layers:

1. **Route tables**: Private DB subnets have no external route, so even if a security group rule were misconfigured to allow inbound from 0.0.0.0/0, no external traffic could reach these subnets via the network layer.
2. **Security groups**: DB security groups allow inbound only from the ECS task security group on the specific service port (5432 for RDS, 6379 for Redis).

Both controls must be circumvented simultaneously for a data tier breach from an external source. This is defense-in-depth at the network layer.

### Security Boundaries

| Boundary | Enforcement Mechanism | Fails Open? |
|---|---|---|
| Internet → VPC | IGW + CloudFront prefix list on ALB SG | No — ALB SG rejects non-CloudFront sources |
| Public → Private App | No route from public subnet to private app subnet | No — routing is one-directional via ALB |
| Private App → Private DB | Security group rules (port-specific, SG-source) | No — DB SG denies all non-ECS-SG sources |
| Private DB → Internet | No external route in Private DB route tables | No — routing layer prevents any outbound internet path |

### Traffic Rules

- **Public subnets**: receive inbound on 80/443 from CloudFront prefix list (ALB SG); allow outbound to internet (ALB response path back to CloudFront).
- **Private App subnets**: receive inbound on application port from ALB SG; allow outbound to 443 (NAT/VPC endpoints), 5432 (RDS SG), 6379 (Redis SG), and ICMP for health checks.
- **Private DB subnets**: receive inbound only from ECS Task SG on service-specific ports; no outbound internet access.

### Future Expansion

Additional private app subnets for new AZs or workload isolation can be added from the reserved address blocks without modifying existing subnets or route tables. New subnet tiers (e.g., a management tier for bastion access) follow the same tiering model with dedicated route tables.

---

## 7. Route Table Design

CloudWalker uses four distinct route tables enforcing strict traffic flow at the routing layer, per FR-008 and NET-002.

---

### 7.1 Public Route Table

**Associated subnets:** A1 (10.0.1.0/24), B1 (10.0.2.0/24)

| Destination | Target | Reason |
|---|---|---|
| 10.0.0.0/16 | local | All intra-VPC traffic uses AWS local routing |
| 0.0.0.0/0 | Internet Gateway | Default route for all non-VPC traffic to the internet |
| (S3 prefix list) | S3 Gateway Endpoint | Automatically added when S3 Gateway Endpoint is created |

**Traffic flow:** Inbound internet traffic arrives via the IGW and routes to the ALB listener. ALB response traffic routes back via 0.0.0.0/0 to the IGW toward the client. NAT Gateway Elastic IPs use this path for return traffic from ECS task outbound connections.

**Failure impact:** Loss of the Internet Gateway (a managed service with no SPOF) severs all internet connectivity for the VPC. This is a regional-level event. CloudFront edge caching provides partial mitigation for cached assets.

**Security benefits:** The public route table explicitly routes only traffic that must transit the internet. Resources in private subnets are not associated with this route table and cannot be reached via the IGW even if a security group were misconfigured to allow it.

---

### 7.2 Private Route Table — AZ A

**Associated subnets:** A2 (10.0.10.0/24)

| Destination | Target | Reason |
|---|---|---|
| 10.0.0.0/16 | local | All intra-VPC traffic (to ALB, RDS, Redis, VPC endpoints) |
| 0.0.0.0/0 | NAT Gateway A | Outbound internet for ECS tasks (external API calls, package downloads) |
| (S3 prefix list) | S3 Gateway Endpoint | S3 traffic (Terraform state, log delivery) bypasses NAT |

**Traffic flow:** ECS tasks in A2 with internet-bound traffic (e.g., calling a third-party payment API) route 0.0.0.0/0 to NAT Gateway A. AWS service traffic (ECR, Secrets Manager, etc.) routes to VPC endpoint ENIs via the local route on 10.0.0.0/16. RDS and Redis connections route via the local route directly to DB subnet ENIs.

**Failure impact:** NAT Gateway A failure in us-east-1a severs internet egress for ECS tasks in A2. VPC endpoint traffic to AWS services is unaffected (uses local routing). ECS tasks lose external API call capability but retain connectivity to RDS, Redis, and AWS services until NAT Gateway is restored or tasks are rescheduled to AZ B.

**Security benefits:** Private subnet with no IGW route. Even with a security group misconfiguration, no external host can initiate a connection to an ECS task ENI — the IGW would not route the inbound packet because there is no public IP on the ENI and no route table association linking this subnet to the IGW.

---

### 7.3 Private Route Table — AZ B

**Associated subnets:** B2 (10.0.20.0/24)

| Destination | Target | Reason |
|---|---|---|
| 10.0.0.0/16 | local | All intra-VPC traffic |
| 0.0.0.0/0 | NAT Gateway B | Outbound internet for ECS tasks in AZ B |
| (S3 prefix list) | S3 Gateway Endpoint | S3 traffic bypasses NAT |

**Traffic flow and failure impact:** Identical to AZ A table, but routed through NAT Gateway B in Public Subnet B1. An AZ B failure takes down NAT Gateway B; AZ A NAT and ECS tasks are unaffected.

**Security benefits:** Identical to AZ A. The existence of separate per-AZ route tables ensures that the failure or misconfiguration of one AZ's routing does not cascade into the other.

---

### 7.4 Private Database Route Table

**Associated subnets:** A3 (10.0.100.0/24), A4 (10.0.110.0/24), B3 (10.0.120.0/24), B4 (10.0.130.0/24)

| Destination | Target | Reason |
|---|---|---|
| 10.0.0.0/16 | local | Intra-VPC connections only (ECS tasks to RDS/Redis) |

**No additional routes exist in this table.** There is no 0.0.0.0/0 route to the NAT Gateway or Internet Gateway. This is a hard requirement per FR-005, NET-003, and SEC-013.

**Traffic flow:** ECS tasks in A2/B2 connect to RDS at its endpoint hostname, which resolves to the RDS ENI in A3 or B3 via VPC DNS. This traffic uses the local VPC route. Return traffic follows the same local path. RDS replication traffic between A3 (primary) and B3 (standby) is AWS-managed and uses internal replication paths within the AWS managed network, not through these route tables.

**Failure impact:** There is no external route to fail. This route table is maximally simple and resistant to misconfiguration. A route table change that accidentally added an IGW or NAT route would be detected by Terraform plan drift detection (NFR-019) and by AWS Config rules.

**Security benefits:** The absence of external routes is a network-layer enforcement of data tier isolation that operates independently of security groups. Even in a scenario where all security group rules on RDS were deleted (leaving RDS with `0.0.0.0/0` inbound), no host outside the VPC could reach the RDS ENI because the route table provides no path from any internet-facing resource to the private DB subnets. This is the critical second layer of the defense-in-depth model for the data tier.

---

## 8. Internet Connectivity

### Internet Gateway

The VPC has exactly one Internet Gateway attached, per NET-004. The IGW is an AWS-managed, horizontally-scaled, redundant VPC component with no bandwidth constraint and no single point of failure. It is not an EC2 instance; it has no IP address and does not appear in security group rules.

### Purpose

The IGW performs two functions in CloudWalker:

1. **Inbound path**: Routes internet-originated traffic (from CloudFront edge nodes via the public internet) to the ALB nodes in public subnets A1 and B1.
2. **Outbound path**: Routes return traffic from NAT Gateway Elastic IPs back toward the internet for ECS task outbound calls.

### Why Only One

One IGW per VPC is an AWS architectural constraint (NET-004), and it is also the correct design. An IGW is a logical attachment point with no state; redundancy is built into AWS's underlying implementation, not by running multiple IGWs. A VPC can have at most one IGW attached.

### Traffic Flow

```
Internet → Route53 DNS → CloudFront Edge → (internet) → IGW → 
ALB (10.0.1.x / 10.0.2.x) → ECS task (via ALB security group)
```

For outbound NAT traffic:
```
ECS task → NAT Gateway Elastic IP → IGW → Internet
```

### Failure Behaviour

The IGW is a fully managed AWS service with a per-region SLA exceeding 99.99%. IGW failure is treated as a regional AWS service event, not a CloudWalker-configurable failure. There is no operator-configurable failover; this is an accepted regional dependency.

---

## 9. NAT Gateway Design

### NAT Gateway A

- **Placement:** Public Subnet A1 (10.0.1.0/24), us-east-1a
- **Elastic IP:** One dedicated Elastic IP allocated to NAT Gateway A
- **Serves:** Private App Subnet A2 (ECS tasks in us-east-1a)
- **Route table association:** Private Route Table AZ A — 0.0.0.0/0 → NAT Gateway A ID

### NAT Gateway B

- **Placement:** Public Subnet B1 (10.0.2.0/24), us-east-1b
- **Elastic IP:** One dedicated Elastic IP allocated to NAT Gateway B
- **Serves:** Private App Subnet B2 (ECS tasks in us-east-1b)
- **Route table association:** Private Route Table AZ B — 0.0.0.0/0 → NAT Gateway B ID

### Elastic IP

Each NAT Gateway has a dedicated Elastic IP address (EIP). The EIP is the source IP seen by external services for all outbound connections from ECS tasks in the corresponding AZ. EIPs persist across NAT Gateway replacement events, meaning external API IP allowlists do not need to be updated if NAT Gateways are recreated (e.g., during a DR event). EIPs are AWS resources provisioned by Terraform and must not be manually modified.

### AZ Affinity

AZ-local routing is the critical property that makes NAT Gateway failure a single-AZ event rather than a platform-wide event (NET-005, FR-007). Private App Subnet A2's route table has `0.0.0.0/0 → natgw-a-id` and Private App Subnet B2's route table has `0.0.0.0/0 → natgw-b-id`. There is no cross-AZ NAT routing anywhere in the design. An AZ A failure takes down NAT Gateway A, and only ECS tasks in A2 lose internet egress — tasks in B2 are completely unaffected.

### Routing

ECS tasks in A2 route all non-VPC, non-endpoint traffic to NAT Gateway A via the 0.0.0.0/0 default route in Private Route Table AZ A. NAT performs source address translation: the task's private IP (e.g., 10.0.10.45) is translated to the NAT Gateway's Elastic IP for the outbound connection. Return traffic is reverse-translated by NAT and delivered to the task's private IP.

Traffic destined for AWS services (ECR, Secrets Manager, CloudWatch Logs, KMS, SSM) does **not** traverse NAT. VPC Interface Endpoint ENIs in subnets A2 and B2 are reachable via the VPC local route (10.0.0.0/16 → local), and the S3 Gateway Endpoint injects route table entries for S3 prefix lists. This is the primary cost optimization (Section 20).

### Cost

NAT Gateway pricing has two components:
- **Hourly rate**: $0.045/hour per NAT Gateway. Two NAT Gateways cost approximately $32/month each, or $64/month combined.
- **Data processing**: $0.045/GB of traffic processed through NAT.

VPC endpoints eliminate NAT data processing charges for all AWS service traffic, which is the dominant traffic category for ECS tasks (ECR image pulls, Secrets Manager calls, CloudWatch log writes). The endpoint investment (Section 20) directly reduces the NAT data processing bill.

### Failure Behaviour

NAT Gateway failure in one AZ:
- ECS tasks in the affected AZ lose outbound internet connectivity
- ECS tasks in the affected AZ retain connectivity to RDS, Redis, and all VPC endpoints (local routing is unaffected)
- ECS tasks in the surviving AZ are completely unaffected
- AWS-managed NAT Gateways are highly available within an AZ; failure within an AZ is a rare event

Recovery: AWS replaces failed NAT Gateway components automatically. Tasks in the affected AZ that require internet egress may need to be rescheduled to the surviving AZ if NAT recovery takes longer than the operational tolerance.

### Traffic Flow

```
ECS Task ENI (10.0.10.x) 
  → [0.0.0.0/0 route] 
  → NAT Gateway A (10.0.1.x, Elastic IP: x.x.x.x) 
  → Internet Gateway 
  → Internet
```

Return traffic follows the reverse path via NAT's connection tracking table.

### Why Not NAT Instance

NAT instances (EC2 running NAT AMI) were evaluated and rejected for the following reasons (documented in 03-system-architecture.md Section 13):

- **OS patching**: NAT instances require regular OS patching, creating an operational maintenance burden that NAT Gateway eliminates.
- **Availability**: NAT instances are single EC2 instances; HA requires additional infrastructure (Auto Scaling group, route table failover Lambda). NAT Gateway is inherently HA within an AZ.
- **Bandwidth**: NAT instances are limited by EC2 instance bandwidth, requiring right-sizing as traffic grows. NAT Gateway scales automatically up to 45 Gbps.
- **Source/dest check**: NAT instances require disabling the EC2 source/destination check, an additional configuration step with operational risk.
- **Cost crossover**: NAT Gateway cost is only higher than NAT instances at extremely high data volumes that exceed v1 projections.

---

## 10. VPC Endpoints

All ECS task traffic to AWS service APIs routes through VPC endpoints rather than NAT Gateway, per FR-010 and NET-006. Interface endpoint ENIs are placed in private app subnets A2 and B2, providing AZ-redundant access with private DNS resolution.

**VPC Endpoint Security Group (applied to all Interface Endpoint ENIs):**
- Inbound: 443/TCP from ECS Task SG (and private app subnet CIDRs 10.0.10.0/24, 10.0.20.0/24)
- Outbound: None required (stateful rules handle responses)

| Service | Endpoint Type | Purpose | Why Required | Cost Benefit | Security Benefit | Traffic Flow |
|---|---|---|---|---|---|---|
| **S3** | Gateway (free) | Terraform state reads/writes; ALB access log delivery; ECR image layer storage (underlying S3 calls) | ECR image pull from Fargate requires S3 access for image layers; Terraform backend on S3 | Eliminates NAT data processing for all S3 traffic (highest volume AWS service for ECS workloads) | S3 traffic stays within AWS network; gateway endpoint policy can restrict which S3 buckets are accessible | Route table entry injected automatically for S3 prefix lists; traffic matches before 0.0.0.0/0 NAT route |
| **ECR API** | Interface (PrivateLink) | ECS task execution role calls `ecr:GetAuthorizationToken` and `ecr:BatchCheckLayerAvailability` at image pull | Required for ECS Fargate image pull without internet exposure | Eliminates NAT processing charges for ECR authentication API calls | ECR API calls never leave AWS private network; endpoint policy restricts to specific ECR repository ARNs | ECS ENI → VPC endpoint ENI (10.0.10.x or 10.0.20.x) → PrivateLink → ECR API |
| **ECR DKR** | Interface (PrivateLink) | Docker image layer pull via `api.ecr.<region>.amazonaws.com` | Required for actual image data pull in Fargate without NAT | Eliminates NAT processing for image pull data (typically 100s of MB per deployment) | Image data pulled within AWS network; not exposed to internet interception | ECS ENI → VPC endpoint ENI → PrivateLink → ECR Docker registry |
| **Secrets Manager** | Interface (PrivateLink) | ECS task execution role calls `secretsmanager:GetSecretValue` at container startup for RDS credentials, API keys, application secrets | Without endpoint, Secrets Manager calls traverse NAT to the public API endpoint | Eliminates NAT processing for secret retrieval; secrets retrieved at every task launch | Secret values transmitted only within the AWS private network; endpoint policy restricts to specific secret ARNs | ECS ENI → VPC endpoint ENI → PrivateLink → Secrets Manager |
| **CloudWatch Logs** | Interface (PrivateLink) | ECS `awslogs` log driver sends log events to CloudWatch Logs continuously from all running tasks | Without endpoint, all container log traffic traverses NAT; log delivery is a continuous, high-frequency operation | Eliminates NAT processing for continuous log stream writes (potentially GBs/day at scale) | Log data stays within AWS network; no risk of log interception on internet path | ECS ENI → VPC endpoint ENI → PrivateLink → CloudWatch Logs |
| **SSM** | Interface (PrivateLink) | AWS Systems Manager parameter access and operational management | Required for SSM-based operational tooling without internet exposure | Eliminates NAT for SSM API calls | SSM control plane traffic stays within AWS private network | ECS ENI → VPC endpoint ENI → PrivateLink → SSM |
| **SSM Messages** | Interface (PrivateLink) | SSM Session Manager for interactive session capability (e.g., ECS Exec) | ECS Exec (`aws ecs execute-command`) requires SSM Messages endpoint for the WebSocket session channel | Eliminates NAT for SSM session traffic | Session traffic does not traverse the internet; no SSH keys or bastion hosts required | ECS ENI → VPC endpoint ENI → PrivateLink → SSM Messages |
| **KMS** | Interface (PrivateLink) | KMS `Decrypt` and `GenerateDataKey` calls for envelope encryption operations; required for Secrets Manager decryption and ECS data volume encryption operations | KMS is invoked transparently by Secrets Manager and S3 SSE-KMS; without endpoint, these calls traverse NAT | Eliminates NAT for all KMS calls triggered by other AWS service operations | KMS key operations stay within the private network; audit trail in CloudTrail without internet-path exposure | ECS ENI → VPC endpoint ENI → PrivateLink → KMS |

**Private DNS**: All Interface Endpoints have `privateDnsEnabled = true`. This means the standard AWS service hostname (e.g., `secretsmanager.us-east-1.amazonaws.com`) resolves to the endpoint ENI private IP within the VPC, with no code change required in ECS tasks.

---

## 11. Security Groups

Security groups are stateful — established connections return without explicit outbound rules. All security groups follow least-privilege: no `0.0.0.0/0` inbound except the ALB on ports 80/443, restricted to the CloudFront managed prefix list (not the general internet). Per SEC-014 and FR-009.

---

### 11.1 ALB Security Group (`cloudwalker-<env>-alb-sg`)

**Purpose:** Restricts ALB inbound to CloudFront origin-facing nodes only. Ensures no direct public internet access to the ALB is possible even if an attacker knows the ALB DNS name.

| Direction | Protocol | Port | Source/Destination | Reason |
|---|---|---|---|---|
| Inbound | TCP | 443 | `com.amazonaws.global.cloudfront.origin-facing` (AWS managed prefix list) | HTTPS from CloudFront edge nodes only — SEC-010, FR-009 |
| Inbound | TCP | 80 | `com.amazonaws.global.cloudfront.origin-facing` | HTTP from CloudFront (for 301 redirect to HTTPS) |
| Outbound | TCP | `<app_port>` | ECS Task SG | Forwarded requests to ECS tasks on the application port |
| Outbound | TCP | 443 | ECS Task SG | HTTPS forwarding if application runs TLS internally |

**Source detail:** `com.amazonaws.global.cloudfront.origin-facing` is an AWS-managed prefix list containing all CloudFront origin-facing IP ranges. AWS updates this list automatically; no manual IP management is required. The prefix list ID is region-specific and is referenced by ID in Terraform, not by CIDR.

**Security implications:** An attacker sending requests directly to the ALB's DNS name (bypassing CloudFront) will have their SYN packets dropped at the security group layer because their source IP is not in the CloudFront prefix list. This is the network enforcement layer that backs up the WAF custom header check (SEC-008, SEC-011).

---

### 11.2 ECS Task Security Group (`cloudwalker-<env>-ecs-sg`)

**Purpose:** Restricts ECS task inbound to the ALB only on the application port. Permits egress to NAT Gateway, VPC endpoints, RDS, and Redis.

| Direction | Protocol | Port | Source/Destination | Reason |
|---|---|---|---|---|
| Inbound | TCP | `<app_port>` | ALB SG | Application traffic forwarded by ALB — only the ALB may initiate connections to ECS tasks |
| Outbound | TCP | 443 | VPC Endpoint SG | HTTPS to ECR, Secrets Manager, CloudWatch Logs, SSM, KMS via Interface Endpoints |
| Outbound | TCP | 443 | `0.0.0.0/0` | HTTPS to external APIs via NAT Gateway (third-party integrations) |
| Outbound | TCP | 5432 | RDS SG | PostgreSQL connections to RDS primary |
| Outbound | TCP | 6379 | Redis SG | Redis connections to ElastiCache primary/replica |
| Outbound | UDP | 53 | `0.0.0.0/0` | DNS resolution via Route 53 Resolver (10.0.0.2) |

**Security implications:** ECS tasks cannot receive any inbound connections except from the ALB. An ECS task container compromise cannot be used to pivot laterally to other tasks because there are no inbound rules permitting task-to-task connections. Outbound restrictions ensure tasks cannot exfiltrate data on non-standard ports.

---

### 11.3 RDS Security Group (`cloudwalker-<env>-rds-sg`)

**Purpose:** Restricts RDS access to ECS tasks exclusively on the PostgreSQL port.

| Direction | Protocol | Port | Source/Destination | Reason |
|---|---|---|---|---|
| Inbound | TCP | 5432 | ECS Task SG | PostgreSQL connections from ECS tasks only — FR-009, SEC-012 |
| Outbound | (none required) | — | — | Stateful security groups handle return traffic automatically |

**Security implications:** RDS is completely unreachable from the public internet, other AWS accounts, and any VPC resource other than ECS tasks. The combination of this security group and the local-only Private DB route table means RDS has two independent isolation mechanisms. Even if the ECS task SG were deleted, RDS would be unreachable from outside the VPC at the routing layer.

---

### 11.4 Redis Security Group (`cloudwalker-<env>-redis-sg`)

**Purpose:** Restricts ElastiCache Redis access to ECS tasks on the Redis port.

| Direction | Protocol | Port | Source/Destination | Reason |
|---|---|---|---|---|
| Inbound | TCP | 6379 | ECS Task SG | Redis connections from ECS tasks only — FR-009, SEC-012 |
| Outbound | (none required) | — | — | Stateful SG handles return traffic |

**Security implications:** Identical isolation posture to RDS. Redis is not reachable from public subnets, private DB subnets (no intra-DB-subnet SG rules), or the ALB. ECS-to-Redis is the only permitted path. ElastiCache replication between primary (A4) and replica (B4) is handled internally by AWS on managed replication paths; it does not traverse these security groups.

---

### 11.5 VPC Endpoint Security Group (`cloudwalker-<env>-vpce-sg`)

**Purpose:** Restricts access to Interface Endpoint ENIs to ECS tasks only on HTTPS.

| Direction | Protocol | Port | Source/Destination | Reason |
|---|---|---|---|---|
| Inbound | TCP | 443 | ECS Task SG | ECS tasks calling AWS service APIs via PrivateLink |
| Inbound | TCP | 443 | 10.0.10.0/24, 10.0.20.0/24 | Allows ALB health check source if AWS service health probes use subnet CIDR |
| Outbound | (none required) | — | — | PrivateLink is outbound from the endpoint ENI to the AWS service; stateful return handled |

**Security implications:** VPC endpoint ENIs are not accessible from public subnets, private DB subnets, or external networks. Only ECS tasks (and other resources explicitly added to the ECS Task SG) can call AWS APIs through these endpoints. Endpoint policies on individual endpoints can further restrict which IAM principals can use each endpoint, providing an additional IAM-layer control on top of the security group network control.

---

## 12. Network ACL Design

### Purpose

Network ACLs (NACLs) are stateless subnet-level packet filters applied before security group evaluation. They provide an additional defense layer and enforce subnet-tier isolation at the network control plane level, independent of security groups. Per SEC-015 and the architecture in 03-system-architecture.md Section 4.16.

### Stateless Filtering

Unlike security groups, NACLs are stateless: rules must be defined for both the request and the response direction. NACL rules are evaluated in ascending rule number order; the first matching rule applies. NACLs apply to all traffic entering or leaving the subnet, regardless of which security group the source or destination resource belongs to.

### Current Rules

CloudWalker v1.0 uses the AWS default NACL (allow all inbound, allow all outbound) for all subnets in production, with security groups as the primary enforcement layer. This design decision is intentional and documented in 03-system-architecture.md Section 4.16: security groups provide stateful, granular control with lower NACL-interaction complexity.

The Private DB subnets have an additional NACL rule set to enforce subnet-tier isolation, per SEC-015:

**Private DB Subnet NACL (applied to A3, A4, B3, B4):**

| Rule | Direction | Protocol | Port Range | Source | Action | Reason |
|---|---|---|---|---|---|---|
| 100 | Inbound | TCP | 5432 | 10.0.10.0/24, 10.0.20.0/24 | ALLOW | Permit PostgreSQL from private app subnets |
| 110 | Inbound | TCP | 6379 | 10.0.10.0/24, 10.0.20.0/24 | ALLOW | Permit Redis from private app subnets |
| 120 | Inbound | TCP | 1024–65535 | 10.0.10.0/24, 10.0.20.0/24 | ALLOW | Permit TCP ephemeral return ports (stateless NACL requirement) |
| 32766 | Inbound | ALL | ALL | 0.0.0.0/0 | DENY | Deny all other inbound |
| 100 | Outbound | TCP | 1024–65535 | 10.0.10.0/24, 10.0.20.0/24 | ALLOW | Return traffic to ECS task ephemeral ports |
| 32766 | Outbound | ALL | ALL | 0.0.0.0/0 | DENY | Deny all other outbound |

### Future Rules

As the architecture evolves, NACLs can be tightened on public and private app subnets to provide CIDR-level blocking (e.g., blocking known-bad IP ranges at the subnet level before they reach the ALB) or to enforce additional egress controls. Blocking at the NACL level is lower-cost than blocking at WAF (no per-request charge for NACL drops).

### Why Security Groups Remain Primary

Security groups are the primary enforcement mechanism because they are:
- **Stateful**: return traffic is automatically permitted without additional rules
- **Source-SG-based**: rules can reference other security groups as sources, enabling precise resource-to-resource rules (ECS Task SG → RDS SG) that NACLs cannot express
- **Per-ENI**: security groups attach to individual resource network interfaces, providing resource-level granularity that subnet-level NACLs cannot
- **Easier to audit**: security group rules are visible per-resource; NACL rules require subnet-to-NACL mapping knowledge

NACLs complement security groups by providing a subnet-level backstop. A correctly functioning security group provides all required access control; the NACL is a defense-in-depth second control.

---

## 13. DNS Architecture

### Route53

Amazon Route 53 is the authoritative DNS service for the CloudWalker application domain. Route 53 is provisioned with a public hosted zone for the application domain (e.g., `app.cloudwalker.io`). All DNS records are managed via Terraform in `modules/dns`. Per FR-013 and NET-008.

### Hosted Zone

A single public hosted zone is provisioned for the application domain. The hosted zone's name servers are authoritative for all subdomains. Zone configuration:

- NS records delegated to Route 53 name servers (configured at the domain registrar)
- SOA record (automatically managed by Route 53)
- A record (alias) for the application domain → CloudFront distribution domain name

### Alias Records

Route 53 alias records (not CNAME) are used for CloudFront because:
1. Alias records resolve to CloudFront IP addresses directly without an additional DNS lookup
2. Alias records are free (no per-query charge vs CNAME external resolution)
3. Alias records work at the zone apex (e.g., `cloudwalker.io`) where CNAMEs are prohibited by DNS standards

The alias record targets the CloudFront distribution's assigned domain name (e.g., `d1a2b3c4xyz.cloudfront.net`). Per NET-008.

### CloudFront

CloudFront uses an ACM certificate provisioned in **us-east-1** (CloudFront requires us-east-1 regardless of origin region). The certificate covers the application domain (e.g., `app.cloudwalker.io`) and is associated with the CloudFront distribution. TLS minimum version TLSv1.2 is enforced via CloudFront security policy. Per SEC-005 and NET-009.

### Private DNS

Within the VPC, DNS resolution is provided by the Route 53 Resolver at `10.0.0.2` (the VPC's base CIDR +2). Private DNS is used for:

- **VPC endpoint DNS**: Interface endpoints have `privateDnsEnabled = true`, meaning `secretsmanager.us-east-1.amazonaws.com` resolves to the endpoint ENI private IP within the VPC.
- **RDS endpoint**: The RDS instance endpoint (e.g., `cloudwalker-prod-rds.abc123.us-east-1.rds.amazonaws.com`) resolves to the current primary instance's private IP in A3 normally, and to the promoted standby in B3 after a Multi-AZ failover.
- **ElastiCache endpoint**: The primary endpoint and reader endpoint resolve to ElastiCache node private IPs within the DB subnet tier.

### VPC Endpoint DNS

Private DNS resolution for VPC endpoints is enabled for all Interface Endpoints. When `privateDnsEnabled = true`:

1. AWS creates a private hosted zone in Route 53 for the service's DNS name
2. The private hosted zone is associated with the CloudWalker VPC
3. DNS queries within the VPC for the service endpoint (e.g., `ecr.api.us-east-1.amazonaws.com`) resolve to the VPC endpoint ENI IP (e.g., 10.0.10.27) instead of the public endpoint IP
4. All ECS task calls to AWS services automatically use the private path with no code modification

### RDS Endpoint

The RDS endpoint is an AWS-managed DNS name that always points to the current primary instance. On Multi-AZ failover, AWS updates the endpoint's DNS record to point to the promoted standby within approximately 60 seconds. ECS tasks use this endpoint via the VPC local route. Applications must implement TCP connection retry with exponential backoff to reconnect within the 60-second failover window (NFR-016).

### Redis Endpoint

ElastiCache provides two DNS endpoints:

- **Primary endpoint**: always points to the current primary node (A4 under normal operation, B4 after primary failure)
- **Reader endpoint**: load-balances reads across all nodes (primary + replica)

Applications connecting for cache reads and writes use the primary endpoint for consistency. The reader endpoint is available for read-only workloads that can tolerate replication lag.

---

## 14. End-to-End Traffic Flow

The following describes every hop from client to data tier and back, including TCP state, TLS context, port numbers, and security validation at each step.

```
Internet Client
    │ TCP 443 (TLS 1.2+)
    ▼
Route 53 (DNS alias → CloudFront distribution FQDN)
    │ TCP 443 (TLS 1.2+, ACM cert for app domain)
    ▼
CloudFront Edge PoP
    │ WAF inspection (before forwarding to origin)
    ▼
AWS WAF (Managed Rule Groups: CRS, SQLi, KnownBadInputs, IPReputation)
    │ [Block → 403 returned to client, no origin forwarding]
    │ [Pass → forward to ALB origin with custom header injected]
    │ TCP 443 (TLS 1.2+, ACM cert on ALB)
    │ Custom Header: X-Origin-Verify: <secret>
    ▼
Application Load Balancer (10.0.1.x in A1, 10.0.2.x in B1)
    │ Listener rule: IF header X-Origin-Verify != <secret> → 403 FIXED RESPONSE
    │ Listener rule: IF path /* AND header valid → forward to ECS target group
    │ TCP <app_port> (HTTP/1.1 or HTTP/2)
    ▼
ECS Fargate Task (10.0.10.x in A2 or 10.0.20.x in B2)
    │ Cache check: TCP 6379 (TLS) to Redis endpoint
    ▼
ElastiCache Redis Primary (10.0.110.x in A4)
    │ [Cache hit → data returned to ECS task]
    │ [Cache miss → ECS proceeds to RDS]
    │ TCP 5432 (SSL/TLS enforced)
    ▼
RDS PostgreSQL Primary (10.0.100.x in A3)
    │ SQL query execution
    │ Results returned to ECS task
    ▼
[Response path reverses: ECS → ALB → CloudFront → Client]
```

### Hop-by-Hop Detail

**Hop 1: Client → Route 53**
- Protocol: DNS (UDP/TCP port 53)
- Client queries resolver for `app.cloudwalker.io`
- Route 53 returns ALIAS record value: CloudFront distribution FQDN
- Client receives CloudFront FQDN; subsequent resolution returns CloudFront edge PoP IP
- Security: No authentication at this layer; DNS is unauthenticated

**Hop 2: Client → CloudFront**
- Protocol: TCP 443, TLS 1.2 minimum (SEC-005)
- TLS handshake: client presents SNI `app.cloudwalker.io`; CloudFront serves ACM certificate matching that domain
- Certificate validation: standard X.509 chain validation against public CA
- Header forwarding: CloudFront forwards all original request headers to origin (configured per behavior)
- Cache evaluation: CloudFront checks edge cache for GET/HEAD requests on cacheable paths before forwarding

**Hop 3: WAF Inspection**
- WAF evaluates against: `AWSManagedRulesCommonRuleSet`, `AWSManagedRulesSQLiRuleSet`, `AWSManagedRulesKnownBadInputsRuleSet`, `AWSManagedRulesAmazonIpReputationList`
- Blocked requests: WAF returns `403 Forbidden` directly to the client; CloudFront does not forward to origin
- Passing requests: CloudFront injects `X-Origin-Verify: <secret_value>` header before forwarding
- The secret value is stored in Secrets Manager and referenced in the CloudFront origin configuration

**Hop 4: CloudFront → ALB**
- Protocol: TCP 443, TLS 1.2 minimum
- Source IP: CloudFront origin-facing node IP (within `com.amazonaws.global.cloudfront.origin-facing` prefix list)
- ALB SG evaluation: source IP must be in CloudFront prefix list; SYN dropped if not
- ALB TLS termination: ALB presents ACM certificate for the origin domain; CloudFront validates
- Headers received by ALB: all original client headers + `X-Origin-Verify: <secret>` + `X-Forwarded-For: <client_ip>` + `X-Forwarded-Proto: https`

**Hop 5: ALB Listener Rule Evaluation**
- Rule 1: IF `X-Origin-Verify` header missing OR value ≠ stored secret → `403 FIXED RESPONSE` (SEC-011)
- Rule 2 (default): forward to target group on application port
- ALB selects a healthy ECS target using round-robin (default) from registered targets in A2 and B2
- Connection draining applies during task deregistration

**Hop 6: ALB → ECS Task**
- Protocol: TCP `<app_port>` (e.g., 8080), HTTP/1.1 or HTTP/2
- ECS Task SG evaluation: source must be ALB SG ID; enforced at ENI level
- Application processes request; ECS task connects to Redis/RDS as needed

**Hop 7: ECS Task → Redis**
- Protocol: TCP 6379, TLS enforced (SEC-006)
- Destination: ElastiCache primary endpoint (DNS → 10.0.110.x)
- Redis SG evaluation: source must be ECS Task SG
- Cache hit/miss determines whether RDS is queried

**Hop 8: ECS Task → RDS (on cache miss)**
- Protocol: TCP 5432, SSL enforced (`sslmode=require` in connection string)
- Destination: RDS endpoint (DNS → 10.0.100.x, primary instance)
- RDS SG evaluation: source must be ECS Task SG
- Credentials injected at task startup from Secrets Manager via task execution role
- Query executes; results returned

**Hop 9: Response Path**
- ECS task returns HTTP response to ALB
- ALB returns response to CloudFront (TLS 1.2+)
- CloudFront caches response if Cache-Control headers permit
- CloudFront forwards response to client over established TLS session
- ALB writes access log entry to S3; ECS task writes structured log to CloudWatch Logs

---

## 15. East-West Traffic

East-west traffic is internal VPC traffic between platform components. All east-west traffic stays within the VPC and does not traverse any internet path.

### ECS to Redis

- **Path:** ECS ENI (10.0.10.x or 10.0.20.x) → [local VPC route] → ElastiCache ENI (10.0.110.x for primary)
- **Protocol:** TCP 6379, TLS
- **Security group chain:** ECS Task SG outbound 6379 → Redis SG inbound 6379 from ECS Task SG
- **DNS resolution:** ElastiCache primary endpoint → 10.0.110.x (resolved via VPC Route 53 Resolver)
- **Latency:** Sub-millisecond within the same AZ; <1ms cross-AZ (A2 to A4, or B2 to A4 if reading from primary)
- **No internet exposure:** Route table for B4 (Redis replica) and A4 (Redis primary) contains local route only

### ECS to RDS

- **Path:** ECS ENI → [local VPC route] → RDS ENI (10.0.100.x primary, 10.0.120.x standby post-failover)
- **Protocol:** TCP 5432, SSL (`sslmode=require`)
- **Security group chain:** ECS Task SG outbound 5432 → RDS SG inbound 5432 from ECS Task SG
- **DNS resolution:** RDS endpoint hostname → 10.0.100.x (primary) or 10.0.120.x (after failover)
- **Connection handling:** Applications must use connection pooling and implement retry with backoff for Multi-AZ failover reconnection (approximately 60 seconds)
- **No internet exposure:** Private DB route table contains local route only

### ECS to VPC Endpoints

- **Path:** ECS ENI → [local VPC route] → Interface Endpoint ENI (10.0.10.x or 10.0.20.x) → PrivateLink → AWS service
- **Protocol:** TCP 443, TLS
- **DNS resolution:** AWS service hostname resolves to endpoint ENI IP due to private DNS override
- **Security group chain:** ECS Task SG outbound 443 → VPC Endpoint SG inbound 443 from ECS Task SG
- **Services accessed this way:** ECR API, ECR DKR, Secrets Manager, CloudWatch Logs, SSM, SSM Messages, KMS
- **S3 path:** ECS ENI → [S3 prefix route injected by Gateway Endpoint] → S3 Gateway Endpoint → S3 (no ENI, no security group, no cost)

### Redis Primary to Replica Replication

ElastiCache replication between the primary node (A4) and the replica node (B4) is managed by AWS on internal replication channels. This traffic does not traverse the user-configured route tables or security groups; it uses AWS-managed replication infrastructure within the ElastiCache service plane. Operators cannot and need not configure this traffic path.

### RDS Primary to Standby Replication

RDS Multi-AZ synchronous replication between the primary in A3 and the standby in B3 is similarly managed by AWS on internal RDS infrastructure. The replication does not traverse user-configured route tables. The standby instance is not accessible for reads or writes — it is a hot standby that AWS promotes on primary failure.

### No Internet Exposure

No east-west traffic path traverses the internet. All ECS-to-RDS, ECS-to-Redis, and ECS-to-VPC-Endpoint paths use the VPC local route (10.0.0.0/16 → local). There is no NAT traversal and no IGW traversal for any east-west flow.

---

## 16. North-South Traffic

North-south traffic describes traffic entering and leaving the VPC boundary.

### Ingress

**Path:** Internet → CloudFront → WAF → ALB → ECS

All inbound user traffic enters via CloudFront, which is the sole permitted internet entry point into the application. The ALB is the VPC entry point, accessible only from CloudFront origin-facing IPs (enforced by ALB security group) and only on ports 80 and 443. The ALB forwards to ECS tasks in private subnets. ECS tasks have no public IPs and cannot receive inbound connections from the internet directly.

**Enforcement chain:**
1. CloudFront prefix list on ALB SG → drops non-CloudFront traffic at the VPC boundary
2. WAF custom header on ALB listener rule → drops CloudFront-sourced traffic without the valid secret
3. ECS Task SG → drops traffic not from ALB SG, even within the VPC

### Egress

ECS task outbound flows are the primary egress path:

**To external APIs (via NAT):**
```
ECS Task → [0.0.0.0/0 route] → NAT Gateway (AZ-local) → IGW → Internet
```
Source IP on internet: NAT Gateway Elastic IP (per AZ).

**To AWS services (via VPC Endpoints):**
```
ECS Task → [local route 10.0.0.0/16] → Interface Endpoint ENI → PrivateLink → AWS service
```
No internet traversal; traffic stays within AWS network.

**To S3 (via Gateway Endpoint):**
```
ECS Task → [S3 prefix route in route table] → S3 Gateway Endpoint → AWS S3
```
No internet traversal; no ENI; no security group.

### Internet

End users access the application via the public internet to CloudFront. CloudFront edge PoPs terminate TLS at the edge. Dynamic requests traverse the internet from CloudFront edge to the ALB origin over HTTPS (CloudFront-to-origin connection is also TLS; CloudFront maintains a pool of persistent HTTPS connections to the origin). The ALB origin is protected by the CloudFront prefix list.

### CloudFront

CloudFront is the public internet ingress point. It terminates client TLS, caches static content, applies WAF rules, injects the origin verification header, and forwards dynamic requests to the ALB. CloudFront is external to the VPC; it connects to the ALB over the internet on the ALB's public IP. This is why the ALB needs a public IP and the CloudFront prefix list security group rule — CloudFront cannot use VPC-private connectivity to reach the ALB.

### NAT

NAT Gateway provides egress for ECS tasks requiring internet access. Elastic IPs on NAT Gateways are the source IPs seen by external services. Two Elastic IPs exist (one per AZ/NAT Gateway). Organizations using IP allowlisting for external APIs must allowlist both Elastic IPs, as ECS tasks in either AZ may call external services.

### AWS APIs

ECS tasks call AWS APIs (ECR, Secrets Manager, CloudWatch Logs, KMS, SSM) via VPC Interface Endpoints. This traffic is classified as "internet-bound" from the route table perspective but is intercepted by endpoint DNS and routed within the AWS network via PrivateLink. From the ECS task's perspective, it makes an HTTPS call to the standard AWS service hostname; the VPC DNS override routes the call to the endpoint ENI.

### External APIs

ECS tasks calling non-AWS external APIs (payment processors, identity providers, third-party SaaS) route through NAT Gateway. These calls exit the VPC via the NAT Gateway Elastic IP and traverse the internet. TLS is required for all such calls (per SEC-005 application). Applications must not send credentials or sensitive data over plaintext connections.

---

## 17. Network Security Model

### Layered Security

CloudWalker's network security is organized in four distinct layers, each operating independently:

| Layer | Control | Scope | Failure Mode |
|---|---|---|---|
| 1. Edge | CloudFront + WAF | All internet traffic before reaching origin | WAF misconfiguration blocks legitimate traffic; direct ALB access blocked by SG |
| 2. VPC boundary | ALB SG (CloudFront prefix list) + ALB listener rule (origin header) | All traffic entering the VPC | Direct ALB bypass blocked at network layer; header bypass blocked at listener layer |
| 3. Subnet | Route tables (private subnet isolation) + NACLs | Subnet-to-subnet traffic | Routing errors are non-bypassable; NACLs provide stateless backup |
| 4. Resource | Security groups (per-resource, per-port, per-source-SG) | Resource-to-resource connections | Individual SG misconfiguration is contained by other layers |

### Private Networking

The entire compute and data tier is isolated in private subnets with no public IP addresses. No direct internet inbound path exists to ECS tasks or data stores. The only inbound path is the ALB, which itself is protected by the CloudFront prefix list. This is structural isolation — it cannot be bypassed by application-level misconfiguration.

### Zero Trust Principles

While CloudWalker does not implement a formal Zero Trust architecture (no service mesh, no mTLS between services in v1), it incorporates Zero Trust principles at the network layer:

- **Never trust, always verify**: The ALB verifies the CloudFront origin header on every request, not just on session establishment.
- **Least privilege access**: Every security group permits only the minimum required protocol/port/source.
- **Assume breach**: Multiple independent controls (prefix list + origin header + SG rules + route isolation) mean no single control failure results in a breach.

### Security Groups

Security groups are the primary runtime access control mechanism. Each resource type has a dedicated security group with rules limited to the minimum required for function. Security group chaining (using SG IDs as sources rather than CIDRs) ensures that security group rule intent tracks resource identity, not IP address — a critical property in a dynamic ECS environment where task IPs change with every replacement.

### NACLs

NACLs provide subnet-level stateless filtering as a secondary control layer. The Private DB subnet NACLs enforce that only private app subnet CIDRs can reach DB subnets on DB service ports, providing a CIDR-based control that backs up the security group chain without depending on security group integrity.

### CloudFront Prefix List

The AWS-managed prefix list `com.amazonaws.global.cloudfront.origin-facing` is the mechanism that makes the ALB's public IP effectively private to non-CloudFront traffic. AWS maintains this prefix list; it is updated automatically when CloudFront adds or changes origin-facing IP ranges. Referencing the managed prefix list (not hardcoded CIDRs) ensures the ALB SG remains effective without operator maintenance.

### Origin Validation Header

The CloudFront-injected custom header (`X-Origin-Verify: <secret>`) is the application-layer enforcement that backs up the network-layer prefix list control. Even if an attacker's IP were in the CloudFront prefix list (e.g., by using a CloudFront distribution they control), they would still be unable to reach ECS tasks without the correct header secret. The secret is stored in Secrets Manager, rotated via Lambda rotation, and referenced by CloudFront via an origin custom header configuration. The ALB listener rule rejects any request missing the correct header value with a fixed 403 response.

### Private Endpoints

VPC Interface Endpoints eliminate internet exposure for all AWS service API calls. There is no scenario where an ECS task's AWS API credentials could be intercepted on the internet path, because all AWS API traffic routes through PrivateLink within the AWS network. This reduces the attack surface for credential-in-transit attacks.

---

## 18. Failure Scenarios

| Failure | Impact | Recovery | Mitigation |
|---|---|---|---|
| **AZ Failure (us-east-1a)** | ECS tasks in A2 lost; NAT Gateway A unavailable; RDS primary failover triggered; ElastiCache primary failover triggered | ECS tasks in B2 continue serving; ALB routes to healthy tasks in B2; RDS promotes standby (B3) in ~60 sec; Redis promotes replica (B4); NAT Gateway B serves AZ-B tasks unaffected | Multi-AZ placement of all components; per-AZ NAT; RDS Multi-AZ; Redis replication |
| **AZ Failure (us-east-1b)** | ECS tasks in B2 lost; NAT Gateway B unavailable; RDS standby unavailable (no impact to primary) | ECS tasks in A2 continue serving; ALB routes to A2; RDS primary (A3) unaffected; Redis primary (A4) unaffected | Same as above, symmetric |
| **NAT Gateway A Failure** | ECS tasks in A2 lose internet egress; AWS service traffic (VPC endpoints) unaffected | Tasks in A2 lose external API call capability; tasks in B2 unaffected; AWS-managed NAT recovery | Per-AZ NAT isolates failure; VPC endpoints remain available; tasks can be migrated to B2 |
| **NAT Gateway B Failure** | ECS tasks in B2 lose internet egress | Same as NAT A failure, symmetric | Same mitigation |
| **Subnet Failure (e.g., A2 becomes unreachable)** | ECS tasks in A2 cannot receive connections; ALB routes exclusively to B2 | ALB target group deregisters unhealthy A2 targets; B2 tasks serve full load; auto scaling scales B2 | ALB multi-AZ routing; ECS health checks; target group deregistration |
| **Internet Failure (ISP/CloudFront outage)** | All inbound user traffic fails; NAT egress for ECS tasks fails; VPC endpoint traffic unaffected | No platform-side remediation; CloudFront edge cache serves cached content; await internet restoration | CloudFront edge caching provides partial mitigation for cached assets |
| **DNS Failure (Route 53 outage)** | New DNS resolutions fail; existing TCP sessions unaffected; cached DNS responses provide partial mitigation | Clients with cached DNS continue service until TTL expiry; Route 53 is a globally distributed service with extremely high SLA | Route 53 global distribution; DNS caching in client resolvers |
| **CloudFront Failure** | All inbound user traffic fails (by design — no bypass path exists) | No CloudWalker-side remediation; AWS-managed CloudFront recovery; ALB remains inaccessible for security | CloudFront global distribution; per-PoP redundancy; this is an accepted dependency |
| **ALB Failure (node-level)** | ALB routes around failed node automatically; no user impact under normal load | Automatic; AWS replaces failed ALB nodes | ALB is a managed multi-AZ service; no single-node dependency |
| **Route Table Misconfiguration** | Depends on which table; adding NAT route to DB table could enable DB internet egress; removing NAT from app table kills ECS egress | Terraform plan detects and corrects on next apply; Config rule alerts on non-compliant route tables; revert Terraform and re-apply | Terraform state management; Config rule: `restricted-common-ports` on DB subnets; NFR-019 drift detection |
| **Security Group Misconfiguration** | Overly permissive rules could allow unauthorized inbound; route table isolation provides backup control for DB subnets | Terraform corrects on next apply; Config rule alerts on overly permissive SG rules (e.g., unrestricted inbound); Security Hub finding | Terraform-only changes; Config `vpc-sg-open-only-to-authorized-ports`; NFR-019 drift detection |
| **VPC Endpoint Failure** | ECS tasks fall back to NAT for AWS service traffic; increased NAT data transfer charges; no functional service outage (AWS service still reachable via internet) | AWS-managed endpoint recovery; NAT provides fallback path; no operator action required | VPC endpoints are managed services; NAT provides internet fallback for AWS services |

---

## 19. Network Performance

### Latency

Within the VPC, all component-to-component communication (ECS to RDS, ECS to Redis, ECS to VPC endpoints) stays within the AWS network and benefits from low sub-millisecond intra-AZ latency and typically <1ms cross-AZ latency. CloudFront's global edge network reduces client-to-PoP round-trip time by terminating TLS at the nearest edge location — for US clients, this is typically <20ms vs. 50-80ms to the us-east-1 origin.

### Connection Reuse

The ALB maintains persistent HTTP/2 connections (or HTTP/1.1 keep-alive) to ECS tasks, amortizing TCP and TLS handshake costs over many requests. ALB connection draining (deregistration delay) ensures in-flight connections complete before a task is deregistered during rolling deployment or auto-scaling.

### ALB

ALB adds overhead primarily from TLS re-handshake on the CloudFront-to-ALB leg and from target group health check evaluation. Per NFR-005, the target is p95 added latency from ALB routing below 50ms. ALB TLS offload handles certificate operations; application code sees unencrypted HTTP on the application port.

### CloudFront Cache

Static assets (JS, CSS, images) cached at CloudFront edge PoPs are served without origin forwarding, eliminating the entire origin stack from the latency path. Cache-Control headers set by the application control cache TTL. A high cache hit ratio directly reduces origin load and NAT data transfer charges.

### Redis

ElastiCache Redis provides sub-millisecond cache reads within the same AZ. ECS tasks in A2 connecting to the Redis primary in A4 experience intra-AZ latency. For read workloads distributed via the reader endpoint, tasks in B2 may read from the replica in B4, also within AZ B.

### Connection Pooling

ECS tasks should use a database connection pool (e.g., PgBouncer or application-level pooling) to avoid exhausting RDS connection limits and to reuse TCP connections across requests. Each ECS task should maintain a bounded connection pool (e.g., 10-20 connections per task). Connection pool settings must be validated against the RDS instance's `max_connections` parameter.

### Keep Alive

HTTP/1.1 keep-alive on ALB-to-ECS connections prevents connection setup overhead per request. ECS tasks should set appropriate `keep-alive` timeouts on their HTTP server to align with ALB idle timeout settings. Mismatch between ALB idle timeout and server connection timeout causes 502 errors.

### DNS Caching

VPC DNS responses are cached at the OS resolver level in ECS tasks. For RDS and Redis endpoints, DNS TTL is typically 60 seconds. Applications must not cache DNS resolutions beyond the TTL — especially for RDS, where the endpoint DNS updates on failover and an application holding a cached stale IP will fail to reconnect until the OS cache expires.

---

## 20. Cost Optimization

### NAT Costs

NAT Gateway cost has two components: hourly rate and per-GB data processing. Two NAT Gateways (one per AZ) cost approximately $64/month in hourly charges plus $0.045/GB of processed data. The primary cost driver is data processing for high-volume traffic streams.

### Endpoint Savings

VPC Interface Endpoints cost $0.01/hour per endpoint per AZ ($0.01 × 7 endpoints × 2 AZs = $0.14/hour, ~$100/month for all Interface Endpoints). The S3 Gateway Endpoint is free. The break-even point against NAT data processing is approximately 2.2 GB/month per endpoint — easily exceeded by ECR image pulls (100s of MB per deployment), CloudWatch Logs writes (continuous), and Secrets Manager calls (per task startup).

| Traffic Type | Without Endpoints (NAT cost) | With Endpoints | Monthly Savings |
|---|---|---|---|
| ECR image pull (10 deploys/day × 200MB) | $2.76/month | $0 (S3 endpoint free) | $2.76 |
| CloudWatch Logs (10 tasks × 100MB/day) | $13.50/month | $0 (Interface endpoint replaces NAT) | $13.50 |
| Secrets Manager (100 task starts/day × 1KB) | Negligible | Negligible | Minimal |
| KMS (high-volume envelope operations) | Variable | $0 NAT charges | Variable |

At production scale, VPC endpoints eliminate the majority of NAT data processing charges. The endpoint hourly cost is predictable and lower than unbounded NAT data processing.

### Cross-AZ Charges

AWS charges $0.01/GB for cross-AZ data transfer. Per-AZ NAT routing ensures ECS tasks in AZ A use NAT Gateway A (in AZ A public subnet) — no cross-AZ charge on NAT traffic. Similarly, ECS tasks prefer same-AZ Redis and RDS connections. Cross-AZ traffic occurs only during failover (ECS tasks in AZ A reading from Redis replica in AZ B after primary failure) — this is an exceptional case, not steady-state.

### Traffic Charges

CloudFront data transfer rates are typically lower than ALB direct data transfer rates, providing cost savings for high-bandwidth responses. CloudFront caching reduces origin data transfer (which is charged at CloudFront origin request rates, lower than standard data transfer). Regional data transfer (ALB to CloudFront origin) is charged at reduced rates vs. general internet egress.

### CloudFront Savings

CloudFront edge caching eliminates origin requests for cacheable content. A cache hit ratio of 50% on static assets halves the origin data transfer charges and halves the NAT/endpoint traffic from S3 for asset delivery. Higher cache ratios produce proportionally greater savings.

### Logging Costs

VPC Flow Logs to CloudWatch Logs incur CloudWatch Ingestion charges ($0.50/GB) and storage charges. The 30-day retention policy (OPS-003) bounds storage costs. For high-bandwidth environments, selectively sampling flow logs or filtering to rejected traffic only can reduce logging costs while preserving security forensic capability.

### Optimization Strategy

1. Maximize VPC endpoint coverage (already at maximum for required services per FR-010)
2. Set appropriate CloudFront cache TTLs to maximize edge cache hit ratio
3. Use connection pooling in ECS tasks to reduce RDS connection overhead
4. Review NAT data processing costs monthly; traffic patterns that indicate a new high-volume data stream should trigger a VPC endpoint evaluation
5. Enable CloudFront compression for text-based responses to reduce data transfer volume

---

## 21. Network Constraints

### Single Region

All network resources are deployed in us-east-1. Route 53 and CloudFront are global services but their backing infrastructure for CloudWalker is anchored in us-east-1. A regional AWS outage affecting us-east-1 would take down the entire platform. This is an accepted v1 constraint per docs/01-vision.md Section 6 and docs/03-system-architecture.md Section 14.

### AWS Only

All network infrastructure uses AWS-native services. No third-party networking vendors (F5, Palo Alto, Fortinet virtual appliances) are deployed. This constraint enables the use of AWS-managed services (NAT Gateway, VPC endpoints, CloudFront) without additional licensing or operational complexity.

### IPv4

CloudWalker v1.0 uses IPv4 exclusively. All VPC CIDRs, subnet allocations, security group rules, and routing are IPv4. IPv6 is not assigned to any resource. This is a deliberate v1 constraint; IPv6 is addressed in Section 22.

### No Transit Gateway

Transit Gateway is not used in v1. There is only one VPC and one AWS account; Transit Gateway would add cost and complexity without benefit. A v2 multi-account architecture would likely introduce Transit Gateway for cross-account VPC connectivity.

### No VPN

No Site-to-Site VPN or Client VPN is provisioned. There are no on-premises resources that require VPN connectivity. Operator access to resources is via AWS SSM Session Manager (through the SSM Messages VPC endpoint) rather than SSH-over-VPN. This eliminates the VPN infrastructure, its associated costs, and its certificate management overhead.

### No Direct Connect

Direct Connect is not used. CloudWalker is a cloud-native platform with no on-premises connectivity requirements. Direct Connect would be relevant only if on-premises workloads needed low-latency private connectivity to the VPC — not a v1 requirement.

### No Service Mesh

No service mesh (AWS App Mesh, Istio) is deployed in v1. Service-to-service mTLS and advanced traffic management are deferred to v2. In v1, ECS-to-RDS and ECS-to-Redis are the only service-to-service paths, and both are protected by security group rules and TLS at the application layer. A service mesh adds significant operational complexity that is not justified by the v1 service count.

### No IPv6 (v1)

IPv6 is explicitly out of scope for v1. All client traffic is IPv4. CloudFront supports IPv6 clients and would handle the translation transparently if dual-stack were enabled on the distribution, but the VPC and all internal resources remain IPv4. IPv6 dual-stack is documented as a future enhancement.

---

## 22. Future Enhancements

### IPv6 Dual-Stack

Enable IPv6 on the VPC (`/56` block assigned by AWS) and on subnets (`/64` allocation per subnet). Enable dual-stack on the ALB listener. Add AAAA records to Route 53. This allows CloudFront to receive IPv6 client connections and forward to the ALB via IPv6, without changing ECS task networking. Internal VPC traffic can remain IPv4 initially, with IPv6 propagation to ECS tasks in a subsequent phase.

### Transit Gateway

A v2 multi-account architecture (separate AWS accounts per environment) would require Transit Gateway to provide private connectivity between accounts (e.g., a shared services account hosting ECR and Secrets Manager, consumed by workload accounts). Transit Gateway route tables would enforce isolation between account VPCs while allowing specific cross-account flows.

### Direct Connect

If CloudWalker is adopted by an enterprise with on-premises data center requirements (hybrid workloads, compliance-mandated on-premises data residency), Direct Connect with Private Virtual Interface provides dedicated, low-latency private connectivity from on-premises to the VPC. The VPC CIDR (10.0.0.0/16) must be coordinated with the enterprise routing table to avoid overlap.

### PrivateLink Expansion

Additional AWS services adopted in v2 (e.g., SQS, SNS, DynamoDB, STS, Lambda) should be covered by Interface Endpoints to maintain the pattern of AWS service traffic bypassing NAT. PrivateLink endpoints for first-party SaaS services (Datadog, Snowflake) provide private connectivity without internet exposure for observability and data integration traffic.

### Multi-Region

v2 multi-region active/passive requires:
- Replicated VPC in the standby region (us-west-2) with non-overlapping CIDR (e.g., 10.1.0.0/16)
- Route 53 health-check-based failover routing between CloudFront distributions backed by each region's ALB
- RDS cross-region read replica promoted to primary on failover
- Per-region CloudFront distribution with appropriate ACM certificates
- No Transit Gateway required for active/passive (regions are independent until failover)

### Global Accelerator

AWS Global Accelerator provides anycast static IP addresses that route to the nearest healthy CloudFront or ALB endpoint using the AWS backbone. For latency-sensitive applications serving global users, Global Accelerator reduces the number of internet hops from client to the AWS network edge. Implementation would layer on top of the existing CloudFront architecture without modifying VPC networking.

### AWS Network Firewall

For environments requiring deep packet inspection, stateful traffic filtering beyond security groups and NACLs, or IDS/IPS capabilities at the VPC level, AWS Network Firewall can be inserted into the traffic path. Typical deployment: dedicated firewall subnet in each AZ; route tables updated to route traffic through Firewall endpoints before reaching the IGW (for egress) or the ALB (for ingress). This adds cost and latency but provides FQDN-based egress filtering (allowlisting specific external domains for ECS task outbound calls) and Suricata-based IPS rules.

---

## 23. Network Summary

### Architecture

CloudWalker's network architecture is a three-tier, Multi-AZ private VPC design on AWS us-east-1. The VPC (10.0.0.0/16) contains eight /24 subnets organized into a public DMZ tier (A1, B1), a private application tier (A2, B2), and a private database tier (A3, A4, B3, B4). Four independent route tables enforce strict traffic flow policy: public subnets route to the Internet Gateway, private app subnets route to AZ-local NAT Gateways, and private DB subnets have local-only routes with no external path of any kind.

Inbound traffic passes through CloudFront (edge TLS, CDN, WAF attachment), AWS WAF (managed rule groups, L7 threat filtering), and the ALB (CloudFront prefix list enforcement, origin header validation) before reaching ECS Fargate tasks in private subnets. Outbound AWS service traffic routes through eight VPC endpoints, bypassing NAT entirely. Internet-bound egress from ECS tasks routes through per-AZ NAT Gateways with dedicated Elastic IPs. The data tier is isolated by both route table design (no external route) and security group rules (port-specific, SG-source-specific).

### Strengths

- **Defense in depth**: four independent security layers (CloudFront prefix list → origin header → security groups → route isolation) mean no single control failure results in a breach.
- **True AZ independence**: per-AZ NAT Gateways, multi-AZ ALB, RDS Multi-AZ, Redis replication, and ECS task distribution across AZs eliminate all cross-AZ single points of failure in the serving path.
- **Private networking first**: all compute and data resources run with no public IPs; VPC endpoints eliminate internet exposure of AWS API calls; the only public entry point is the ALB, which is protected by the CloudFront prefix list.
- **Cost-efficient**: VPC endpoints eliminate the dominant NAT data processing cost for AWS service traffic; per-AZ NAT eliminates cross-AZ data transfer charges; CloudFront caching reduces origin data transfer volume.
- **Fully auditable**: all routing, security group rules, and endpoint configurations are Terraform-managed, version-controlled, and reflected in AWS Config and CloudTrail; every network change is traceable to a specific pipeline run and commit.

### Tradeoffs

- **Two NAT Gateways vs one**: the per-AZ design costs approximately $32/month more than a shared single NAT Gateway. The tradeoff is AZ-level fault isolation for outbound internet access — a cross-AZ NAT Gateway failure would take down outbound internet for the entire VPC rather than one AZ. This cost is justified by the platform's 99.9% availability target.
- **CloudFront as mandatory ingress**: CloudFront is the only path to the ALB by design. A complete CloudFront service disruption makes the application unreachable, even if the ALB and ECS are fully healthy. This is an accepted tradeoff — CloudFront provides WAF, TLS edge termination, caching, and the origin header security mechanism. Removing CloudFront would require an entirely different ingress security model.
- **No bastion/VPN**: operator access to VPC resources uses SSM Session Manager rather than SSH-over-VPN. This eliminates VPN infrastructure and credential management overhead but requires the SSM Messages VPC endpoint and SSM-compatible task configuration. Engineers who expect SSH-based access must adapt to the SSM workflow.
- **Single-account v1**: all environments (dev, staging, production) share a single AWS account, separated only by Terraform workspaces and resource naming. This is simpler to operate but provides weaker isolation than separate accounts. Cross-environment VPC routes are not configured (no VPC peering), so the shared-account risk is limited to IAM misconfiguration rather than network-layer bleed.

### Known Limitations

- **Single-region**: a full us-east-1 outage takes down the platform. No automatic failover to another region exists in v1.
- **IPv4 only**: IPv6 clients accessing the application via CloudFront are supported (CloudFront translates), but the internal VPC, ECS tasks, RDS, and Redis are IPv4 only. Future IPv6 adoption requires a VPC update.
- **No egress filtering by FQDN**: NAT Gateway provides IP-level egress but cannot filter by destination hostname. An ECS task can call any internet-accessible endpoint. FQDN-based egress filtering requires AWS Network Firewall (a v2 enhancement). Organizations with strict egress control requirements must implement this before v1 is considered production-ready in regulated environments.
- **Database subnet NACL complexity**: stateless NACLs on DB subnets require explicit ephemeral port range rules for TCP return traffic, which are broad (1024–65535). This is inherent to stateless NACL design and is mitigated by the security group layer, which remains the precise access control mechanism.

### Future Evolution

The network architecture is designed to evolve without a ground-up rebuild. Adding a third AZ extends the subnet layout with new CIDRs from the reserved blocks. Multi-region adds a peer VPC with non-overlapping CIDRs and Route 53 failover routing. IPv6 dual-stack adds to existing subnets without changing CIDR allocation. AWS Network Firewall inserts into existing route tables. All evolutions are additive to the existing design documented here, following the extension-over-modification principle established in docs/01-vision.md.

---

## Appendix: Quick Reference — Port and Protocol Summary

| Flow | Protocol | Port | Source | Destination |
|---|---|---|---|---|
| Client → CloudFront | TCP | 443 | Public internet | CloudFront edge PoP |
| CloudFront → ALB | TCP | 443 | CloudFront origin IPs | ALB (10.0.1.x, 10.0.2.x) |
| ALB → ECS | TCP | `<app_port>` | ALB SG | ECS Task SG |
| ECS → Redis | TCP | 6379 | ECS Task SG | Redis SG (10.0.110.x) |
| ECS → RDS | TCP | 5432 | ECS Task SG | RDS SG (10.0.100.x) |
| ECS → VPC Endpoints | TCP | 443 | ECS Task SG | VPC Endpoint SG (10.0.10.x, 10.0.20.x) |
| ECS → Internet (via NAT) | TCP | 443 | ECS Task ENI | NAT Gateway → Internet |
| RDS Replication | Internal | AWS-managed | RDS primary (A3) | RDS standby (B3) |
| Redis Replication | Internal | AWS-managed | Redis primary (A4) | Redis replica (B4) |

---

*This document is authoritative for all networking decisions in the CloudWalker v1.0 implementation. Changes to the network design require an update to this document and a corresponding Architecture Decision Record before Terraform implementation begins. Any discrepancy between this document and the Terraform implementation in `modules/network` is treated as an implementation defect.*

| Version | Date | Author | Summary |
|---|---|---|---|
| 1.0.0 | 2026-07-11 | CloudWalker Core Team | Initial network design specification |
