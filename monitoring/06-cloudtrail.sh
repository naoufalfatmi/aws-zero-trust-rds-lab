#!/usr/bin/env bash
# Multi-Region CloudTrail trail to a private S3 bucket and CloudWatch Logs, with log file validation.
set -euo pipefail
source config/env.sh; source config/state.sh
BUCKET="zt-trail-${ACCOUNT_ID}-${AWS_REGION}"
LOG_GROUP="/zt/cloudtrail"

echo "== Trail bucket (private, CloudTrail-only write access)"
if ! aws s3api head-bucket --bucket "$BUCKET" 2>/dev/null; then
  aws s3api create-bucket --bucket "$BUCKET" --create-bucket-configuration LocationConstraint="$AWS_REGION" >/dev/null
  aws s3api put-public-access-block --bucket "$BUCKET" --public-access-block-configuration \
    BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
fi
TRAIL_ARN="arn:aws:cloudtrail:${AWS_REGION}:${ACCOUNT_ID}:trail/zt-trail"
cat > /tmp/trail-bucket-policy.json <<JSON
{"Version":"2012-10-17","Statement":[
 {"Sid":"AWSCloudTrailAclCheck","Effect":"Allow","Principal":{"Service":"cloudtrail.amazonaws.com"},
  "Action":"s3:GetBucketAcl","Resource":"arn:aws:s3:::$BUCKET",
  "Condition":{"StringEquals":{"aws:SourceArn":"$TRAIL_ARN"}}},
 {"Sid":"AWSCloudTrailWrite","Effect":"Allow","Principal":{"Service":"cloudtrail.amazonaws.com"},
  "Action":"s3:PutObject","Resource":"arn:aws:s3:::$BUCKET/AWSLogs/$ACCOUNT_ID/*",
  "Condition":{"StringEquals":{"s3:x-amz-acl":"bucket-owner-full-control","aws:SourceArn":"$TRAIL_ARN"}}}]}
JSON
aws s3api put-bucket-policy --bucket "$BUCKET" --policy file:///tmp/trail-bucket-policy.json
save TRAIL_BUCKET "$BUCKET"

echo "== CloudWatch Logs group (30-day retention) and delivery role"
aws logs create-log-group --log-group-name "$LOG_GROUP" 2>/dev/null || true
aws logs put-retention-policy --log-group-name "$LOG_GROUP" --retention-in-days 30
LG_ARN="arn:aws:logs:${AWS_REGION}:${ACCOUNT_ID}:log-group:${LOG_GROUP}"
if ! aws iam get-role --role-name zt-cloudtrail-to-cwl >/dev/null 2>&1; then
  aws iam create-role --role-name zt-cloudtrail-to-cwl --assume-role-policy-document \
    '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"cloudtrail.amazonaws.com"},"Action":"sts:AssumeRole"}]}' >/dev/null
  sleep 10
fi
aws iam put-role-policy --role-name zt-cloudtrail-to-cwl --policy-name write-zt-cloudtrail-log-group --policy-document \
  "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Action\":[\"logs:CreateLogStream\",\"logs:PutLogEvents\"],\"Resource\":\"${LG_ARN}:log-stream:*\"}]}"
CWL_ROLE_ARN="$(aws iam get-role --role-name zt-cloudtrail-to-cwl --query Role.Arn --output text)"
sleep 10

echo "== Trail zt-trail: all Regions, global IAM events, log file validation"
if ! aws cloudtrail get-trail --name zt-trail >/dev/null 2>&1; then
  aws cloudtrail create-trail --name zt-trail --s3-bucket-name "$BUCKET" \
    --is-multi-region-trail --include-global-service-events --enable-log-file-validation \
    --cloud-watch-logs-log-group-arn "${LG_ARN}:*" --cloud-watch-logs-role-arn "$CWL_ROLE_ARN" \
    --tags-list Key=project,Value=zt-lab >/dev/null
fi
aws cloudtrail start-logging --name zt-trail
aws cloudtrail get-trail-status --name zt-trail --query '{IsLogging:IsLogging,LatestDelivery:LatestDeliveryTime,LatestCloudWatchLogsDelivery:LatestCloudWatchLogsDeliveryTime}' --output table
