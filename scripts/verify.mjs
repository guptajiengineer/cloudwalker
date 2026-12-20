import {execFileSync} from 'node:child_process';
import assert from 'node:assert/strict';
const [region,name,host] = process.argv.slice(2);
assert(region && name && host, 'Usage: node scripts/verify.mjs REGION PROJECT-ENV HOSTNAME');
function aws(...args) {
  return JSON.parse(execFileSync('aws',[...args,'--region',region,'--output','json','--no-cli-pager'],{encoding:'utf8'}));
}
const [service] = aws('ecs','describe-services','--cluster',name,'--services',name).services;
assert(service && service.runningCount >= 2 && service.runningCount === service.desiredCount,'ECS is below desired capacity');
assert.equal(service.deployments.length,1,'Deployment is in progress');
assert.equal(service.deployments[0].rolloutState,'COMPLETED');
const targets = aws('elbv2','describe-target-health','--target-group-arn',service.loadBalancers[0].targetGroupArn).TargetHealthDescriptions;
assert(targets.length >= service.desiredCount && targets.every(t=>t.TargetHealth.State==='healthy'),'Check ALB targets');
const [db] = aws('rds','describe-db-instances','--db-instance-identifier',name).DBInstances;
assert(db.MultiAZ && db.StorageEncrypted && !db.PubliclyAccessible && db.DBInstanceStatus==='available','Check RDS');
const [cache] = aws('elasticache','describe-replication-groups','--replication-group-id',name).ReplicationGroups;
assert(cache.Status==='available' && cache.MultiAZ==='enabled' && cache.TransitEncryptionEnabled && cache.AtRestEncryptionEnabled,'Check cache');
const response=await fetch('https://'+host+'/health',{redirect:'error',signal:AbortSignal.timeout(10000)});
assert.equal(response.status,200);
assert.equal((await response.json()).status,'ok');
console.log('ECS, targets, RDS, cache and HTTPS checks passed.');
