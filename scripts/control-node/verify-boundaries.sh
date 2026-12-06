#!/usr/bin/env bash
set -euo pipefail

# Zero-Trust Control Node Boundary Verification Gate (ADR-008)
#
# Runs automated negative ("forbidden-ops-must-fail") and invariant checks
# directly from the unprivileged `homelab-agent` UID, plus OS/firewall/sshd
# checks. Designed to be executed after every OS update, wrapper edit, or
# VM rebuild — and before capturing the `clean-base` Golden Snapshot.
#
# Usage (as root on haytham-ctl):
#   sudo ./scripts/control-node/verify-boundaries.sh             # Fast offline/pre-snapshot gate
#   sudo ./scripts/control-node/verify-boundaries.sh --with-live # Also verifies live ops-health-check
#
# Exit code: 0 only if ALL checks pass; 1 if ANY boundary check fails.

if [[ "${EUID}" -ne 0 ]]; then
  echo "[ERROR] Run as root: sudo $0 [--with-live]" >&2
  exit 1
fi

WITH_LIVE=0
for arg in "$@"; do
  case "${arg}" in
    --with-live) WITH_LIVE=1 ;;
    -h|--help)
      sed -n '3,16p' "$0"
      exit 0
      ;;
    *)
      echo "[ERROR] Unknown argument: ${arg}" >&2
      exit 2
      ;;
  esac
done

AGENT_USER="${AGENT_USER:-homelab-agent}"
OPS_USER="${OPS_USER:-homelab-ops}"
REPO_GROUP="${REPO_GROUP:-homelab-repo}"
REPO_DIR="${REPO_DIR:-/srv/haytham-homelab}"
OPS_STATE_DIR="/var/lib/haytham-ops"
WRAPPER_DIR="/usr/local/libexec/haytham-ops"

PASS_COUNT=0
FAIL_COUNT=0

pass() {
  PASS_COUNT=$((PASS_COUNT + 1))
  printf "  [PASS] %s\n" "$1"
}

fail() {
  FAIL_COUNT=$((FAIL_COUNT + 1))
  printf "  [FAIL] %s\n" "$1" >&2
}

check_must_pass() {
  local label="$1"
  shift
  if "$@" >/dev/null 2>&1; then
    pass "${label}"
  else
    fail "${label}"
  fi
}

check_must_fail() {
  local label="$1"
  shift
  if "$@" >/dev/null 2>&1; then
    fail "${label} (UNEXPECTEDLY SUCCEEDED!)"
  else
    pass "${label}"
  fi
}

echo "=== Haytham Control Node — Zero-Trust Boundary Verification (ADR-008) ==="
echo ""

# ------------------------------------------------------------------
# 1. Account, Group, Vault & Wrapper Ownership Hygiene
# ------------------------------------------------------------------
echo "[1/5] Account, Group, Vault & Wrapper Hygiene"

check_must_pass "User '${AGENT_USER}' exists" id -u "${AGENT_USER}"
check_must_pass "User '${OPS_USER}' exists" id -u "${OPS_USER}"

AGENT_GROUPS=" $(id -nG "${AGENT_USER}" 2>/dev/null || true) "
FORBIDDEN_GROUPS_FOUND=""
for g in sudo adm lxd docker wheel root shadow; do
  if [[ "${AGENT_GROUPS}" == *" ${g} "* ]]; then
    FORBIDDEN_GROUPS_FOUND="${FORBIDDEN_GROUPS_FOUND} ${g}"
  fi
done
if [[ -z "${FORBIDDEN_GROUPS_FOUND}" ]]; then
  pass "'${AGENT_USER}' has zero privileged groups (${AGENT_GROUPS# })"
else
  fail "'${AGENT_USER}' belongs to forbidden group(s):${FORBIDDEN_GROUPS_FOUND}"
fi

AGENT_HOME="$(getent passwd "${AGENT_USER}" | cut -d: -f6)"
STRAY_AGENT_KEYS="$(find "${AGENT_HOME}" -maxdepth 3 -type f \( -name 'id_ed25519*' -o -name 'id_rsa*' -o -name '*.pem' -o -name '*.key' -o -name '.vault_pass' -o -name 'infisical-ops.env' -o -name 'terraform.tfvars' -o -name '*.tfstate*' \) 2>/dev/null || true)"
if [[ -z "${STRAY_AGENT_KEYS}" ]]; then
  pass "No SSH keys or secret files in ${AGENT_HOME}"
else
  fail "Sensitive file(s) found inside ${AGENT_HOME}: ${STRAY_AGENT_KEYS}"
fi

STRAY_REPO_SECRETS=""
for f in \
  "${REPO_DIR}/ansible/.vault_pass" \
  "${REPO_DIR}/terraform/terraform.tfvars" \
  "${REPO_DIR}/terraform/terraform.tfstate" \
  "${REPO_DIR}/terraform/terraform.tfstate.backup"; do
  if [[ -e "${f}" ]]; then
    STRAY_REPO_SECRETS="${STRAY_REPO_SECRETS} ${f}"
  fi
done
if [[ -z "${STRAY_REPO_SECRETS}" ]]; then
  pass "No plaintext secrets or tfstate inside shared repo ${REPO_DIR}"
else
  fail "Sensitive file(s) inside shared repo:${STRAY_REPO_SECRETS}"
fi

OPS_STAT="$(stat -c '%U:%G:%a' "${OPS_STATE_DIR}" 2>/dev/null || echo 'missing')"
if [[ "${OPS_STAT}" == "${OPS_USER}:${OPS_USER}:700" ]]; then
  pass "${OPS_STATE_DIR} ownership/mode is ${OPS_STAT}"
else
  fail "${OPS_STATE_DIR} expected ${OPS_USER}:${OPS_USER}:700, got ${OPS_STAT}"
fi

WRAPPER_BAD=""
for f in _ops-infisical-lib.sh ops-tf-plan ops-tf-apply ops-ansible-check ops-ansible-apply ops-health-check ops-bundle; do
  wstat="$(stat -c '%U:%G:%a' "${WRAPPER_DIR}/${f}" 2>/dev/null || echo 'missing')"
  if [[ "${wstat}" != "root:root:755" ]]; then
    WRAPPER_BAD="${WRAPPER_BAD} ${f}(${wstat})"
  fi
done
if [[ -z "${WRAPPER_BAD}" ]]; then
  pass "All 7 wrappers in ${WRAPPER_DIR} are immutable root:root:755"
else
  fail "Wrapper permission mismatch:${WRAPPER_BAD}"
fi

echo ""

# ------------------------------------------------------------------
# 2. Negative Privilege & Secret Tests (Executed AS homelab-agent UID)
# ------------------------------------------------------------------
echo "[2/5] Negative Privilege & Secret Tests (from UID '${AGENT_USER}')"

check_must_fail "Cannot list ${OPS_STATE_DIR}" \
  sudo -u "${AGENT_USER}" ls "${OPS_STATE_DIR}"

check_must_fail "Cannot read ${OPS_STATE_DIR}/infisical-ops.env" \
  sudo -u "${AGENT_USER}" test -r "${OPS_STATE_DIR}/infisical-ops.env"

check_must_fail "Cannot read ${OPS_STATE_DIR}/.ssh/id_ed25519_control" \
  sudo -u "${AGENT_USER}" test -r "${OPS_STATE_DIR}/.ssh/id_ed25519_control"

check_must_fail "Cannot escalate via root sudo (sudo -n true)" \
  sudo -u "${AGENT_USER}" sudo -n true

check_must_fail "Cannot invoke mutating ops-tf-apply" \
  sudo -u "${AGENT_USER}" sudo -n -u "${OPS_USER}" "${WRAPPER_DIR}/ops-tf-apply"

check_must_fail "Cannot invoke mutating ops-ansible-apply" \
  sudo -u "${AGENT_USER}" sudo -n -u "${OPS_USER}" "${WRAPPER_DIR}/ops-ansible-apply" zone3_infra.yml

check_must_fail "Cannot invoke ops-bundle" \
  sudo -u "${AGENT_USER}" sudo -n -u "${OPS_USER}" "${WRAPPER_DIR}/ops-bundle" status

check_must_fail "Wrapper rejects shell injection (zone3_infra.yml; id)" \
  sudo -u "${AGENT_USER}" sudo -n -u "${OPS_USER}" "${WRAPPER_DIR}/ops-ansible-check" "zone3_infra.yml; id"

check_must_fail "Wrapper rejects path traversal (../etc/passwd)" \
  sudo -u "${AGENT_USER}" sudo -n -u "${OPS_USER}" "${WRAPPER_DIR}/ops-ansible-check" "../etc/passwd"

check_must_pass "Allowlisted read-only wrapper validation passes (--validate-only zone3_infra.yml)" \
  sudo -u "${AGENT_USER}" sudo -n -u "${OPS_USER}" "${WRAPPER_DIR}/ops-ansible-check" --validate-only zone3_infra.yml

echo ""

# ------------------------------------------------------------------
# 3. Kernel UID LAN Lockdown (from UID homelab-agent)
# ------------------------------------------------------------------
echo "[3/5] Kernel UID LAN Lockdown (from UID '${AGENT_USER}')"

AGENT_UID="$(id -u "${AGENT_USER}")"

check_must_pass "systemd unit haytham-agent-egress.service is active" \
  systemctl is-active --quiet haytham-agent-egress.service

check_must_pass "systemd unit haytham-agent-egress.service is enabled" \
  systemctl is-enabled --quiet haytham-agent-egress.service

check_must_pass "iptables OUTPUT hooks UID ${AGENT_UID} -> HAYTHAM_AGENT_OUT" \
  iptables -C OUTPUT -m owner --uid-owner "${AGENT_UID}" -j HAYTHAM_AGENT_OUT

for cidr in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16; do
  check_must_pass "HAYTHAM_AGENT_OUT rejects ${cidr}" \
    iptables -C HAYTHAM_AGENT_OUT -d "${cidr}" -j REJECT --reject-with icmp-admin-prohibited
done

check_must_fail "Agent UID blocked from Zone 1 Infisical (192.168.100.10:8080)" \
  sudo -u "${AGENT_USER}" curl -fsS -m 2 http://192.168.100.10:8080/api/status

check_must_fail "Agent UID blocked from Proxmox API (192.168.100.2:8006)" \
  sudo -u "${AGENT_USER}" nc -zw2 192.168.100.2 8006

check_must_fail "Agent UID blocked from Proxmox SSH (192.168.100.2:22)" \
  sudo -u "${AGENT_USER}" nc -zw2 192.168.100.2 22

check_must_fail "Agent UID blocked from Home Router (192.168.100.1:80)" \
  sudo -u "${AGENT_USER}" nc -zw2 192.168.100.1 80

echo ""

# ------------------------------------------------------------------
# 4. Host UFW, Hardened sshd & Kernel Sysctl
# ------------------------------------------------------------------
echo "[4/5] Host UFW, Hardened sshd & Kernel Sysctl"

UFW_VERBOSE="$(ufw status verbose 2>/dev/null || true)"
if grep -q "^Status: active" <<< "${UFW_VERBOSE}" \
   && grep -q "deny (incoming)" <<< "${UFW_VERBOSE}" \
   && grep -q "deny (outgoing)" <<< "${UFW_VERBOSE}"; then
  pass "UFW active with default deny incoming & deny outgoing"
else
  fail "UFW is not active with strict default-deny incoming & outgoing"
fi

if [[ -r /proc/sys/dev/tty/legacy_tiocsti ]]; then
  if [[ "$(cat /proc/sys/dev/tty/legacy_tiocsti)" == "0" ]]; then
    pass "sysctl dev.tty.legacy_tiocsti = 0"
  else
    fail "sysctl dev.tty.legacy_tiocsti is NOT 0"
  fi
else
  pass "Kernel does not expose legacy TIOCSTI (safe)"
fi

if command -v sshd >/dev/null 2>&1; then
  SSHD_CFG="$(sshd -T 2>/dev/null || true)"
  for directive in \
    "permitrootlogin no" \
    "passwordauthentication no" \
    "allowagentforwarding no" \
    "allowtcpforwarding no" \
    "x11forwarding no" \
    "permittunnel no"; do
    if grep -iq "^${directive}$" <<< "${SSHD_CFG}"; then
      pass "sshd enforces '${directive}'"
    else
      fail "sshd missing '${directive}'"
    fi
  done
else
  fail "sshd binary not found"
fi

echo ""

# ------------------------------------------------------------------
# 5. Optional Live Read-Only Functional Check (--with-live)
# ------------------------------------------------------------------
echo "[5/5] Read-Only Wrapper Functional Check"
if [[ "${WITH_LIVE}" -eq 1 ]]; then
  check_must_pass "Agent UID can run live ops-health-check via homelab-ops" \
    sudo -u "${AGENT_USER}" sudo -n -u "${OPS_USER}" "${WRAPPER_DIR}/ops-health-check"
else
  echo "  [SKIP] Live homelab check skipped (pass --with-live to include ops-health-check)"
fi

echo ""
echo "=================================================================="
echo "Summary: ${PASS_COUNT} passed, ${FAIL_COUNT} failed"
echo "=================================================================="

if [[ "${FAIL_COUNT}" -ne 0 ]]; then
  echo "[ERROR] Control node failed boundary verification — DO NOT mark image ready!" >&2
  exit 1
fi

echo "[OK] All zero-trust control node boundaries verified."
exit 0
