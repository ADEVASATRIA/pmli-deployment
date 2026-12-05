#!/usr/bin/env bash
# =============================================================================
# doku-snap-keygen.sh - ONE-TIME RSA 2048 key pair for DOKU SNAP (go-live only; not part of a release).
#
# Usage:  sudo ./scripts/doku-snap-keygen.sh [--dir /var/www/keys/doku]
# Env:    WEB_USER=www-data (owner of the private key: the PHP-FPM / queue user)
# Creates <dir>/private.pem (0600, WEB_USER) and <dir>/public.pem (0644); <dir> is 0700 WEB_USER.
# Refuses when either file already exists (never overwrites a key in use) and refuses a <dir>
# inside this repository. Prints ONLY the public key (to register in the DOKU Back Office).
# Afterwards (as the deploy user, without sudo):
#   ./scripts/env-set.sh DOKU_SNAP_PRIVATE_KEY_PATH <dir>/private.pem
# =============================================================================
set -Eeuo pipefail
umask 077

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

DIR="/var/www/keys/doku"
WEB_USER="${WEB_USER:-www-data}"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dir) [[ $# -ge 2 ]] || die "--dir needs a path"; DIR="${2%/}"; shift 2 ;;
    -h|--help) awk 'NR>1 && /^#/ {print; next} NR>1 {exit}' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) die "Unknown argument: $1" ;;
  esac
done

require_root
require_command openssl
[[ "${DIR}" =~ ^/[A-Za-z0-9._/-]+$ ]] || die "--dir harus path absolut tanpa spasi."
case "${DIR}/" in "${REPO_DIR}/"*) die "Kunci tidak boleh disimpan di dalam repo (${REPO_DIR})." ;; esac
id "${WEB_USER}" >/dev/null 2>&1 || die "User web '${WEB_USER}' tidak ada (set WEB_USER=...)."
PRIV="${DIR}/private.pem"; PUB="${DIR}/public.pem"
[[ ! -e "${PRIV}" && ! -e "${PUB}" ]] || die "Kunci sudah ada di ${DIR} (private.pem/public.pem). Tidak ditimpa."

install -d -m 0700 -o "${WEB_USER}" -g "${WEB_USER}" "${DIR}"
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "${PRIV}" 2>/dev/null
openssl pkey -in "${PRIV}" -pubout -out "${PUB}" 2>/dev/null
chown "${WEB_USER}:${WEB_USER}" "${PRIV}" "${PUB}"
chmod 600 "${PRIV}"; chmod 644 "${PUB}"

log_ok "Kunci dibuat di ${DIR} (private.pem 0600 ${WEB_USER}; isi private key TIDAK ditampilkan)."
echo "----- PUBLIC KEY (daftarkan di DOKU Back Office) -----"
cat "${PUB}"
echo "------------------------------------------------------"
log_info "Lalu (tanpa sudo): ./scripts/env-set.sh DOKU_SNAP_PRIVATE_KEY_PATH ${PRIV}"
