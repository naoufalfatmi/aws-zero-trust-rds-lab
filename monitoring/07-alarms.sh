#!/usr/bin/env bash
# Two detections with email alerts.
#   Alarm 1: unauthorized API calls (CIS AWS Foundations / Security Hub control CloudWatch.2 filter)
#   Alarm 2: failed PostgreSQL logins on zt-db
# Usage: bash monitoring/07-alarms.sh you@example.com
set -euo pipefail
source config/env.sh; source config/state.sh
EMAIL="${1:?usage: $0 your-email}"

echo "== SNS topic + email subscription (confirm the email AWS sends you)"
save SNS_TOPIC_ARN "$(aws sns create-topic --name zt-security-alerts --tags Key=project,Value=zt-lab --query TopicArn --output text)"
aws sns subscribe --topic-arn "$SNS_TOPIC_ARN" --protocol email --notification-endpoint "$EMAIL" >/dev/null

echo "== Alarm 1: unauthorized API calls (from CloudTrail)"
aws logs put-metric-filter --log-group-name /zt/cloudtrail --filter-name zt-unauthorized-api-calls \
  --filter-pattern '{($.errorCode="*UnauthorizedOperation") || ($.errorCode="AccessDenied*")}' \
  --metric-transformations metricName=UnauthorizedAPICalls,metricNamespace=ZT/Security,metricValue=1,defaultValue=0
aws cloudwatch put-metric-alarm --alarm-name zt-unauthorized-api-calls \
  --alarm-description "AccessDenied or UnauthorizedOperation seen in CloudTrail" \
  --namespace ZT/Security --metric-name UnauthorizedAPICalls --statistic Sum --period 300 \
  --evaluation-periods 1 --threshold 1 --comparison-operator GreaterThanOrEqualToThreshold \
  --treat-missing-data notBreaching --alarm-actions "$SNS_TOPIC_ARN"

echo "== Alarm 2: failed database logins (from the PostgreSQL log export)"
aws logs put-metric-filter --log-group-name /aws/rds/instance/zt-db/postgresql --filter-name zt-failed-db-logins \
  --filter-pattern '"password authentication failed"' \
  --metric-transformations metricName=FailedDBLogins,metricNamespace=ZT/Security,metricValue=1,defaultValue=0
aws cloudwatch put-metric-alarm --alarm-name zt-failed-db-logins \
  --alarm-description "3+ failed PostgreSQL logins on zt-db within 5 minutes" \
  --namespace ZT/Security --metric-name FailedDBLogins --statistic Sum --period 300 \
  --evaluation-periods 1 --threshold 3 --comparison-operator GreaterThanOrEqualToThreshold \
  --treat-missing-data notBreaching --alarm-actions "$SNS_TOPIC_ARN"

aws s3 cp app/fail-logins.sh "s3://$ARTIFACT_BUCKET/app/fail-logins.sh" >/dev/null
aws cloudwatch describe-alarms --alarm-names zt-unauthorized-api-calls zt-failed-db-logins \
  --query 'MetricAlarms[].{Alarm:AlarmName,State:StateValue,Threshold:Threshold}' --output table
