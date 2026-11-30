#!/usr/bin/env bash
# Launch one Amazon Lightsail instance from the active WordPress blueprint.
# Account-specific values belong in config.env. See README.md and config.env.example.
# This script does not print the WordPress password or any SSH private key.

set -euo pipefail

export AWS_PAGER=""
export AWS_CLI_AUTO_PROMPT=off

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLI_INSTANCE_NAME="${1:-}"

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

is_resource_name() {
  local name="$1"
  [[ "${name}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,253}[A-Za-z0-9]$ ]]
}

apply_if_set() {
  local name="$1" value="$2"
  if [[ -n "${value}" ]]; then
    printf -v "${name}" '%s' "${value}"
  fi
}

wait_operation() {
  local op_id="$1" label="$2" meta status terminal message i
  [[ -n "${op_id}" && "${op_id}" != "None" ]] || die "Lightsail did not return an operation id for ${label}."
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 \
           21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
    meta="$(aws lightsail get-operation \
      --region "${REGION}" \
      --operation-id "${op_id}" \
      --query 'operation.[status,isTerminal]' \
      --output text 2>/dev/null || true)"
    status="${meta%%$'\t'*}"
    terminal="${meta#*$'\t'}"
    if [[ "${status}" == "Succeeded" ]]; then
      return 0
    fi
    if [[ "${terminal}" == "True" || "${status}" == "Failed" ]]; then
      message="$(aws lightsail get-operation \
        --region "${REGION}" \
        --operation-id "${op_id}" \
        --query 'operation.errorDetails.message' \
        --output text 2>/dev/null || true)"
      die "Lightsail ${label} ${status}: ${message}"
    fi
    sleep 10
  done
  die "Timed out waiting for Lightsail ${label}."
}

command -v aws >/dev/null 2>&1 || die "Install the AWS CLI v2 and configure credentials."

ENV_AWS_REGION="${AWS_REGION-}"
ENV_AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION-}"
ENV_INSTANCE_NAME="${INSTANCE_NAME-}"
ENV_AVAILABILITY_ZONE="${AVAILABILITY_ZONE-}"
ENV_BLUEPRINT_ID="${BLUEPRINT_ID-}"
ENV_BUNDLE_ID="${BUNDLE_ID-}"
ENV_IP_ADDRESS_TYPE="${IP_ADDRESS_TYPE-}"
ENV_STATIC_IP="${STATIC_IP-}"
ENV_STATIC_IP_NAME="${STATIC_IP_NAME-}"
ENV_KEY_PAIR_NAME="${KEY_PAIR_NAME-}"
ENV_SSH_CIDR="${SSH_CIDR-}"

if [[ -f "${SCRIPT_DIR}/config.env" ]]; then
  # shellcheck disable=SC1091
  source "${SCRIPT_DIR}/config.env"
fi

apply_if_set AWS_REGION "${ENV_AWS_REGION}"
apply_if_set AWS_DEFAULT_REGION "${ENV_AWS_DEFAULT_REGION}"
apply_if_set INSTANCE_NAME "${ENV_INSTANCE_NAME}"
apply_if_set AVAILABILITY_ZONE "${ENV_AVAILABILITY_ZONE}"
apply_if_set BLUEPRINT_ID "${ENV_BLUEPRINT_ID}"
apply_if_set BUNDLE_ID "${ENV_BUNDLE_ID}"
apply_if_set IP_ADDRESS_TYPE "${ENV_IP_ADDRESS_TYPE}"
apply_if_set STATIC_IP "${ENV_STATIC_IP}"
apply_if_set STATIC_IP_NAME "${ENV_STATIC_IP_NAME}"
apply_if_set KEY_PAIR_NAME "${ENV_KEY_PAIR_NAME}"
apply_if_set SSH_CIDR "${ENV_SSH_CIDR}"
apply_if_set INSTANCE_NAME "${CLI_INSTANCE_NAME}"

REGION="${AWS_REGION:-${AWS_DEFAULT_REGION:-$(aws configure get region 2>/dev/null || true)}}"
INSTANCE_NAME="${INSTANCE_NAME:-wordpress-1}"
AVAILABILITY_ZONE="${AVAILABILITY_ZONE:-}"
BLUEPRINT_ID="${BLUEPRINT_ID:-}"
BUNDLE_ID="${BUNDLE_ID:-nano_3_0}"
IP_ADDRESS_TYPE="${IP_ADDRESS_TYPE:-dualstack}"
STATIC_IP="${STATIC_IP:-true}"
STATIC_IP_NAME="${STATIC_IP_NAME:-}"
KEY_PAIR_NAME="${KEY_PAIR_NAME:-}"
SSH_CIDR="${SSH_CIDR:-}"

[[ -n "${REGION}" && "${REGION}" != "None" ]] || die "Set AWS_REGION in config.env, or run 'aws configure' with a default Region."
is_resource_name "${INSTANCE_NAME}" || die "INSTANCE_NAME must be 2-255 characters, start and end with a letter or digit, and contain only letters, digits, '.', '_', or '-'."
[[ "${IP_ADDRESS_TYPE}" == "dualstack" || "${IP_ADDRESS_TYPE}" == "ipv4" || "${IP_ADDRESS_TYPE}" == "ipv6" ]] || die "IP_ADDRESS_TYPE must be dualstack, ipv4, or ipv6."
[[ "${STATIC_IP}" == "true" || "${STATIC_IP}" == "false" ]] || die "STATIC_IP must be true or false."
if [[ "${STATIC_IP}" == "true" && "${IP_ADDRESS_TYPE}" == "ipv6" ]]; then
  die "A static IPv4 address requires IP_ADDRESS_TYPE=dualstack or ipv4."
fi
if [[ -z "${STATIC_IP_NAME}" ]]; then
  ((${#INSTANCE_NAME} <= 252)) || die "Set STATIC_IP_NAME. ${INSTANCE_NAME}-ip is longer than 255 characters."
  STATIC_IP_NAME="${INSTANCE_NAME}-ip"
fi
is_resource_name "${STATIC_IP_NAME}" || die "STATIC_IP_NAME must follow the same naming rules as INSTANCE_NAME."
if [[ "${SSH_CIDR}" == "auto" ]]; then
  command -v curl >/dev/null 2>&1 || die "curl is required when SSH_CIDR=auto."
  MY_IP="$(curl -fsS https://checkip.amazonaws.com | tr -d '[:space:]')"
  [[ "${MY_IP}" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Could not determine this machine's public IPv4 address. Set SSH_CIDR to a CIDR."
  SSH_CIDR="${MY_IP}/32"
elif [[ -n "${SSH_CIDR}" ]]; then
  is_ipv4_cidr "${SSH_CIDR}" || die "SSH_CIDR must be empty, auto, or an IPv4 CIDR such as 203.0.113.10/32."
fi

echo "Checking AWS credentials in ${REGION}..."
aws sts get-caller-identity --region "${REGION}" >/dev/null

ZONES="$(aws lightsail get-regions \
  --region "${REGION}" \
  --include-availability-zones \
  --query "regions[?name=='${REGION}'] | [0].availabilityZones[?state=='available'].zoneName" \
  --output text)"
[[ -n "${ZONES}" && "${ZONES}" != "None" ]] || die "Lightsail has no available Availability Zone in ${REGION}."
if [[ -z "${AVAILABILITY_ZONE}" ]]; then
  AVAILABILITY_ZONE="${ZONES%%$'\t'*}"
else
  ZONE_OK=0
  for zone in ${ZONES}; do
    if [[ "${zone}" == "${AVAILABILITY_ZONE}" ]]; then
      ZONE_OK=1
    fi
  done
  [[ "${ZONE_OK}" -eq 1 ]] || die "Availability Zone ${AVAILABILITY_ZONE} is not available for Lightsail in ${REGION}. Available: ${ZONES//$'\t'/, }"
fi

if [[ -z "${BLUEPRINT_ID}" ]]; then
  BLUEPRINT_IDS="$(aws lightsail get-blueprints \
    --region "${REGION}" \
    --query "blueprints[?isActive==\`true\` && name=='WordPress'].blueprintId" \
    --output text)"
  if [[ -z "${BLUEPRINT_IDS}" || "${BLUEPRINT_IDS}" == "None" ]]; then
    die "No active blueprint named WordPress in ${REGION}. Bitnami WordPress blueprints were deprecated on 2026-11-19."
  fi
  BLUEPRINT_ID=""
  BLUEPRINT_COUNT=0
  for candidate in ${BLUEPRINT_IDS}; do
    BLUEPRINT_COUNT=$((BLUEPRINT_COUNT + 1))
    BLUEPRINT_ID="${candidate}"
  done
  [[ "${BLUEPRINT_COUNT}" -eq 1 ]] || die "Multiple active WordPress blueprints (${BLUEPRINT_IDS//$'\t'/, }). Set BLUEPRINT_ID."
fi

BP_META="$(aws lightsail get-blueprints \
  --region "${REGION}" \
  --query "blueprints[?blueprintId=='${BLUEPRINT_ID}'].[isActive,minPower,name,version] | [0]" \
  --output text)"
[[ -n "${BP_META}" && "${BP_META}" != "None" ]] || die "Blueprint ${BLUEPRINT_ID} was not found in ${REGION}."
BP_ACTIVE="${BP_META%%$'\t'*}"
BP_REST="${BP_META#*$'\t'}"
BP_MIN_POWER="${BP_REST%%$'\t'*}"
BP_REST="${BP_REST#*$'\t'}"
BP_NAME="${BP_REST%%$'\t'*}"
BP_VERSION="${BP_REST#*$'\t'}"
[[ "${BP_ACTIVE}" == "True" ]] || die "Blueprint ${BLUEPRINT_ID} is inactive. Leave BLUEPRINT_ID empty to select the active WordPress blueprint."
[[ "${BP_NAME}" == "WordPress" ]] || die "Blueprint ${BLUEPRINT_ID} is ${BP_NAME}. This template launches WordPress."

BUNDLE_META="$(aws lightsail get-bundles \
  --region "${REGION}" \
  --query "bundles[?bundleId=='${BUNDLE_ID}'].[isActive,contains(supportedPlatforms, 'LINUX_UNIX'),power,price,ramSizeInGb,cpuCount,diskSizeInGb,transferPerMonthInGb] | [0]" \
  --output text)"
if [[ -z "${BUNDLE_META}" || "${BUNDLE_META}" == "None" ]]; then
  echo "Bundle ${BUNDLE_ID} was not found in ${REGION}. Active Linux bundles:" >&2
  aws lightsail get-bundles \
    --region "${REGION}" \
    --query "bundles[?isActive==\`true\` && contains(supportedPlatforms, 'LINUX_UNIX')].[bundleId,price,ramSizeInGb,cpuCount]" \
    --output table >&2 || true
  exit 1
fi
BUNDLE_ACTIVE="${BUNDLE_META%%$'\t'*}"
BUNDLE_REST="${BUNDLE_META#*$'\t'}"
BUNDLE_LINUX="${BUNDLE_REST%%$'\t'*}"
BUNDLE_REST="${BUNDLE_REST#*$'\t'}"
BUNDLE_POWER="${BUNDLE_REST%%$'\t'*}"
BUNDLE_REST="${BUNDLE_REST#*$'\t'}"
BUNDLE_PRICE="${BUNDLE_REST%%$'\t'*}"
BUNDLE_REST="${BUNDLE_REST#*$'\t'}"
BUNDLE_RAM="${BUNDLE_REST%%$'\t'*}"
BUNDLE_REST="${BUNDLE_REST#*$'\t'}"
BUNDLE_CPU="${BUNDLE_REST%%$'\t'*}"
BUNDLE_REST="${BUNDLE_REST#*$'\t'}"
BUNDLE_DISK="${BUNDLE_REST%%$'\t'*}"
BUNDLE_TRANSFER="${BUNDLE_REST#*$'\t'}"
[[ "${BUNDLE_ACTIVE}" == "True" ]] || die "Bundle ${BUNDLE_ID} is inactive."
[[ "${BUNDLE_LINUX}" == "True" ]] || die "Bundle ${BUNDLE_ID} is not a Linux bundle."
if [[ "${BP_MIN_POWER}" =~ ^[0-9]+$ && "${BUNDLE_POWER}" =~ ^[0-9]+$ ]] && ((BUNDLE_POWER < BP_MIN_POWER)); then
  die "Bundle ${BUNDLE_ID} (power ${BUNDLE_POWER}) is below the WordPress blueprint minimum (power ${BP_MIN_POWER})."
fi

if [[ -n "${KEY_PAIR_NAME}" ]]; then
  if ! aws lightsail get-key-pair --region "${REGION}" --key-pair-name "${KEY_PAIR_NAME}" >/dev/null 2>&1; then
    die "Key pair ${KEY_PAIR_NAME} was not found in ${REGION}."
  fi
fi

if aws lightsail get-instance --region "${REGION}" --instance-name "${INSTANCE_NAME}" --query 'instance.name' --output text >/dev/null 2>&1; then
  die "Instance ${INSTANCE_NAME} already exists in ${REGION}. Choose another INSTANCE_NAME."
fi

echo "Launching ${BLUEPRINT_ID} ${BP_VERSION} on ${BUNDLE_ID} in ${AVAILABILITY_ZONE}..."
CREATE_ARGS=(
  aws lightsail create-instances
  --region "${REGION}"
  --instance-names "${INSTANCE_NAME}"
  --availability-zone "${AVAILABILITY_ZONE}"
  --blueprint-id "${BLUEPRINT_ID}"
  --bundle-id "${BUNDLE_ID}"
  --ip-address-type "${IP_ADDRESS_TYPE}"
  --tags "key=Name,value=${INSTANCE_NAME}"
)
if [[ -n "${KEY_PAIR_NAME}" ]]; then
  CREATE_ARGS+=(--key-pair-name "${KEY_PAIR_NAME}")
fi
CREATE_OP="$("${CREATE_ARGS[@]}" --query 'operations[0].id' --output text)"
wait_operation "${CREATE_OP}" "instance create"

if [[ "${STATIC_IP}" == "true" ]]; then
  if ! aws lightsail get-static-ip --region "${REGION}" --static-ip-name "${STATIC_IP_NAME}" --query 'staticIp.name' --output text >/dev/null 2>&1; then
    echo "Allocating static IP ${STATIC_IP_NAME}..."
    ALLOC_OP="$(aws lightsail allocate-static-ip \
      --region "${REGION}" \
      --static-ip-name "${STATIC_IP_NAME}" \
      --query 'operations[0].id' \
      --output text)"
    wait_operation "${ALLOC_OP}" "static IP allocation"
  fi
  ATTACHED_TO="$(aws lightsail get-static-ip \
    --region "${REGION}" \
    --static-ip-name "${STATIC_IP_NAME}" \
    --query 'staticIp.[isAttached,attachedTo]' \
    --output text)"
  ATTACHED_FLAG="${ATTACHED_TO%%$'\t'*}"
  ATTACHED_INSTANCE="${ATTACHED_TO#*$'\t'}"
  if [[ "${ATTACHED_FLAG}" == "True" && "${ATTACHED_INSTANCE}" != "${INSTANCE_NAME}" ]]; then
    die "Static IP ${STATIC_IP_NAME} is already attached to ${ATTACHED_INSTANCE}."
  fi
  if [[ "${ATTACHED_FLAG}" != "True" ]]; then
    echo "Attaching static IP ${STATIC_IP_NAME}..."
    ATTACH_OP="$(aws lightsail attach-static-ip \
      --region "${REGION}" \
      --static-ip-name "${STATIC_IP_NAME}" \
      --instance-name "${INSTANCE_NAME}" \
      --query 'operations[0].id' \
      --output text)"
    wait_operation "${ATTACH_OP}" "static IP attach"
  fi
  PUBLIC_IP="$(aws lightsail get-static-ip \
    --region "${REGION}" \
    --static-ip-name "${STATIC_IP_NAME}" \
    --query 'staticIp.ipAddress' \
    --output text)"
else
  PUBLIC_IP="$(aws lightsail get-instance \
    --region "${REGION}" \
    --instance-name "${INSTANCE_NAME}" \
    --query 'instance.publicIpAddress' \
    --output text)"
fi

if [[ -n "${SSH_CIDR}" ]]; then
  echo "Allowing SSH from ${SSH_CIDR}..."
  OPEN_OP="$(aws lightsail open-instance-public-ports \
    --region "${REGION}" \
    --instance-name "${INSTANCE_NAME}" \
    --port-info "{\"fromPort\":22,\"toPort\":22,\"protocol\":\"tcp\",\"cidrs\":[\"${SSH_CIDR}\"]}" \
    --query 'operation.id' \
    --output text)"
  wait_operation "${OPEN_OP}" "SSH firewall rule"
fi

SSH_USER="$(aws lightsail get-instance-access-details \
  --region "${REGION}" \
  --instance-name "${INSTANCE_NAME}" \
  --protocol ssh \
  --query 'accessDetails.username' \
  --output text 2>/dev/null || true)"
[[ -n "${SSH_USER}" && "${SSH_USER}" != "None" ]] || SSH_USER="(see the Lightsail console Connect tab)"

if [[ -n "${KEY_PAIR_NAME}" ]]; then
  SSH_HINT="ssh -i /path/to/${KEY_PAIR_NAME}.pem ${SSH_USER}@${PUBLIC_IP}"
else
  SSH_HINT="Default key pair: LightsailDefaultKeyPair in ${REGION}. Download it outside this repo with 'aws lightsail download-default-key-pair', then: ssh -i /path/to/key.pem ${SSH_USER}@${PUBLIC_IP}"
fi
if [[ -n "${SSH_CIDR}" ]]; then
  SSH_RULE="TCP 22 also allows ${SSH_CIDR}."
else
  SSH_RULE="TCP 22 stays on the blueprint firewall."
fi

cat <<END

Instance:     ${INSTANCE_NAME}
Blueprint:    ${BLUEPRINT_ID} ${BP_VERSION}
Plan:         ${BUNDLE_ID} (${BUNDLE_CPU} vCPU, ${BUNDLE_RAM} GB RAM, ${BUNDLE_DISK} GB SSD, ${BUNDLE_TRANSFER} GB transfer, ${BUNDLE_PRICE} USD/month)
Public IP:    ${PUBLIC_IP}
Site:         http://${PUBLIC_IP}/
Admin:        http://${PUBLIC_IP}/wp-login.php
WP user:      user
SSH user:     ${SSH_USER}
SSH:          ${SSH_HINT}

The WordPress password is on the instance. After SSH works, run:
  cat ~/application_credentials
The Lightsail console can also show it: open the instance, then Retrieve default password.
Sign in as user, then change that password. This script does not read it.

${SSH_RULE}
Ports 80 and 443 stay on the blueprint firewall so the site is reachable.
The public address is static only while STATIC_IP=true and ${STATIC_IP_NAME} stays attached.
When you delete the instance, release that static IP. An unattached static IP is billed per hour.
END
