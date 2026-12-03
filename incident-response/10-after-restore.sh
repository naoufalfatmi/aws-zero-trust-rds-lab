#!/usr/bin/env bash
# Recovery: after the console point-in-time restore creates zt-db-restored,
# give the app role access to the restored DB's new secret (and nothing more), and publish its connection settings.
set -euo pipefail
source config/env.sh; source config/state.sh
R=zt-db-restored
aws rds wait db-instance-available --db-instance-identifier "$R"
save RESTORED_ENDPOINT "$(aws rds describe-db-instances --db-instance-identifier $R --query 'DBInstances[0].Endpoint.Address' --output text)"
save RESTORED_SECRET_ARN "$(aws rds describe-db-instances --db-instance-identifier $R --query 'DBInstances[0].MasterUserSecret.SecretArn' --output text)"
if [ "$RESTORED_SECRET_ARN" = "None" ]; then echo "zt-db-restored has no managed secret: re-run the restore with 'Manage master credentials in AWS Secrets Manager' ticked."; exit 1; fi
cat > /tmp/app-policy.json <<JSON
{"Version":"2012-10-17","Statement":[
 {"Sid":"ReadDbSecretsOnly","Effect":"Allow","Action":"secretsmanager:GetSecretValue","Resource":["$DB_SECRET_ARN","$RESTORED_SECRET_ARN"]},
 {"Sid":"DecryptWithRdsKeyOnly","Effect":"Allow","Action":"kms:Decrypt","Resource":"$KMS_KEY_ARN"},
 {"Sid":"ReadArtifactsOnly","Effect":"Allow","Action":"s3:GetObject","Resource":"arn:aws:s3:::$ARTIFACT_BUCKET/*"}]}
JSON
aws iam put-role-policy --role-name zt-app-role --policy-name zt-app-least-privilege --policy-document file:///tmp/app-policy.json
printf 'DB_ENDPOINT=%s\nDB_SECRET_ARN=%s\nAWS_REGION=%s\nBUCKET=%s\n' "$RESTORED_ENDPOINT" "$RESTORED_SECRET_ARN" "$AWS_REGION" "$ARTIFACT_BUCKET" > /tmp/app-restored.env
aws s3 cp /tmp/app-restored.env "s3://$ARTIFACT_BUCKET/app/app-restored.env" >/dev/null
aws s3 cp app/ir-db.sh "s3://$ARTIFACT_BUCKET/app/ir-db.sh" >/dev/null
aws rds describe-db-instances --db-instance-identifier $R --query \
  'DBInstances[0].{Status:DBInstanceStatus,Public:PubliclyAccessible,Encrypted:StorageEncrypted,Restored:InstanceCreateTime}' --output table
