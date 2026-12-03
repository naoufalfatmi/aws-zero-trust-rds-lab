# Shared settings for every script in this repo. No secrets here.
export AWS_REGION="ca-central-1"
export AWS_DEFAULT_REGION="ca-central-1"
export PROJECT="zt"
export ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
