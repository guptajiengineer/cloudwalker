# CloudWalker operations

## Review and recovery

Record the commit, provider lock files, state key and version, current task definition, image digest and database recovery point before a release. Check that the account, region and workspace match the intended environment. Stop on unexpected replacements. Confirm the state still contains the expected VPC.

If an infrastructure update fails, pause concurrent changes. Inspect the state lock owner, failed AWS event and resources that succeeded. Compare a refresh-only plan with the last reviewed revision. Revert the offending code on a new branch and review a normal plan against the current state. Never restore an old state version as a substitute for reversing infrastructure. Recover a corrupted state only after preserving the current copy and reconciling real resources.

## Service incidents

1. Check ECS service events, stopped task reasons and ALB target health. Verify that the image digest still exists, the execution role can read each secret and the task port matches the target group. Inspect the service log group without printing environment values.
2. For launch failures, test ECR, S3, Logs and Secrets Manager from an authorized diagnostic workload in each application subnet. Verify DNS, NAT routes and endpoint security groups. Confirm that direct origin requests fail and viewer HTTPS succeeds.
3. The deployment circuit breaker needs a previous completed deployment for rollback. Restore the last known good digest in configuration if rollback occurs. Verify the running revision, desired capacity, error rate and latency before resuming changes.
4. For rotation failures, check version labels and database authentication with a restricted probe. Restore the previous version only if the corresponding credential still works. Replace affected tasks to reload injected secrets, then retry rotation and retire the old credential.

## Data and resilience

Use additive migrations first. Deploy code compatible with both schemas, backfill in bounded idempotent batches, compare counts and sample records, then switch reads. Remove old columns only after the rollback window closes and old tasks drain. Verify constraints, application errors and backups after cleanup.

During a separately approved nonproduction drill, record start time and baseline writes, initiate a controlled RDS or cache failover and observe reconnects through the service endpoint. Verify writes and cache repopulation. Restore a backup into isolated subnets, validate data integrity and measure recovery time and data loss against the requirements. Record evidence and remove drill resources after review.

## Acceptance evidence

Run the read-only verification script and save its result. It checks control-plane status and the public health response. Also verify both AZs, application-level database and cache connectivity, endpoint access, SNS delivery, alarm transitions, trace delivery and the Athena log table. Review GuardDuty, Security Hub and IAM Access Analyzer findings. Record evidence against the requirements before tagging a production release.
