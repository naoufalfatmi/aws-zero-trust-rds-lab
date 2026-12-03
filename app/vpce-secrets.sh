#!/usr/bin/env bash
# Secrets Manager interface endpoint: $0.011/hour. Create only while testing, then delete.
# Usage: bash app/vpce-secrets.sh up | down
set -euo pipefail
source config/env.sh; source config/state.sh
case "${1:-}" in
  up)
    save VPCE_SECRETS "$(aws ec2 create-vpc-endpoint --vpc-id "$VPC_ID" --vpc-endpoint-type Interface \
      --service-name "com.amazonaws.${AWS_REGION}.secretsmanager" --subnet-ids "$SUBNET_APP_A" \
      --security-group-ids "$SG_VPCE" --private-dns-enabled \
      --tag-specifications "$(tagspec vpc-endpoint zt-vpce-secrets)" --query VpcEndpoint.VpcEndpointId --output text)"
    echo "Created. Wait about 2 minutes for it to become available." ;;
  down)
    aws ec2 delete-vpc-endpoints --vpc-endpoint-ids "$VPCE_SECRETS" >/dev/null && echo "Deleted $VPCE_SECRETS"
    sed -i '/^export VPCE_SECRETS=/d' config/state.env ;;
  *) echo "usage: $0 up|down"; exit 1 ;;
esac
