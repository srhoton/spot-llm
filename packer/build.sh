#!/usr/bin/env bash
# Builds the AMI, moving to the next availability zone, then the next size, when AWS
# is out of capacity.
#   AWS_PROFILE=my-profile ./build.sh vpc-0123456789 [extra packer build arguments]
set -euo pipefail
cd "$(dirname "$0")"

vpc="${1:?Usage: ./build.sh VPC_ID [packer build arguments]}"
shift
AWS_REGION="${AWS_REGION:-us-west-2}"; export AWS_REGION
TIER="${SUBNET_TIER:-private}"
# The build only needs some NVIDIA GPU. The AMI runs on every GPU type in cuda_archs.
TYPES="${INSTANCE_TYPES:-g6.2xlarge g5.2xlarge g6e.2xlarge g4dn.2xlarge g7e.2xlarge}"

log="$(mktemp)"
trap 'rm -f "$log"' EXIT
packer init .

tried=0
for type in $TYPES; do
  zones="$(aws ec2 describe-instance-type-offerings --location-type availability-zone \
    --filters "Name=instance-type,Values=$type" --query 'InstanceTypeOfferings[].Location' --output text | tr -s '[:space:]' ',')"
  zones="${zones%,}"
  [[ -n "$zones" && "$zones" != None ]] || { echo "==> $type isn't offered in $AWS_REGION"; continue; }
  # One subnet per zone is enough.
  subnets="$(aws ec2 describe-subnets \
    --filters "Name=vpc-id,Values=$vpc" "Name=tag:tier,Values=$TIER" "Name=availability-zone,Values=$zones" \
    --query 'Subnets[].[AvailabilityZone,SubnetId]' --output text | sort | awk 'NF==2 && !seen[$1]++ {print $1 ":" $2}')"

  for entry in $subnets; do
    tried=1
    echo "==> Trying $type in ${entry%%:*}"
    if packer build -var "region=$AWS_REGION" -var "vpc_id=$vpc" -var "subnet_id=${entry#*:}" \
      -var "instance_type=$type" "$@" . 2>&1 | tee "$log"; then
      exit 0
    fi
    # Only a capacity problem is worth trying elsewhere.
    grep -q 'InsufficientInstanceCapacity' "$log" || exit 1
    echo "==> No capacity there, moving on"
  done
done

if (( tried )); then
  echo "No capacity in any zone. Try again later." >&2
else
  echo "No subnets tagged tier=$TIER in $vpc are in a zone that offers: $TYPES" >&2
fi
exit 1
