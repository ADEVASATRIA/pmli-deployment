#!/usr/bin/env bash
# =============================================================================
# env-set.sh - change ONE whitelisted key safely: in the API's Laravel .env, or (--fe) in this
# repo's env/frontend.env.
#
# Usage:  ./scripts/env-set.sh KEY VALUE [--app APP_DIR]        # API VM: Laravel .env
#         ./scripts/env-set.sh --fe KEY VALUE                   # Frontend VM: env/frontend.env
#         Run as the deploy user WITHOUT sudo (refused as root). APP_DIR defaults to
#         APP_DIR from env/api.env (else /var/www/pmli-backend).
# API keys: FRONTEND_URL (https://..., no trailing slash)   DB_QUEUE_RETRY_AFTER (number > 120)
#         MAIL_FROM_NAME   MAIL_FROM_ADDRESS (e-mail)   CACHE_STORE (database|file|redis|memcached)
#         QUEUE_CONNECTION (database|redis|beanstalkd|sqs). Any other key is refused
#         (secrets such as MAIL_PASSWORD / DB_* are edited by hand, never through this script).
# --fe keys: FRONTEND_REPO_DIR (an existing git checkout) and FRONTEND_DIR (existing web root);
#         absolute paths only. env/frontend.env is created from env/frontend.env.example if missing.
# Does:   backup the file -> <file>.bak-<timestamp> (same owner/mode), replace the line (or append
#         it), print old -> new; API mode then runs `php artisan config:clear` as the .env owner.
# =============================================================================
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
refuse_root env-set.sh "$@"

KEY=""; VALUE=""; APP_ARG=""; POS=0; FE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --fe) FE=1; shift ;;
    --app) [[ $# -ge 2 ]] || die "--app needs a path"; APP_ARG="$2"; shift 2 ;;
    -h|--help) awk 'NR>1 && /^#/ {print; next} NR>1 {exit}' "${BASH_SOURCE[0]}"; exit 0 ;;
    -*) die "Unknown option: $1" ;;
    *) case "${POS}" in 0) KEY="$1" ;; 1) VALUE="$1" ;; *) die "Too many arguments (quote values containing spaces)." ;; esac; POS=$((POS + 1)); shift ;;
  esac
done
(( POS == 2 )) || die "Usage: $0 [--fe] KEY VALUE [--app APP_DIR]"
[[ -z "${APP_ARG}" || "${FE}" == "0" ]] || die "--app hanya untuk mode API (tanpa --fe)."

QUOTE=0
if (( FE )); then
  # --- frontend: env/frontend.env in the deployment repo ---------------------------------
  case "${KEY}" in
    FRONTEND_REPO_DIR|FRONTEND_DIR)
      [[ "${VALUE}" =~ ^/[A-Za-z0-9._/@+-]+$ ]] || die "${KEY} harus path absolut tanpa spasi/karakter khusus."
      VALUE="${VALUE%/}"
      [[ -d "${VALUE}" ]] || die "Direktori tidak ada: ${VALUE}"
      if [[ "${KEY}" == "FRONTEND_REPO_DIR" ]]; then [[ -d "${VALUE}/.git" ]] || die "${VALUE} bukan repo git (.git tidak ada)."; fi ;;
    *) die "Mode --fe hanya untuk: FRONTEND_REPO_DIR FRONTEND_DIR" ;;
  esac
  ENVF="${REPO_DIR}/env/frontend.env"
  if [[ ! -f "${ENVF}" ]]; then
    [[ -f "${ENVF}.example" ]] || die "Tidak ada ${ENVF} maupun contohnya."
    cp -- "${ENVF}.example" "${ENVF}"; chmod 600 "${ENVF}"
    log_ok "Dibuat ${ENVF} dari ${ENVF}.example"
  fi
  rd() { cat -- "$1"; }
  wr() { tee -- "$1"; }
  cpb() { cp -p -- "$1" "$2"; }
else
  # --- API: the Laravel .env ---------------------------------------------------------------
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
    *) die "Key '${KEY}' tidak diizinkan. Yang boleh: FRONTEND_URL DB_QUEUE_RETRY_AFTER MAIL_FROM_NAME MAIL_FROM_ADDRESS CACHE_STORE QUEUE_CONNECTION  (frontend: --fe FRONTEND_REPO_DIR|FRONTEND_DIR)" ;;
  esac
  resolve_role api
  [[ -z "${APP_ARG}" ]] || APP="${APP_ARG%/}"
  ENVF="${APP}/.env"
  [[ -f "${APP}/artisan" && -f "${ENVF}" ]] || die "${APP} bukan aplikasi Laravel (artisan/.env tidak ada)."
  for c in php sudo timeout; do require_command "${c}"; done
  OWNER="$(owner_of "${APP}")"
  [[ "${OWNER}" != "root" ]] || die "${APP} dimiliki root; artisan tidak boleh dijalankan sebagai root."
  if [[ "${OWNER}" != "$(id -un)" ]]; then require_sudo_n; fi
  init_privs "${OWNER}"
  rd() { run_as cat "$1"; }
  wr() { run_as tee "$1"; }
  cpb() { run_as cp -p -- "$1" "$2"; }
fi

ENV_TXT="$(rd "${ENVF}")" || die "Tidak bisa membaca ${ENVF}."
OLD="$(envv "${KEY}")"
if (( QUOTE )); then NEWLINE="${KEY}=\"${VALUE}\""; else NEWLINE="${KEY}=${VALUE}"; fi
if [[ "${OLD}" == "${VALUE}" ]]; then log_ok "${KEY} sudah bernilai '${VALUE}'. Tidak ada perubahan."; exit 0; fi

# --- backup, write in place (keeps owner/mode/inode), verify -----------------------------
BAK="${ENVF}.bak-$(timestamp)"
BN=1; while [[ -e "${BAK}" ]]; do BAK="${ENVF}.bak-$(timestamp)-${BN}"; BN=$((BN + 1)); done   # never overwrite an earlier backup
cpb "${ENVF}" "${BAK}"
log_ok "Backup: ${BAK}"
TMP="$(mktemp)"; trap 'rm -f -- "${TMP}"' EXIT
printf '%s\n' "${ENV_TXT}" | awk -v k="${KEY}" -v line="${NEWLINE}" '
  $0 ~ "^[[:space:]]*" k "=" { if (!done) { print line; done = 1 } ; next }
  { print }
  END { if (!done) print line }' > "${TMP}"
DUPES="$(printf '%s\n' "${ENV_TXT}" | grep -cE "^[[:space:]]*${KEY}=" || true)"
(( DUPES <= 1 )) || log_warn "${KEY} muncul ${DUPES}x di ${ENVF}; duplikat dihapus, satu baris tersisa."
wr "${ENVF}" < "${TMP}" >/dev/null
ENV_TXT="$(rd "${ENVF}")"
[[ "$(envv "${KEY}")" == "${VALUE}" ]] || die "Verifikasi gagal: ${KEY} tidak bernilai '${VALUE}'. Pulihkan: cp -p ${BAK} ${ENVF}"
log_ok "${KEY}: '${OLD:-<kosong>}' -> '${VALUE}'"

if (( FE )); then
  log_info "Selesai: ${ENVF} diperbarui; skrip berikutnya (deploy-release.sh, update-frontend.sh) memakai nilai ini."
else
  cd "${APP}"
  run_as php artisan config:clear || die ".env sudah diubah (backup: ${BAK}) tetapi config:clear GAGAL. Jalankan manual: cd ${APP} && php artisan config:clear"
  log_info "Config cache dihapus. Cache dibangun ulang saat deploy berikutnya (php artisan config:cache); aplikasi memakai nilai baru mulai sekarang."
fi
