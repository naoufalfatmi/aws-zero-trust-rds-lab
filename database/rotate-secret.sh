#!/usr/bin/env bash
# Rotates the RDS-managed master password now and shows the secret versions before and after.
set -euo pipefail
source config/env.sh; source config/state.sh
show () { aws secretsmanager describe-secret --secret-id "$DB_SECRET_ARN" \
  --query '{Name:Name,LastRotated:LastRotatedDate,NextRotation:NextRotationDate,Versions:VersionIdsToStages}' --output json; }
echo "== BEFORE"; show
aws rds modify-db-instance --db-instance-identifier zt-db --rotate-master-user-password --apply-immediately >/dev/null
echo "== Rotation requested. Waiting 60 s..."; sleep 60
echo "== AFTER (a new version should now hold AWSCURRENT)"; show
