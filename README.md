# CloudWalker

CloudWalker runs a containerized HTTP service in two AWS Availability Zones. Terraform manages the network, edge, compute, data and monitoring resources. The sample service exposes `GET /` and `GET /health` without requiring database credentials.

**Release status** · Infrastructure code and a reference service are available for review. Live provisioning, failover, recovery drills, end-to-end deployment and security sign-off remain open. The [roadmap](docs/10-roadmap.md) defines the production acceptance criteria.

![CloudWalker target architecture](docs/cw.webp)

## Check the project locally

Use a fresh checkout, Terraform 1.10 or later and Node.js 24. Initialization downloads the locked providers. The tests use mock AWS data and only run plans.

```sh
terraform fmt -recursive -check terraform
terraform -chdir=terraform/backend init -backend=false
terraform -chdir=terraform/backend validate
terraform -chdir=terraform init -backend=false
terraform -chdir=terraform validate
terraform -chdir=terraform test
node app/test.mjs
```

Run `node app/server.mjs` and open [localhost](http://localhost:8080/health). The container uses an unprivileged user and reads the listening port from `PORT`.

## Configure an environment

1. Keep the independent bootstrap state under `terraform/backend` secure. Supply `aws_region` and optionally `project`. For an existing deployment, reuse its bucket and exact key. A different key can produce an empty state and a duplicate infrastructure plan.
2. Copy [backend.tfbackend.example](terraform/backend.tfbackend.example) to `terraform/local.tfbackend` and [platform.tfvars.example](terraform/platform.tfvars.example) to `terraform/local.tfvars`. Both local files are ignored. Use a separate state key per environment. Check the previous backend configuration before reinitializing an existing checkout.
3. Supply two available zone **IDs** in the same region and a private /16 through /20 CIDR. Keep existing subnet assignments when adopting live resources. Review changes to names, network rules and any replacement actions.
4. Provide a public Route 53 zone, a regional ACM certificate covering `origin.<hostname>`, and a us-east-1 ACM certificate covering the viewer hostname. Supply a random 32–128 character alphanumeric `TF_VAR_origin_token` from a secret store. Terraform stores this verification value in state. Restrict state, plan and distribution access.
5. Specify the exact GitHub repository and branch. Reuse the account's existing GitHub OIDC provider ARN if present. Choose RDS and Redis sizes supported in both zones and confirm the SNS email subscription after provisioning.

For a fresh checkout with a configured backend and AWS credentials, the review commands are

```sh
terraform -chdir=terraform init -backend-config=local.tfbackend
terraform -chdir=terraform plan -var-file=local.tfvars
```

**Cost warning** · A future deployment with no image digest still provisions the two NAT gateways, ALB, RDS, Redis, WAF, logging and other billable resources. Seven optional interface endpoints add hourly charges in each AZ. The S3 gateway endpoint is always configured.

## Release flow

- Start without `image_digest` to prepare the ECR repository and optional Secrets Manager entries. Populate any requested secret versions outside Terraform. Use a least-privilege application database account. RDS manages the administrator password.
- Pull requests run [checks](.github/workflows/checks.yml) for Terraform, HTTP behavior, the Docker build and Trivy. Image publishing requires GitHub variables `PUBLISH_IMAGES=true`, `RELEASE_BRANCH`, `AWS_REGION`, `PUBLISHER_ROLE_ARN`, `ECR_URL` and optionally `ALERT_TOPIC_ARN`. Set these from the environment and Terraform outputs. Use main for automatic publication or dispatch manually on another trusted branch. The publisher has no Terraform deployment privileges.
- Supply the published SHA-256 digest in the environment inputs and review the updated plan. This enables the Fargate service, autoscaling and viewer DNS. **Removing the digest later plans removal of those resources.** For tracing, set `xray_image` to a public ECR X-Ray daemon image pinned by digest.
- After a separately approved deployment, run `node scripts/verify.mjs REGION PROJECT-ENV HOSTNAME` with AWS CLI read access. See the [operations guide](docs/operations.md) for remaining checks.

## Implementation map

| Requirements | Location |
| --- | --- |
| FR-002–010 | [VPC](terraform/vpc.tf), [routing](terraform/route_tables.tf), [security groups](terraform/security_groups.tf), [endpoints](terraform/vpc_endpoints.tf) |
| FR-011–014 | [ALB, WAF, CloudFront and DNS](terraform/edge.tf) |
| FR-015–020 | [ECS](terraform/compute.tf), [data and secrets](terraform/storage.tf), [OIDC](terraform/github.tf) |
| FR-021–023 | [S3 bootstrap](terraform/backend), [native state locking](terraform/backend.tf) |
| FR-024–034 | [CI and optional image publishing](.github/workflows/checks.yml), [read-only checks](scripts/verify.mjs), [rollback](docs/operations.md) |
| FR-035–040 | [Alarms](terraform/monitoring.tf), [Athena log table](terraform/logs.tf), [tracing](app/server.mjs) |
| FR-041–046 | [Migration procedure](docs/operations.md), [ECR and IAM](terraform/compute.tf), [AWS Backup](terraform/backup.tf) |

The numbered design documents describe the target architecture. The current root keeps existing Terraform addresses. The sample app does not exercise PostgreSQL or Redis. Automated infrastructure deployment, schema migration jobs, account-wide compliance controls and live acceptance evidence remain outstanding.
