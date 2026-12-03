#!/usr/bin/env bash
# MFA-enforced IAM users with least-privilege policies.
# Run from the repo root in AWS CloudShell as naoufal-admin:  bash iam/01-create-users.sh
set -euo pipefail
source config/env.sh
POL_DIR="iam/policies"
OUT_DIR="$(mktemp -d)"

echo "Account: ${ACCOUNT_ID:0:4}******** | Region: $AWS_REGION"

# 1) Fill in the account ID and validate every policy with IAM Access Analyzer
for f in zt-enforce-mfa zt-rds-admin-least-privilege zt-analytics-readonly; do
  sed "s/ACCOUNT_ID/${ACCOUNT_ID}/g" "$POL_DIR/$f.json" > "$OUT_DIR/$f.json"
  echo "--- Access Analyzer findings for $f (empty list = clean):"
  aws accessanalyzer validate-policy --policy-type IDENTITY_POLICY \
    --policy-document "file://$OUT_DIR/$f.json" \
    --query 'findings[].[findingType,issueCode,findingDetails]' --output text || echo "(validation unavailable, continuing)"
done

# 2) Create the customer managed policies (skip if they already exist)
create_policy () {
  local name="$1" file="$2" desc="$3"
  local arn="arn:aws:iam::${ACCOUNT_ID}:policy/${name}"
  if aws iam get-policy --policy-arn "$arn" >/dev/null 2>&1; then
    echo "Policy $name exists"
  else
    aws iam create-policy --policy-name "$name" --policy-document "file://$file" \
      --description "$desc" --tags Key=project,Value=zt-lab >/dev/null
    echo "Created policy $name"
  fi
}
create_policy ZT-Enforce-MFA               "$OUT_DIR/zt-enforce-mfa.json"               "Deny everything except MFA setup until the user signs in with MFA"
create_policy ZT-RDS-Admin-LeastPrivilege  "$OUT_DIR/zt-rds-admin-least-privilege.json"  "Operate only zt-* RDS resources in ca-central-1; no deletion, no public snapshots"
create_policy ZT-Analytics-ReadOnly        "$OUT_DIR/zt-analytics-readonly.json"        "Read-only RDS inventory, metrics and /aws/rds logs in ca-central-1"

# 3) Groups (permissions go on groups, never directly on users)
create_group () {
  local group="$1"; shift
  aws iam get-group --group-name "$group" >/dev/null 2>&1 || { aws iam create-group --group-name "$group" >/dev/null; echo "Created group $group"; }
  for p in "$@"; do
    aws iam attach-group-policy --group-name "$group" --policy-arn "arn:aws:iam::${ACCOUNT_ID}:policy/$p"
  done
}
create_group zt-mfa-required  ZT-Enforce-MFA
create_group zt-db-admins     ZT-RDS-Admin-LeastPrivilege
create_group zt-db-analysts   ZT-Analytics-ReadOnly

# 4) Users with console access. No forced reset: AWS's MFA policy blocks
#    password changes until MFA is set up, so a forced reset would lock them out.
create_user () {
  local user="$1" role_group="$2"
  if aws iam get-user --user-name "$user" >/dev/null 2>&1; then
    echo "User $user exists (password unchanged)"
  else
    aws iam create-user --user-name "$user" --tags Key=project,Value=zt-lab >/dev/null
    local pw="Zt-$(openssl rand -base64 18 | tr -d '/+=')-9a!"
    aws iam create-login-profile --user-name "$user" --password "$pw" --no-password-reset-required >/dev/null
    echo "Created $user  | temporary password (shown once, store it in your password manager): $pw"
  fi
  aws iam add-user-to-group --user-name "$user" --group-name zt-mfa-required
  aws iam add-user-to-group --user-name "$user" --group-name "$role_group"
}
create_user db-admin    zt-db-admins
create_user db-analyst  zt-db-analysts

echo
echo "Sign-in URL: https://${ACCOUNT_ID}.signin.aws.amazon.com/console"
echo "Next: sign in as each user, register a virtual MFA device, sign out, sign back in with MFA."
rm -rf "$OUT_DIR"
