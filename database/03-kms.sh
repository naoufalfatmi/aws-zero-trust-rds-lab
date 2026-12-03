#!/usr/bin/env bash
# Customer managed KMS key for RDS storage, snapshots and the RDS-managed secret.
set -euo pipefail
source config/env.sh; source config/state.sh
if [ -z "${KMS_KEY_ARN:-}" ]; then
  save KMS_KEY_ARN "$(aws kms create-key --description "zt-lab RDS encryption key" \
    --tags TagKey=project,TagValue=zt-lab --query KeyMetadata.Arn --output text)"
  aws kms create-alias --alias-name alias/zt-rds --target-key-id "$KMS_KEY_ARN"
  aws kms enable-key-rotation --key-id "$KMS_KEY_ARN"
fi
aws kms get-key-rotation-status --key-id "$KMS_KEY_ARN" --query KeyRotationEnabled --output text | sed 's/^/  key rotation enabled: /'
