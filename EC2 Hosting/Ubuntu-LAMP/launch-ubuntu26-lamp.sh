#!/usr/bin/env bash
# Launch one Ubuntu 26.04 LTS EC2 instance and install LAMP from user-data.sh.
# Account-specific values belong in config.env. See README.md and config.env.example.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
USER_DATA_FILE="${SCRIPT_DIR}/user-data.sh"
CLI_KEY_NAME="${1:-}"

die() {
  echo "$1" >&2
  exit 1
}

is_ipv4_cidr() {
  local cidr="$1" ip octet o1 o2 o3 o4
  [[ "${cidr}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/([0-9]|[1-2][0-9]|3[0-2])$ ]] || return 1
  ip="${cidr%/*}"
  IFS=. read -r o1 o2 o3 o4 <<<"${ip}"
  for octet in "${o1}" "${o2}" "${o3}" "${o4}"; do
    ((10#${octet} <= 255)) || return 1
  done
}

apply_if_set() {
  local name="$1" value="$2"
  if [[ -n "${value}" ]]; then
    printf -v "${name}" '%s' "${value}"
  fi
}

replace_tcp_ingress() {
  local port="$1" cidr="$2" description="$3" existing
  existing="$(aws ec2 describe-security-groups \
    --region "${REGION}" \
    --group-ids "${SG_ID}" \
    --query "SecurityGroups[0].IpPermissions[?FromPort==\`${port}\` && ToPort==\`${port}\` && IpProtocol=='tcp']" \
    --output json)"
  if [[ "${existing}" != "[]" ]]; then
    aws ec2 revoke-security-group-ingress \
      --region "${REGION}" \
      --group-id "${SG_ID}" \
      --ip-permissions "${existing}"
  fi
  aws ec2 authorize-security-group-ingress \
    --region "${REGION}" \
    --group-id "${SG_ID}" \
    --ip-permissions "[{\"IpProtocol\":\"tcp\",\"FromPort\":${port},\"ToPort\":${port},\"IpRanges\":[{\"CidrIp\":\"${cidr}\",\"Description\":\"${description}\"}]}]"
}

command -v aws >/dev/null 2>&1 || die "Install the AWS CLI v2 and configure credentials."
[[ -f "${USER_DATA_FILE}" ]] || die "Missing ${USER_DATA_FILE}"

# Snapshot the parent environment so it outranks config.env.
ENV_AWS_REGION="${AWS_REGION-}"
ENV_AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION-}"
ENV_KEY_NAME="${KEY_NAME-}"
ENV_INSTANCE_TYPE="${INSTANCE_TYPE-}"
ENV_ARCH="${ARCH-}"
ENV_VOLUME_TYPE="${VOLUME_TYPE-}"
ENV_VOLUME_GB="${VOLUME_GB-}"
ENV_NAME_TAG="${NAME_TAG-}"
ENV_SG_NAME="${SG_NAME-}"
ENV_SSH_CIDR="${SSH_CIDR-}"
ENV_HTTP_CIDR="${HTTP_CIDR-}"
ENV_CPU_CREDITS="${CPU_CREDITS-}"

if [[ -f "${SCRIPT_DIR}/config.env" ]]; then
  # shellcheck disable=SC1091
  source "${SCRIPT_DIR}/config.env"
fi

apply_if_set AWS_REGION "${ENV_AWS_REGION}"
apply_if_set AWS_DEFAULT_REGION "${ENV_AWS_DEFAULT_REGION}"
apply_if_set KEY_NAME "${ENV_KEY_NAME}"
apply_if_set INSTANCE_TYPE "${ENV_INSTANCE_TYPE}"
apply_if_set ARCH "${ENV_ARCH}"
apply_if_set VOLUME_TYPE "${ENV_VOLUME_TYPE}"
apply_if_set VOLUME_GB "${ENV_VOLUME_GB}"
apply_if_set NAME_TAG "${ENV_NAME_TAG}"
apply_if_set SG_NAME "${ENV_SG_NAME}"
apply_if_set SSH_CIDR "${ENV_SSH_CIDR}"
apply_if_set HTTP_CIDR "${ENV_HTTP_CIDR}"
apply_if_set CPU_CREDITS "${ENV_CPU_CREDITS}"
apply_if_set KEY_NAME "${CLI_KEY_NAME}"

REGION="${AWS_REGION:-${AWS_DEFAULT_REGION:-$(aws configure get region 2>/dev/null || true)}}"
INSTANCE_TYPE="${INSTANCE_TYPE:-t3.small}"
ARCH="${ARCH:-amd64}"
VOLUME_TYPE="${VOLUME_TYPE:-gp3}"
VOLUME_GB="${VOLUME_GB:-20}"
NAME_TAG="${NAME_TAG:-ubuntu26-lamp}"
SG_NAME="${SG_NAME:-ubuntu26-lamp}"
SSH_CIDR="${SSH_CIDR:-}"
HTTP_CIDR="${HTTP_CIDR:-0.0.0.0/0}"
CPU_CREDITS="${CPU_CREDITS:-}"
KEY_NAME="${KEY_NAME:-}"

[[ -n "${REGION}" && "${REGION}" != "None" ]] || die "Set AWS_REGION in config.env, or run 'aws configure' with a default Region."
[[ -n "${KEY_NAME}" ]] || die "Set KEY_NAME in config.env or pass it: $0 <key-pair-name>"
[[ "${ARCH}" == "amd64" || "${ARCH}" == "arm64" ]] || die "ARCH must be amd64 or arm64."
[[ "${VOLUME_TYPE}" == "gp3" || "${VOLUME_TYPE}" == "gp2" ]] || die "VOLUME_TYPE must be gp3 or gp2."
[[ "${VOLUME_GB}" =~ ^[0-9]+$ ]] && ((VOLUME_GB >= 8 && VOLUME_GB <= 16384)) || die "VOLUME_GB must be an integer from 8 to 16384."
[[ "${NAME_TAG}" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,127}$ ]] || die "NAME_TAG must be 1-128 characters: letters, digits, '.', '_' or '-'."
[[ "${SG_NAME}" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,254}$ ]] || die "SG_NAME must be 1-255 characters: letters, digits, '.', '_' or '-'."
is_ipv4_cidr "${HTTP_CIDR}" || die "HTTP_CIDR must be an IPv4 CIDR, for example 0.0.0.0/0."
if [[ -n "${CPU_CREDITS}" && "${CPU_CREDITS}" != "standard" && "${CPU_CREDITS}" != "unlimited" ]]; then
  die "CPU_CREDITS must be standard, unlimited, or empty."
fi

if [[ -z "${SSH_CIDR}" ]]; then
  command -v curl >/dev/null 2>&1 || die "curl is required when SSH_CIDR is empty."
  MY_IP="$(curl -fsS https://checkip.amazonaws.com | tr -d '[:space:]')"
  [[ "${MY_IP}" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Could not determine this machine's public IPv4 address. Set SSH_CIDR."
  SSH_CIDR="${MY_IP}/32"
fi
is_ipv4_cidr "${SSH_CIDR}" || die "SSH_CIDR must be an IPv4 CIDR, for example 203.0.113.10/32."

AMI_PARAM="/aws/service/canonical/ubuntu/server/26.04/stable/current/${ARCH}/hvm/ebs-gp3/ami-id"
CANONICAL_OWNER="099720109477"
case "${ARCH}" in
  amd64) EXPECTED_ARCH="x86_64" ;;
  arm64) EXPECTED_ARCH="arm64" ;;
esac

echo "Checking AWS credentials in ${REGION}..."
aws sts get-caller-identity --region "${REGION}" >/dev/null
aws ec2 describe-key-pairs --region "${REGION}" --key-names "${KEY_NAME}" >/dev/null

SUPPORTED_ARCH="$(aws ec2 describe-instance-types \
  --region "${REGION}" \
  --instance-types "${INSTANCE_TYPE}" \
  --query 'InstanceTypes[0].ProcessorInfo.SupportedArchitectures' \
  --output text)"
if [[ " ${SUPPORTED_ARCH} " != *" ${EXPECTED_ARCH} "* ]]; then
  die "${INSTANCE_TYPE} supports [${SUPPORTED_ARCH}], which does not match ARCH=${ARCH}. Use t3.small with amd64, or t4g.small with arm64."
fi

echo "Resolving Ubuntu 26.04 ${ARCH} AMI..."
AMI_ID="$(aws ssm get-parameters \
  --region "${REGION}" \
  --names "${AMI_PARAM}" \
  --query 'Parameters[0].Value' \
  --output text)"
[[ "${AMI_ID}" =~ ^ami- ]] || die "No Ubuntu 26.04 AMI parameter in ${REGION}: ${AMI_PARAM}"

IMAGE_META="$(aws ec2 describe-images \
  --region "${REGION}" \
  --image-ids "${AMI_ID}" \
  --query 'Images[0].[OwnerId,RootDeviceName]' \
  --output text)"
OWNER_ID="${IMAGE_META%%$'\t'*}"
ROOT_DEVICE="${IMAGE_META#*$'\t'}"
[[ "${OWNER_ID}" == "${CANONICAL_OWNER}" ]] || die "AMI ${AMI_ID} is not owned by Canonical (owner ${OWNER_ID})."
echo "AMI ${AMI_ID} (${ROOT_DEVICE}), owner Canonical."

VPC_ID="$(aws ec2 describe-vpcs \
  --region "${REGION}" \
  --filters Name=is-default,Values=true \
  --query 'Vpcs[0].VpcId' \
  --output text)"
[[ -n "${VPC_ID}" && "${VPC_ID}" != "None" ]] || die "No default VPC in ${REGION}."

SUBNET_ID="$(aws ec2 describe-subnets \
  --region "${REGION}" \
  --filters Name=vpc-id,Values="${VPC_ID}" Name=default-for-az,Values=true \
  --query 'Subnets[0].SubnetId' \
  --output text)"
[[ -n "${SUBNET_ID}" && "${SUBNET_ID}" != "None" ]] || die "No default subnet in VPC ${VPC_ID}."

SG_ID="$(aws ec2 describe-security-groups \
  --region "${REGION}" \
  --filters Name=group-name,Values="${SG_NAME}" Name=vpc-id,Values="${VPC_ID}" \
  --query 'SecurityGroups[0].GroupId' \
  --output text)"

if [[ -z "${SG_ID}" || "${SG_ID}" == "None" ]]; then
  echo "Creating security group ${SG_NAME}..."
  SG_ID="$(aws ec2 create-security-group \
    --region "${REGION}" \
    --group-name "${SG_NAME}" \
    --description "Ubuntu 26 LAMP: HTTP, HTTPS, and SSH" \
    --vpc-id "${VPC_ID}" \
    --query 'GroupId' \
    --output text)"
else
  echo "Reusing security group ${SG_ID}."
fi

# Public 80/443 is the web site. SSH stays on SSH_CIDR. Rewriting these three
# rules each launch makes config.env changes take effect on an existing group.
replace_tcp_ingress 80 "${HTTP_CIDR}" "HTTP"
replace_tcp_ingress 443 "${HTTP_CIDR}" "HTTPS"
replace_tcp_ingress 22 "${SSH_CIDR}" "SSH"

echo "Launching ${INSTANCE_TYPE} in ${SUBNET_ID}..."
RUN_ARGS=(
  aws ec2 run-instances
  --region "${REGION}"
  --image-id "${AMI_ID}"
  --instance-type "${INSTANCE_TYPE}"
  --key-name "${KEY_NAME}"
  --subnet-id "${SUBNET_ID}"
  --security-group-ids "${SG_ID}"
  --associate-public-ip-address
  --metadata-options "HttpTokens=required,HttpEndpoint=enabled,HttpPutResponseHopLimit=1"
  --block-device-mappings "[{\"DeviceName\":\"${ROOT_DEVICE}\",\"Ebs\":{\"VolumeSize\":${VOLUME_GB},\"VolumeType\":\"${VOLUME_TYPE}\",\"Encrypted\":true,\"DeleteOnTermination\":true}}]"
  --user-data "file://${USER_DATA_FILE}"
  --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=${NAME_TAG}}]" "ResourceType=volume,Tags=[{Key=Name,Value=${NAME_TAG}-root}]"
)
if [[ -n "${CPU_CREDITS}" ]]; then
  RUN_ARGS+=(--credit-specification "CpuCredits=${CPU_CREDITS}")
fi

INSTANCE_ID="$("${RUN_ARGS[@]}" --query 'Instances[0].InstanceId' --output text)"

echo "Waiting for ${INSTANCE_ID} to pass status checks..."
aws ec2 wait instance-status-ok --region "${REGION}" --instance-ids "${INSTANCE_ID}"

PUBLIC_IP="$(aws ec2 describe-instances \
  --region "${REGION}" \
  --instance-ids "${INSTANCE_ID}" \
  --query 'Reservations[0].Instances[0].PublicIpAddress' \
  --output text)"

cat <<END

Instance:  ${INSTANCE_ID}
Public IP: ${PUBLIC_IP}
SSH:       ssh -i /path/to/${KEY_NAME}.pem ubuntu@${PUBLIC_IP}

Apache, MySQL, and PHP-FPM install on first boot. Until that finishes,
http://${PUBLIC_IP}/ may be the default Apache page or a connection error.
Watch progress with:
  ssh -i /path/to/${KEY_NAME}.pem ubuntu@${PUBLIC_IP} 'sudo tail -f /var/log/cloud-init-output.log'

MySQL local root uses socket authentication. On the instance: sudo mysql
The public IPv4 changes after a stop and start.
END
