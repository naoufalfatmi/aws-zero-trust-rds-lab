#!/usr/bin/env bash
# Teardown: deletes every resource the zt lab created in ca-central-1, so nothing keeps billing.
# Run in AWS CloudShell (ca-central-1) as naoufal-admin, from the repo root:
#   bash teardown/99-teardown.sh
# It finds resources by their lab names/tags, so it does not need config/state.env.
# Safe to run more than once: anything already gone is skipped.
set -uo pipefail
export AWS_REGION="ca-central-1" AWS_DEFAULT_REGION="ca-central-1" AWS_PAGER=""
ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
say () { echo; echo "== $*"; }
try () { "$@" >/dev/null 2>&1 && echo "   ok: ${*:1:4}" || echo "   skip: ${*:1:4}"; }

read -r -p "This permanently deletes the zt lab in account ${ACCOUNT_ID}. Type DELETE to continue: " ok
[ "$ok" = "DELETE" ] || { echo "Cancelled."; exit 1; }

# ---------------------------------------------------------------- RDS
say "RDS instances (zt-db, zt-db-restored)"
for db in zt-db zt-db-restored; do
  st="$(aws rds describe-db-instances --db-instance-identifier "$db" --query 'DBInstances[0].DBInstanceStatus' --output text 2>/dev/null)" || { echo "   $db not found"; continue; }
  echo "   $db status: $st"
  if [ "$st" = "stopped" ]; then
    echo "   starting $db so deletion protection can be turned off (a few minutes)..."
    aws rds start-db-instance --db-instance-identifier "$db" >/dev/null
    aws rds wait db-instance-available --db-instance-identifier "$db"
  fi
  try aws rds modify-db-instance --db-instance-identifier "$db" --no-deletion-protection --apply-immediately
  sleep 20
  try aws rds delete-db-instance --db-instance-identifier "$db" --skip-final-snapshot --delete-automated-backups
done
for db in zt-db zt-db-restored; do
  aws rds describe-db-instances --db-instance-identifier "$db" >/dev/null 2>&1 && { echo "   waiting for $db to be deleted (5-10 min)..."; aws rds wait db-instance-deleted --db-instance-identifier "$db"; }
done

say "Manual DB snapshots and leftover automated backups"
for s in $(aws rds describe-db-snapshots --snapshot-type manual --query "DBSnapshots[?starts_with(DBInstanceIdentifier,'zt-')].DBSnapshotIdentifier" --output text); do
  try aws rds delete-db-snapshot --db-snapshot-identifier "$s"
done
for arn in $(aws rds describe-db-instance-automated-backups --query "DBInstanceAutomatedBackups[?starts_with(DBInstanceIdentifier,'zt-')].DBInstanceAutomatedBackupsArn" --output text); do
  try aws rds delete-db-instance-automated-backup --db-instance-automated-backups-arn "$arn"
done

say "RDS parameter group and subnet group"
try aws rds delete-db-parameter-group --db-parameter-group-name zt-pg16
try aws rds delete-db-subnet-group --db-subnet-group-name zt-db-subnets

say "RDS-managed master secrets (rds!db-...)"
for s in $(aws secretsmanager list-secrets --include-planned-deletion --query "SecretList[?starts_with(Name,'rds!db')].ARN" --output text); do
  try aws secretsmanager delete-secret --secret-id "$s" --force-delete-without-recovery
done

# ---------------------------------------------------------------- EC2 + network
VPC_ID="$(aws ec2 describe-vpcs --filters Name=tag:Name,Values=zt-vpc --query 'Vpcs[0].VpcId' --output text)"
[ "$VPC_ID" = "None" ] && VPC_ID=""
say "EC2 instances in the lab VPC (${VPC_ID:-none})"
if [ -n "$VPC_ID" ]; then
  ids="$(aws ec2 describe-instances --filters Name=vpc-id,Values="$VPC_ID" Name=instance-state-name,Values=pending,running,stopping,stopped --query 'Reservations[].Instances[].InstanceId' --output text)"
  if [ -n "$ids" ]; then
    aws ec2 terminate-instances --instance-ids $ids >/dev/null && echo "   terminating $ids"
    aws ec2 wait instance-terminated --instance-ids $ids
  fi

  say "EC2 Instance Connect Endpoint and VPC endpoints"
  for e in $(aws ec2 describe-instance-connect-endpoints --filters Name=vpc-id,Values="$VPC_ID" --query 'InstanceConnectEndpoints[?State!=`delete-complete`].InstanceConnectEndpointId' --output text); do
    try aws ec2 delete-instance-connect-endpoint --instance-connect-endpoint-id "$e"
  done
  vpces="$(aws ec2 describe-vpc-endpoints --filters Name=vpc-id,Values="$VPC_ID" --query 'VpcEndpoints[?State!=`deleted`].VpcEndpointId' --output text)"
  [ -n "$vpces" ] && try aws ec2 delete-vpc-endpoints --vpc-endpoint-ids $vpces

  echo "   waiting for network interfaces to be released..."
  for i in $(seq 1 30); do
    n="$(aws ec2 describe-network-interfaces --filters Name=vpc-id,Values="$VPC_ID" --query 'length(NetworkInterfaces)' --output text)"
    [ "$n" = "0" ] && break; sleep 20
  done

  say "Security groups (rules first, then the groups)"
  sgs="$(aws ec2 describe-security-groups --filters Name=vpc-id,Values="$VPC_ID" --query "SecurityGroups[?GroupName!='default'].GroupId" --output text)"
  for sg in $sgs; do
    ing="$(aws ec2 describe-security-groups --group-ids "$sg" --query 'SecurityGroups[0].IpPermissions' --output json)"
    egr="$(aws ec2 describe-security-groups --group-ids "$sg" --query 'SecurityGroups[0].IpPermissionsEgress' --output json)"
    [ "$ing" != "[]" ] && aws ec2 revoke-security-group-ingress --group-id "$sg" --ip-permissions "$ing" >/dev/null 2>&1
    [ "$egr" != "[]" ] && aws ec2 revoke-security-group-egress --group-id "$sg" --ip-permissions "$egr" >/dev/null 2>&1
  done
  for sg in $sgs; do try aws ec2 delete-security-group --group-id "$sg"; done

  say "Subnets, route tables, VPC"
  for s in $(aws ec2 describe-subnets --filters Name=vpc-id,Values="$VPC_ID" --query 'Subnets[].SubnetId' --output text); do
    try aws ec2 delete-subnet --subnet-id "$s"
  done
  for rt in $(aws ec2 describe-route-tables --filters Name=vpc-id,Values="$VPC_ID" --query 'RouteTables[?length(Associations[?Main==`true`])==`0`].RouteTableId' --output text); do
    try aws ec2 delete-route-table --route-table-id "$rt"
  done
  try aws ec2 delete-vpc --vpc-id "$VPC_ID"
fi

# ---------------------------------------------------------------- Monitoring
say "CloudTrail trail, alarms, SNS topic, log groups"
try aws cloudtrail delete-trail --name zt-trail
try aws cloudwatch delete-alarms --alarm-names zt-unauthorized-api-calls zt-failed-db-logins
for t in $(aws sns list-topics --query "Topics[?ends_with(TopicArn,':zt-security-alerts')].TopicArn" --output text); do
  try aws sns delete-topic --topic-arn "$t"
done
for lg in $(aws logs describe-log-groups --query "logGroups[?starts_with(logGroupName,'/zt/') || starts_with(logGroupName,'/aws/rds/instance/zt-') || logGroupName=='RDSOSMetrics'].logGroupName" --output text); do
  try aws logs delete-log-group --log-group-name "$lg"
done

say "GuardDuty (stops the per-event billing)"
for d in $(aws guardduty list-detectors --query 'DetectorIds' --output text); do
  try aws guardduty delete-detector --detector-id "$d"
done

say "S3 buckets"
for b in "zt-artifacts-${ACCOUNT_ID}-${AWS_REGION}" "zt-trail-${ACCOUNT_ID}-${AWS_REGION}"; do
  aws s3api head-bucket --bucket "$b" >/dev/null 2>&1 || { echo "   $b not found"; continue; }
  v="$(aws s3api get-bucket-versioning --bucket "$b" --query Status --output text)"
  [ "$v" = "Enabled" ] && echo "   WARNING: $b has versioning on; delete old versions in the console if rb fails"
  try aws s3 rb "s3://$b" --force
done

# ---------------------------------------------------------------- KMS
say "KMS key alias/zt-rds (scheduled for deletion in 7 days, the minimum)"
KEY_ID="$(aws kms describe-key --key-id alias/zt-rds --query KeyMetadata.KeyId --output text 2>/dev/null)"
if [ -n "$KEY_ID" ]; then
  try aws kms delete-alias --alias-name alias/zt-rds
  try aws kms schedule-key-deletion --key-id "$KEY_ID" --pending-window-in-days 7
else echo "   alias/zt-rds not found"; fi

# ---------------------------------------------------------------- IAM (global)
say "IAM users db-admin and db-analyst"
for u in db-admin db-analyst; do
  aws iam get-user --user-name "$u" >/dev/null 2>&1 || { echo "   $u not found"; continue; }
  aws iam delete-login-profile --user-name "$u" >/dev/null 2>&1
  for k in $(aws iam list-access-keys --user-name "$u" --query 'AccessKeyMetadata[].AccessKeyId' --output text); do aws iam delete-access-key --user-name "$u" --access-key-id "$k"; done
  for m in $(aws iam list-mfa-devices --user-name "$u" --query 'MFADevices[].SerialNumber' --output text); do
    aws iam deactivate-mfa-device --user-name "$u" --serial-number "$m"; aws iam delete-virtual-mfa-device --serial-number "$m" >/dev/null 2>&1
  done
  for g in $(aws iam list-groups-for-user --user-name "$u" --query 'Groups[].GroupName' --output text); do aws iam remove-user-from-group --user-name "$u" --group-name "$g"; done
  for p in $(aws iam list-attached-user-policies --user-name "$u" --query 'AttachedPolicies[].PolicyArn' --output text); do aws iam detach-user-policy --user-name "$u" --policy-arn "$p"; done
  for p in $(aws iam list-user-policies --user-name "$u" --query 'PolicyNames' --output text); do aws iam delete-user-policy --user-name "$u" --policy-name "$p"; done
  try aws iam delete-user --user-name "$u"
done

say "IAM groups"
for g in zt-mfa-required zt-db-admins zt-db-analysts; do
  for p in $(aws iam list-attached-group-policies --group-name "$g" --query 'AttachedPolicies[].PolicyArn' --output text 2>/dev/null); do aws iam detach-group-policy --group-name "$g" --policy-arn "$p"; done
  try aws iam delete-group --group-name "$g"
done

say "IAM roles and instance profile"
aws iam remove-role-from-instance-profile --instance-profile-name zt-app-profile --role-name zt-app-role >/dev/null 2>&1
try aws iam delete-instance-profile --instance-profile-name zt-app-profile
for r in zt-app-role zt-cloudtrail-to-cwl zt-rds-monitoring-role; do
  for p in $(aws iam list-attached-role-policies --role-name "$r" --query 'AttachedPolicies[].PolicyArn' --output text 2>/dev/null); do aws iam detach-role-policy --role-name "$r" --policy-arn "$p"; done
  for p in $(aws iam list-role-policies --role-name "$r" --query 'PolicyNames' --output text 2>/dev/null); do aws iam delete-role-policy --role-name "$r" --policy-name "$p"; done
  try aws iam delete-role --role-name "$r"
done

say "Customer managed policies"
for name in ZT-Enforce-MFA ZT-RDS-Admin-LeastPrivilege ZT-Analytics-ReadOnly; do
  arn="arn:aws:iam::${ACCOUNT_ID}:policy/$name"
  for v in $(aws iam list-policy-versions --policy-arn "$arn" --query 'Versions[?IsDefaultVersion==`false`].VersionId' --output text 2>/dev/null); do aws iam delete-policy-version --policy-arn "$arn" --version-id "$v"; done
  try aws iam delete-policy --policy-arn "$arn"
done

echo; echo "Done. Run: bash teardown/verify-teardown.sh   to confirm nothing is left."
echo "naoufal-admin and the root user were NOT touched."
