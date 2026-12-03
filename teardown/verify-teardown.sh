#!/usr/bin/env bash
# Lists anything from the zt lab that still exists. Empty output under each heading = clean.
export AWS_REGION="ca-central-1" AWS_DEFAULT_REGION="ca-central-1" AWS_PAGER=""
ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
h () { echo; echo "-- $*"; }
h "RDS instances";        aws rds describe-db-instances --query 'DBInstances[].[DBInstanceIdentifier,DBInstanceStatus]' --output text
h "RDS manual snapshots"; aws rds describe-db-snapshots --snapshot-type manual --query 'DBSnapshots[].DBSnapshotIdentifier' --output text
h "RDS retained backups"; aws rds describe-db-instance-automated-backups --query 'DBInstanceAutomatedBackups[].DBInstanceIdentifier' --output text
h "EC2 instances (not terminated)"; aws ec2 describe-instances --filters Name=instance-state-name,Values=pending,running,stopping,stopped --query 'Reservations[].Instances[].InstanceId' --output text
h "Lab VPC";              aws ec2 describe-vpcs --filters Name=tag:Name,Values=zt-vpc --query 'Vpcs[].VpcId' --output text
h "VPC endpoints";        aws ec2 describe-vpc-endpoints --query 'VpcEndpoints[?State!=`deleted`].VpcEndpointId' --output text
h "Elastic IPs";          aws ec2 describe-addresses --query 'Addresses[].PublicIp' --output text
h "S3 buckets";           aws s3api list-buckets --query 'Buckets[].Name' --output text
h "CloudTrail trails";    aws cloudtrail describe-trails --query 'trailList[].Name' --output text
h "CloudWatch alarms";    aws cloudwatch describe-alarms --query 'MetricAlarms[].AlarmName' --output text
h "Log groups";           aws logs describe-log-groups --query 'logGroups[].logGroupName' --output text
h "SNS topics";           aws sns list-topics --query 'Topics[].TopicArn' --output text
h "Secrets";              aws secretsmanager list-secrets --query 'SecretList[].Name' --output text
h "KMS zt key (should say PendingDeletion)"; aws kms list-keys --query 'Keys[].KeyId' --output text | tr '\t' '\n' | while read -r k; do
  aws kms describe-key --key-id "$k" --query 'KeyMetadata.[KeyId,KeyManager,KeyState,Description]' --output text 2>/dev/null | grep CUSTOMER; done
h "GuardDuty detectors in every Region"
for r in $(aws ec2 describe-regions --query 'Regions[].RegionName' --output text); do
  d="$(aws guardduty list-detectors --region "$r" --query 'DetectorIds' --output text 2>/dev/null)"; [ -n "$d" ] && echo "   $r: $d"
done
h "IAM users";            aws iam list-users --query 'Users[].UserName' --output text
h "IAM roles named zt-*"; aws iam list-roles --query "Roles[?starts_with(RoleName,'zt-')].RoleName" --output text
h "Customer policies";    aws iam list-policies --scope Local --query 'Policies[].PolicyName' --output text
echo; echo "Expected leftovers: IAM user naoufal-admin, and the zt KMS key in PendingDeletion until it is deleted after 7 days."
