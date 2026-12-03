#!/usr/bin/env bash
# Scenario: an attacker tries the "leaked" db-analyst access key from outside.
# Prompts for the key (nothing is saved to disk). Every call except GetCallerIdentity should be denied:
# the key has no MFA, so ZT-Enforce-MFA blocks it, and the analyst role is read-only anyway.
set -uo pipefail
read -r -p "Leaked access key ID: " K
read -r -s -p "Leaked secret access key: " S; echo
run () { echo "--- $*"; env -u AWS_SESSION_TOKEN AWS_ACCESS_KEY_ID="$K" AWS_SECRET_ACCESS_KEY="$S" AWS_DEFAULT_REGION=ca-central-1 aws "$@" 2>&1 | tail -2; }
echo "Attack window starts: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
run sts get-caller-identity --query Arn --output text
run rds describe-db-instances --query 'DBInstances[].DBInstanceIdentifier'
run rds create-db-snapshot --db-instance-identifier zt-db --db-snapshot-identifier zt-exfil-copy
run iam list-users --query 'Users[].UserName'
run secretsmanager list-secrets --query 'SecretList[].Name'
echo "Attack window ends: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
