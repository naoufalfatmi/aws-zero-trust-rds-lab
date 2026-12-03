#!/usr/bin/env bash
# Private VPC with no internet gateway and no NAT, plus micro-segmented security groups.
set -euo pipefail
source config/env.sh; source config/state.sh

echo "== VPC"
if [ -z "${VPC_ID:-}" ]; then
  save VPC_ID "$(aws ec2 create-vpc --cidr-block 10.0.0.0/16 --tag-specifications "$(tagspec vpc zt-vpc)" --query Vpc.VpcId --output text)"
  aws ec2 modify-vpc-attribute --vpc-id "$VPC_ID" --enable-dns-support '{"Value":true}'
  aws ec2 modify-vpc-attribute --vpc-id "$VPC_ID" --enable-dns-hostnames '{"Value":true}'
fi

echo "== Subnets (all private)"
mk_subnet () { # var name cidr az
  if [ -z "${!1:-}" ]; then
    save "$1" "$(aws ec2 create-subnet --vpc-id "$VPC_ID" --cidr-block "$3" --availability-zone "$4" \
      --tag-specifications "$(tagspec subnet "$2")" --query Subnet.SubnetId --output text)"
  fi
}
mk_subnet SUBNET_APP_A zt-private-app-a 10.0.1.0/24  ca-central-1a
mk_subnet SUBNET_DB_A  zt-private-db-a  10.0.11.0/24 ca-central-1a
mk_subnet SUBNET_DB_B  zt-private-db-b  10.0.12.0/24 ca-central-1b

echo "== Route tables (local routes only, no 0.0.0.0/0)"
if [ -z "${RT_APP:-}" ]; then
  save RT_APP "$(aws ec2 create-route-table --vpc-id "$VPC_ID" --tag-specifications "$(tagspec route-table zt-rt-app)" --query RouteTable.RouteTableId --output text)"
  aws ec2 associate-route-table --route-table-id "$RT_APP" --subnet-id "$SUBNET_APP_A" >/dev/null
fi
if [ -z "${RT_DB:-}" ]; then
  save RT_DB "$(aws ec2 create-route-table --vpc-id "$VPC_ID" --tag-specifications "$(tagspec route-table zt-rt-db)" --query RouteTable.RouteTableId --output text)"
  aws ec2 associate-route-table --route-table-id "$RT_DB" --subnet-id "$SUBNET_DB_A" >/dev/null
  aws ec2 associate-route-table --route-table-id "$RT_DB" --subnet-id "$SUBNET_DB_B" >/dev/null
fi

echo "== S3 gateway endpoint for package repos and the artifact bucket"
if [ -z "${VPCE_S3:-}" ]; then
  save VPCE_S3 "$(aws ec2 create-vpc-endpoint --vpc-id "$VPC_ID" --vpc-endpoint-type Gateway \
    --service-name "com.amazonaws.${AWS_REGION}.s3" --route-table-ids "$RT_APP" \
    --tag-specifications "$(tagspec vpc-endpoint zt-vpce-s3)" --query VpcEndpoint.VpcEndpointId --output text)"
fi
save S3_PL "$(aws ec2 describe-managed-prefix-lists --filters Name=prefix-list-name,Values="com.amazonaws.${AWS_REGION}.s3" --query 'PrefixLists[0].PrefixListId' --output text)"

echo "== Security groups"
mk_sg () { # var name description
  if [ -z "${!1:-}" ]; then
    local id; id="$(aws ec2 create-security-group --vpc-id "$VPC_ID" --group-name "$2" --description "$3" \
      --tag-specifications "$(tagspec security-group "$2")" --query GroupId --output text)"
    # remove the default allow-all egress rule: nothing leaves unless explicitly allowed
    aws ec2 revoke-security-group-egress --group-id "$id" --ip-permissions '[{"IpProtocol":"-1","IpRanges":[{"CidrIp":"0.0.0.0/0"}]}]' >/dev/null
    save "$1" "$id"
  fi
}
mk_sg SG_EICE zt-sg-eice "EC2 Instance Connect Endpoint"
mk_sg SG_APP  zt-sg-app  "App tier EC2"
mk_sg SG_DB   zt-sg-db   "RDS PostgreSQL - app tier only"
mk_sg SG_VPCE zt-sg-vpce "Interface endpoints - app tier only"

rule () { aws ec2 "$1" --group-id "$2" --ip-permissions "$3" >/dev/null 2>&1 || true; }
# EICE -> app : SSH only
rule authorize-security-group-egress  "$SG_EICE" "[{\"IpProtocol\":\"tcp\",\"FromPort\":22,\"ToPort\":22,\"UserIdGroupPairs\":[{\"GroupId\":\"$SG_APP\"}]}]"
rule authorize-security-group-ingress "$SG_APP"  "[{\"IpProtocol\":\"tcp\",\"FromPort\":22,\"ToPort\":22,\"UserIdGroupPairs\":[{\"GroupId\":\"$SG_EICE\",\"Description\":\"SSH from EIC Endpoint only\"}]}]"
# app -> db : PostgreSQL only
rule authorize-security-group-egress  "$SG_APP"  "[{\"IpProtocol\":\"tcp\",\"FromPort\":5432,\"ToPort\":5432,\"UserIdGroupPairs\":[{\"GroupId\":\"$SG_DB\"}]}]"
rule authorize-security-group-ingress "$SG_DB"   "[{\"IpProtocol\":\"tcp\",\"FromPort\":5432,\"ToPort\":5432,\"UserIdGroupPairs\":[{\"GroupId\":\"$SG_APP\",\"Description\":\"PostgreSQL from app tier only\"}]}]"
# app -> interface endpoints : HTTPS only
rule authorize-security-group-egress  "$SG_APP"  "[{\"IpProtocol\":\"tcp\",\"FromPort\":443,\"ToPort\":443,\"UserIdGroupPairs\":[{\"GroupId\":\"$SG_VPCE\"}]}]"
rule authorize-security-group-ingress "$SG_VPCE" "[{\"IpProtocol\":\"tcp\",\"FromPort\":443,\"ToPort\":443,\"UserIdGroupPairs\":[{\"GroupId\":\"$SG_APP\",\"Description\":\"HTTPS from app tier only\"}]}]"
# app -> S3 (gateway endpoint) : HTTPS only
rule authorize-security-group-egress  "$SG_APP"  "[{\"IpProtocol\":\"tcp\",\"FromPort\":443,\"ToPort\":443,\"PrefixListIds\":[{\"PrefixListId\":\"$S3_PL\",\"Description\":\"S3 via gateway endpoint\"}]}]"
# app -> VPC DNS resolver (VPC base + 2)
rule authorize-security-group-egress  "$SG_APP"  '[{"IpProtocol":"udp","FromPort":53,"ToPort":53,"IpRanges":[{"CidrIp":"10.0.0.2/32","Description":"VPC DNS"}]},{"IpProtocol":"tcp","FromPort":53,"ToPort":53,"IpRanges":[{"CidrIp":"10.0.0.2/32","Description":"VPC DNS"}]}]'

echo "== EC2 Instance Connect Endpoint for admin access without public IPs"
if [ -z "${EICE_ID:-}" ]; then
  save EICE_ID "$(aws ec2 create-instance-connect-endpoint --subnet-id "$SUBNET_APP_A" --security-group-ids "$SG_EICE" \
    --tag-specifications "$(tagspec instance-connect-endpoint zt-eice)" --query InstanceConnectEndpoint.InstanceConnectEndpointId --output text)"
fi
echo "Done. EIC Endpoint takes a few minutes to become available."
