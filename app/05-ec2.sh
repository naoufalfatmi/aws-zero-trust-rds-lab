#!/usr/bin/env bash
# Private app-tier EC2 with no public IP and IMDSv2, a least-privilege instance role, and an artifact bucket.
set -euo pipefail
source config/env.sh; source config/state.sh

echo "== Private artifact bucket for the RDS CA bundle and app scripts"
BUCKET="zt-artifacts-${ACCOUNT_ID}-${AWS_REGION}"
if ! aws s3api head-bucket --bucket "$BUCKET" 2>/dev/null; then
  aws s3api create-bucket --bucket "$BUCKET" --create-bucket-configuration LocationConstraint="$AWS_REGION" >/dev/null
  aws s3api put-public-access-block --bucket "$BUCKET" --public-access-block-configuration \
    BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
fi
save ARTIFACT_BUCKET "$BUCKET"
curl -fsS -o /tmp/global-bundle.pem https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem
aws s3 cp /tmp/global-bundle.pem "s3://$BUCKET/certs/global-bundle.pem" >/dev/null
printf 'DB_ENDPOINT=%s\nDB_SECRET_ARN=%s\nAWS_REGION=%s\nBUCKET=%s\n' "$DB_ENDPOINT" "$DB_SECRET_ARN" "$AWS_REGION" "$BUCKET" > /tmp/app.env
aws s3 cp /tmp/app.env "s3://$BUCKET/app/app.env" >/dev/null
aws s3 cp app/app-test.sh "s3://$BUCKET/app/app-test.sh" >/dev/null

echo "== Instance role: read one secret, decrypt with one key, read one bucket"
if ! aws iam get-role --role-name zt-app-role >/dev/null 2>&1; then
  aws iam create-role --role-name zt-app-role --assume-role-policy-document \
    '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"ec2.amazonaws.com"},"Action":"sts:AssumeRole"}]}' >/dev/null
fi
cat > /tmp/app-policy.json <<JSON
{"Version":"2012-10-17","Statement":[
 {"Sid":"ReadDbSecretOnly","Effect":"Allow","Action":"secretsmanager:GetSecretValue","Resource":"$DB_SECRET_ARN"},
 {"Sid":"DecryptWithRdsKeyOnly","Effect":"Allow","Action":"kms:Decrypt","Resource":"$KMS_KEY_ARN"},
 {"Sid":"ReadArtifactsOnly","Effect":"Allow","Action":"s3:GetObject","Resource":"arn:aws:s3:::$BUCKET/*"}]}
JSON
aws iam put-role-policy --role-name zt-app-role --policy-name zt-app-least-privilege --policy-document file:///tmp/app-policy.json
if ! aws iam get-instance-profile --instance-profile-name zt-app-profile >/dev/null 2>&1; then
  aws iam create-instance-profile --instance-profile-name zt-app-profile >/dev/null
  aws iam add-role-to-instance-profile --instance-profile-name zt-app-profile --role-name zt-app-role
  sleep 15
fi

echo "== Launch zt-app in the private subnet, no public IP, IMDSv2 only"
if [ -z "${APP_INSTANCE_ID:-}" ]; then
  AMI="$(aws ssm get-parameters --names /aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64 --query 'Parameters[0].Value' --output text)"
  save APP_INSTANCE_ID "$(aws ec2 run-instances --image-id "$AMI" --instance-type t4g.micro \
    --network-interfaces "DeviceIndex=0,SubnetId=$SUBNET_APP_A,Groups=$SG_APP,AssociatePublicIpAddress=false" \
    --iam-instance-profile Name=zt-app-profile \
    --metadata-options HttpTokens=required,HttpEndpoint=enabled \
    --block-device-mappings 'DeviceName=/dev/xvda,Ebs={VolumeSize=8,VolumeType=gp3,Encrypted=true}' \
    --tag-specifications "$(tagspec instance zt-app)" "$(tagspec volume zt-app-root)" \
    --query 'Instances[0].InstanceId' --output text)"
fi
aws ec2 wait instance-running --instance-ids "$APP_INSTANCE_ID"
aws ec2 describe-instances --instance-ids "$APP_INSTANCE_ID" --query \
  'Reservations[0].Instances[0].{State:State.Name,PrivateIP:PrivateIpAddress,PublicIP:PublicIpAddress,IMDS:MetadataOptions.HttpTokens}' --output table
