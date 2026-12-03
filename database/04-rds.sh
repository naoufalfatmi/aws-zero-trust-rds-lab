#!/usr/bin/env bash
# Private, encrypted PostgreSQL with forced TLS and an RDS-managed rotating secret.
set -euo pipefail
source config/env.sh; source config/state.sh

echo "== DB subnet group (two private subnets, two AZs)"
aws rds describe-db-subnet-groups --db-subnet-group-name zt-db-subnets >/dev/null 2>&1 || \
aws rds create-db-subnet-group --db-subnet-group-name zt-db-subnets --db-subnet-group-description "zt-lab private DB subnets" \
  --subnet-ids "$SUBNET_DB_A" "$SUBNET_DB_B" --tags Key=project,Value=zt-lab >/dev/null

echo "== Parameter group: force TLS, log every connection"
aws rds describe-db-parameter-groups --db-parameter-group-name zt-pg16 >/dev/null 2>&1 || \
aws rds create-db-parameter-group --db-parameter-group-name zt-pg16 --db-parameter-group-family postgres16 \
  --description "zt-lab hardened PostgreSQL 16" --tags Key=project,Value=zt-lab >/dev/null
aws rds modify-db-parameter-group --db-parameter-group-name zt-pg16 --parameters \
  "ParameterName=rds.force_ssl,ParameterValue=1,ApplyMethod=pending-reboot" \
  "ParameterName=log_connections,ParameterValue=1,ApplyMethod=pending-reboot" >/dev/null

echo "== Enhanced Monitoring role"
if ! aws iam get-role --role-name zt-rds-monitoring-role >/dev/null 2>&1; then
  aws iam create-role --role-name zt-rds-monitoring-role --assume-role-policy-document \
    '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"monitoring.rds.amazonaws.com"},"Action":"sts:AssumeRole"}]}' >/dev/null
  aws iam attach-role-policy --role-name zt-rds-monitoring-role --policy-arn arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole
  sleep 10
fi
MON_ROLE_ARN="$(aws iam get-role --role-name zt-rds-monitoring-role --query Role.Arn --output text)"

echo "== Latest PostgreSQL 16 version available for db.t4g.micro"
PG_VERSION="$(aws rds describe-orderable-db-instance-options --engine postgres --db-instance-class db.t4g.micro \
  --query "OrderableDBInstanceOptions[?starts_with(EngineVersion,'16.')].EngineVersion" --output text | tr '\t' '\n' | sort -V | tail -1)"
echo "  using $PG_VERSION"

echo "== Create zt-db"
if ! aws rds describe-db-instances --db-instance-identifier zt-db >/dev/null 2>&1; then
  aws rds create-db-instance \
    --db-instance-identifier zt-db --db-name ztapp \
    --engine postgres --engine-version "$PG_VERSION" --db-instance-class db.t4g.micro \
    --allocated-storage 20 --storage-type gp3 \
    --master-username ztadmin --manage-master-user-password --master-user-secret-kms-key-id "$KMS_KEY_ARN" \
    --storage-encrypted --kms-key-id "$KMS_KEY_ARN" \
    --db-subnet-group-name zt-db-subnets --vpc-security-group-ids "$SG_DB" --no-publicly-accessible \
    --availability-zone ca-central-1a --no-multi-az \
    --db-parameter-group-name zt-pg16 --ca-certificate-identifier rds-ca-rsa2048-g1 \
    --backup-retention-period 7 --copy-tags-to-snapshot --deletion-protection --auto-minor-version-upgrade \
    --enable-cloudwatch-logs-exports postgresql upgrade \
    --monitoring-interval 60 --monitoring-role-arn "$MON_ROLE_ARN" \
    --tags Key=project,Value=zt-lab >/dev/null
fi
echo "  waiting for zt-db to become available (usually 10-20 min)..."
aws rds wait db-instance-available --db-instance-identifier zt-db
save DB_ENDPOINT "$(aws rds describe-db-instances --db-instance-identifier zt-db --query 'DBInstances[0].Endpoint.Address' --output text)"
save DB_SECRET_ARN "$(aws rds describe-db-instances --db-instance-identifier zt-db --query 'DBInstances[0].MasterUserSecret.SecretArn' --output text)"
aws rds describe-db-instances --db-instance-identifier zt-db --query \
  'DBInstances[0].{Status:DBInstanceStatus,Public:PubliclyAccessible,Encrypted:StorageEncrypted,CA:CACertificateIdentifier,Engine:EngineVersion,Logs:EnabledCloudwatchLogsExports}' --output table
