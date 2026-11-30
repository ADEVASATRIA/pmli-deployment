#!/usr/bin/env bash
# =============================================================================
# env-set.sh - change ONE whitelisted key in the API's Laravel .env, safely.
#
# Usage:  ./scripts/env-set.sh KEY VALUE [--app APP_DIR]
#         Run as the deploy user WITHOUT sudo (refused as root). APP_DIR defaults to
#         APP_DIR from env/api.env (else /var/www/pmli-backend).
# Keys:   FRONTEND_URL (https://..., no trailing slash)   DB_QUEUE_RETRY_AFTER (number > 120)
#         MAIL_FROM_NAME   MAIL_FROM_ADDRESS (e-mail)   CACHE_STORE (database|file|redis|memcached)
#         QUEUE_CONNECTION (database|redis|beanstalkd|sqs). Any other key is refused
#         (secrets such as MAIL_PASSWORD / DB_* are edited by hand, never through this script).
# Does:   backup .env -> .env.bak-<timestamp> (same owner/mode), replace the line (or append it),
#         print old -> new, then `php artisan config:clear` as the .env owner.
# =============================================================================
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
refuse_root env-set.sh "$@"

KEY=""; VALUE=""; APP_ARG=""; POS=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --app) [[ $# -ge 2 ]] || die "--app needs a path"; APP_ARG="$2"; shift 2 ;;
    -h|--help) awk 'NR>1 && /^#/ {print; next} NR>1 {exit}' "${BASH_SOURCE[0]}"; exit 0 ;;
    -*) die "Unknown option: $1" ;;
    *) case "${POS}" in 0) KEY="$1" ;; 1) VALUE="$1" ;; *) die "Too many arguments (quote values containing spaces)." ;; esac; POS=$((POS + 1)); shift ;;
  esac
done
(( POS == 2 )) || die "Usage: $0 KEY VALUE [--app APP_DIR]"

# --- whitelist + value validation ---------------------------------------------------
QUOTE=0
case "${KEY}" in
  FRONTEND_URL)
    [[ "${VALUE}" =~ ^https://[A-Za-z0-9._~:/?\&=%#@+-]+$ ]] || die "FRONTEND_URL harus diawali https:// dan hanya berisi karakter URL biasa."
    [[ "${VALUE}" != */ ]] || die "FRONTEND_URL tidak boleh diakhiri garis miring '/'."
    [[ "${VALUE}" != *localhost* && "${VALUE}" != *127.0.0.1* ]] || die "FRONTEND_URL tidak boleh localhost." ;;
  DB_QUEUE_RETRY_AFTER)
    [[ "${VALUE}" =~ ^[0-9]+$ ]] && (( VALUE > 120 )) || die "DB_QUEUE_RETRY_AFTER harus angka > 120 (worker --timeout=120)." ;;
  MAIL_FROM_NAME)
    [[ "${VALUE}" =~ ^[A-Za-z0-9\ ._,\&@\(\)-]+$ ]] || die "MAIL_FROM_NAME hanya boleh huruf, angka, spasi dan . _ , & @ ( ) -"
    QUOTE=1 ;;
  MAIL_FROM_ADDRESS)
    [[ "${VALUE}" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] || die "MAIL_FROM_ADDRESS bukan alamat e-mail yang valid." ;;
  CACHE_STORE)
    [[ "${VALUE}" =~ ^(database|file|redis|memcached)$ ]] || die "CACHE_STORE harus salah satu: database, file, redis, memcached (bukan array/null)." ;;
  QUEUE_CONNECTION)
    [[ "${VALUE}" =~ ^(database|redis|beanstalkd|sqs)$ ]] || die "QUEUE_CONNECTION harus salah satu: database, redis, beanstalkd, sqs (bukan sync/null)." ;;
  *) die "Key '${KEY}' tidak diizinkan. Yang boleh: FRONTEND_URL DB_QUEUE_RETRY_AFTER MAIL_FROM_NAME MAIL_FROM_ADDRESS CACHE_STORE QUEUE_CONNECTION" ;;
esac

# --- locate the app -------------------------------------------------------------------
resolve_role api
[[ -z "${APP_ARG}" ]] || APP="${APP_ARG%/}"
ENVF="${APP}/.env"
[[ -f "${APP}/artisan" && -f "${ENVF}" ]] || die "${APP} bukan aplikasi Laravel (artisan/.env tidak ada)."
for c in php sudo timeout; do require_command "${c}"; done
OWNER="$(owner_of "${APP}")"
[[ "${OWNER}" != "root" ]] || die "${APP} dimiliki root; artisan tidak boleh dijalankan sebagai root."
if [[ "${OWNER}" != "$(id -un)" ]]; then require_sudo_n; fi
init_privs "${OWNER}"

ENV_TXT="$(run_as cat "${ENVF}")" || die "Tidak bisa membaca ${ENVF} sebagai ${OWNER}."
OLD="$(envv "${KEY}")"
if (( QUOTE )); then NEWLINE="${KEY}=\"${VALUE}\""; else NEWLINE="${KEY}=${VALUE}"; fi
if [[ "${OLD}" == "${VALUE}" ]]; then log_ok "${KEY} sudah bernilai '${VALUE}'. Tidak ada perubahan."; exit 0; fi

# --- backup, write in place (keeps owner/mode/inode), verify -----------------------------
BAK="${ENVF}.bak-$(timestamp)"
run_as cp -p -- "${ENVF}" "${BAK}"
log_ok "Backup: ${BAK}"
TMP="$(mktemp)"; trap 'rm -f -- "${TMP}"' EXIT
printf '%s\n' "${ENV_TXT}" | awk -v k="${KEY}" -v line="${NEWLINE}" '
  $0 ~ "^[[:space:]]*" k "=" { if (!done) { print line; done = 1 } ; next }
  { print }
  END { if (!done) print line }' > "${TMP}"
DUPES="$(printf '%s\n' "${ENV_TXT}" | grep -cE "^[[:space:]]*${KEY}=" || true)"
(( DUPES <= 1 )) || log_warn "${KEY} muncul ${DUPES}x di .env; duplikat dihapus, satu baris tersisa."
run_as tee "${ENVF}" < "${TMP}" >/dev/null
ENV_TXT="$(run_as cat "${ENVF}")"
[[ "$(envv "${KEY}")" == "${VALUE}" ]] || die "Verifikasi gagal: ${KEY} tidak bernilai '${VALUE}'. Pulihkan: cp -p ${BAK} ${ENVF}"
log_ok "${KEY}: '${OLD:-<kosong>}' -> '${VALUE}'"

cd "${APP}"
run_as php artisan config:clear || die ".env sudah diubah (backup: ${BAK}) tetapi config:clear GAGAL. Jalankan manual: cd ${APP} && php artisan config:clear"
log_info "Config cache dihapus. Cache dibangun ulang saat deploy berikutnya (php artisan config:cache); aplikasi memakai nilai baru mulai sekarang."
