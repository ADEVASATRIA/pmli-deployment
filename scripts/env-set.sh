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
#         QUEUE_CONNECTION (database|redis|beanstalkd|sqs)   PAYMENT_SALES_EMAIL (e-mail)
#         PAYMENT_COURSE_SALES_ENABLED (true|false)   DB_QUEUE (queue name, default pmli-v2;
#         must be one of the worker's --queue list)
#         DOKU_SNAP_* (CLIENT_ID, CLIENT_SECRET [value never printed], PRIVATE_KEY_PATH,
#         DOKU_PUBLIC_KEY_PATH, CHANNEL_ID, NOTIFICATION_PATH, VA_<BANK>, VA_<BANK>_PREFIX for
#         BNI BRI MANDIRI BCA BSI PERMATA CIMB, QRIS_MERCHANT_ID, QRIS_TERMINAL_ID, QRIS_POSTAL_CODE)
#         PAYMENT_STATUS_CHECK_{MIN_AGE,THROTTLE,SNAP_THROTTLE,NOW_THROTTLE}_SECONDS and
#         DOKU_NOTIFICATION_MAX_AGE_SECONDS (numbers)
#         BRAND_NAME, BRAND_LOGO_URL (https), BRAND_PRIMARY_COLOR (#rrggbb), BRAND_SUPPORT_EMAIL,
#         BRAND_ADDRESS, CEN_AUTO_CATCH_UP_DAYS (0-365), CEN_OPT_OUT_PATH (/path),
#         CERTIFICATE_NUMBER_MIN_LENGTH (1-50), COURSE_CODE_MAX_DURATION_DAYS (1-3650),
#         COURSE_CODE_ONLINE_LOCATION_PATTERN (PHP regex, stored in single quotes). Any other key is refused
#         (secrets such as MAIL_PASSWORD / DB_* are edited by hand, never through this script).
# --fe keys: FRONTEND_REPO_DIR (an existing git checkout) and FRONTEND_DIR (existing web root);
#         absolute paths only. env/frontend.env is created from env/frontend.env.example if missing.
#         VITE_SUPPORT_EMAIL (e-mail) is a BUILD variable: written to <FRONTEND_REPO_DIR>/.env.production.local
#         (git-ignored, read by vite build; its backup goes to env/fe-env.production.local.bak-<ts>
#         here, never into the FE repo); takes effect at the next frontend deploy.
# Show:   ./scripts/env-set.sh --show KEY [KEY...] [--app APP_DIR]   (API .env, read-only; refuses keys
#         containing SECRET, PASSWORD, KEY, TOKEN or starting with DB_; prints <kosong> for unset keys)
# Does:   backup the file -> <file>.bak-<timestamp> (same owner/mode), replace the line (or append
#         it), print old -> new; API mode then runs `php artisan config:clear` as the .env owner.
# =============================================================================
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
refuse_root env-set.sh "$@"

# --- --show: print non-secret keys of the API .env (read-only) ------------------------------
if [[ "${1:-}" == "--show" ]]; then
  shift; SHOW_KEYS=(); APP_ARG=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --app) [[ $# -ge 2 ]] || die "--app needs a path"; APP_ARG="$2"; shift 2 ;;
      -*) die "Unknown option: $1" ;;
      *) SHOW_KEYS+=("$1"); shift ;;
    esac
  done
  (( ${#SHOW_KEYS[@]} > 0 )) || die "Usage: $0 --show KEY [KEY...] [--app APP_DIR]"
  for k in "${SHOW_KEYS[@]}"; do
    [[ "${k}" =~ ^[A-Z][A-Z0-9_]*$ ]] || die "Nama key tidak valid: ${k}"
    if [[ "${k}" =~ (SECRET|PASSWORD|KEY|TOKEN) || "${k}" == DB_* ]]; then die "Key '${k}' rahasia; tidak ditampilkan."; fi
  done
  resolve_role api
  [[ -z "${APP_ARG}" ]] || APP="${APP_ARG%/}"
  [[ -f "${APP}/.env" ]] || die "${APP}/.env tidak ada."
  OWNER="$(owner_of "${APP}")"
  if [[ "${OWNER}" != "$(id -un)" ]]; then require_sudo_n; fi
  init_privs "${OWNER}"
  ENV_TXT="$(run_as cat "${APP}/.env")" || die "Tidak bisa membaca ${APP}/.env."
  for k in "${SHOW_KEYS[@]}"; do
    if printf '%s\n' "${ENV_TXT}" | grep -qE "^[[:space:]]*${k}="; then v="$(envv "${k}")"; printf '%s=%s\n' "${k}" "${v:-<kosong>}"
    else printf '%s=<tidak diset>\n' "${k}"; fi
  done
  exit 0
fi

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

QUOTE=0; BAKBASE=""; SECRET=0
if (( FE )); then
  # --- frontend: env/frontend.env in the deployment repo ---------------------------------
  case "${KEY}" in
    FRONTEND_REPO_DIR|FRONTEND_DIR)
      [[ "${VALUE}" =~ ^/[A-Za-z0-9._/@+-]+$ ]] || die "${KEY} harus path absolut tanpa spasi/karakter khusus."
      VALUE="${VALUE%/}"
      [[ -d "${VALUE}" ]] || die "Direktori tidak ada: ${VALUE}"
      if [[ "${KEY}" == "FRONTEND_REPO_DIR" ]]; then [[ -d "${VALUE}/.git" ]] || die "${VALUE} bukan repo git (.git tidak ada)."; fi ;;
    VITE_SUPPORT_EMAIL)
      [[ "${VALUE}" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] || die "VITE_SUPPORT_EMAIL bukan alamat e-mail yang valid." ;;
    *) die "Mode --fe hanya untuk: FRONTEND_REPO_DIR FRONTEND_DIR VITE_SUPPORT_EMAIL" ;;
  esac
  if [[ "${KEY}" == VITE_* ]]; then
    resolve_role fe
    [[ -n "${FE_REPO}" && -d "${FE_REPO}/.git" ]] || die "Repo frontend tidak ditemukan. Perbaiki dulu: ./scripts/env-set.sh --fe FRONTEND_REPO_DIR <path-repo-frontend>"
    ENVF="${FE_REPO}/.env.production.local"
    # the backup must not land in the FE repo (a *.local.bak-* file would dirty its tree)
    BAKBASE="${REPO_DIR}/env/fe-env.production.local"
    if [[ ! -f "${ENVF}" ]]; then
      : > "${ENVF}"; chmod 640 "${ENVF}"
      log_ok "Dibuat ${ENVF} (git-ignored; dibaca vite build bersama .env.production)"
    fi
  else
    ENVF="${REPO_DIR}/env/frontend.env"
  fi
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
    PAYMENT_SALES_EMAIL)
      [[ "${VALUE}" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] || die "PAYMENT_SALES_EMAIL bukan alamat e-mail yang valid." ;;
    PAYMENT_COURSE_SALES_ENABLED)
      [[ "${VALUE}" =~ ^(true|false)$ ]] || die "PAYMENT_COURSE_SALES_ENABLED harus true atau false." ;;
    DB_QUEUE)
      [[ "${VALUE}" =~ ^[a-z0-9_-]+$ ]] || die "DB_QUEUE harus nama antrean (huruf kecil, angka, _ -), mis. pmli-v2."
      [[ "${VALUE}" == "pmli-v2" ]] || log_warn "DB_QUEUE='${VALUE}' bukan pmli-v2: worker (setup-workers.sh) hanya memproses cen,pmli-v2,default." ;;
    DOKU_SNAP_CLIENT_SECRET)
      SECRET=1
      [[ "${VALUE}" =~ ^[A-Za-z0-9._~+/=-]+$ ]] || die "DOKU_SNAP_CLIENT_SECRET berisi karakter tidak terduga (spasi/kutip?)." ;;
    DOKU_SNAP_CLIENT_ID|DOKU_SNAP_QRIS_MERCHANT_ID|DOKU_SNAP_QRIS_TERMINAL_ID)
      [[ "${VALUE}" =~ ^[A-Za-z0-9._-]+$ ]] || die "${KEY} hanya boleh huruf, angka, . _ -" ;;
    DOKU_SNAP_PRIVATE_KEY_PATH|DOKU_SNAP_DOKU_PUBLIC_KEY_PATH)
      [[ "${VALUE}" =~ ^/[A-Za-z0-9._/-]+$ ]] || die "${KEY} harus path absolut (mis. /var/www/keys/doku/private.pem)."
      [[ "${VALUE}" != "${REPO_DIR}"/* ]] || die "${KEY} tidak boleh di dalam repo deployment." ;;
    DOKU_SNAP_CHANNEL_ID|DOKU_SNAP_QRIS_POSTAL_CODE|DOKU_SNAP_VA_BNI|DOKU_SNAP_VA_BRI|DOKU_SNAP_VA_MANDIRI|DOKU_SNAP_VA_BCA|DOKU_SNAP_VA_BSI|DOKU_SNAP_VA_PERMATA|DOKU_SNAP_VA_CIMB|DOKU_SNAP_VA_BNI_PREFIX|DOKU_SNAP_VA_BRI_PREFIX|DOKU_SNAP_VA_MANDIRI_PREFIX|DOKU_SNAP_VA_BCA_PREFIX|DOKU_SNAP_VA_BSI_PREFIX|DOKU_SNAP_VA_PERMATA_PREFIX|DOKU_SNAP_VA_CIMB_PREFIX)
      [[ "${VALUE}" =~ ^[A-Za-z0-9_-]+$ ]] || die "${KEY} hanya boleh huruf/angka (tanpa spasi)." ;;
    DOKU_SNAP_NOTIFICATION_PATH)
      [[ "${VALUE}" =~ ^/[A-Za-z0-9/_.-]+$ ]] || die "${KEY} harus path URL yang diawali '/'." ;;
    PAYMENT_STATUS_CHECK_MIN_AGE_SECONDS|PAYMENT_STATUS_CHECK_THROTTLE_SECONDS|PAYMENT_STATUS_CHECK_SNAP_THROTTLE_SECONDS|PAYMENT_STATUS_CHECK_NOW_THROTTLE_SECONDS|DOKU_NOTIFICATION_MAX_AGE_SECONDS)
      [[ "${VALUE}" =~ ^[0-9]+$ ]] || die "${KEY} harus angka (detik)." ;;
    BRAND_NAME|BRAND_ADDRESS)
      QUOTE=1
      (( ${#VALUE} <= 200 )) || die "${KEY} maksimal 200 karakter."
      [[ "${VALUE}" =~ ^[A-Za-z0-9\ ._,\&@\(\)/:#+-]+$ ]] || die "${KEY} hanya boleh huruf, angka, spasi dan . _ , & @ ( ) / : # + -" ;;
    BRAND_LOGO_URL)
      [[ "${VALUE}" =~ ^https://[A-Za-z0-9._~:/?\&=%#@+-]+$ ]] || die "BRAND_LOGO_URL harus URL https:// (mis. https://lms.pmli.co.id/images/logo-pmli.png)." ;;
    BRAND_PRIMARY_COLOR)
      QUOTE=1   # '#' unquoted would start a comment in .env
      [[ "${VALUE}" =~ ^#[0-9A-Fa-f]{6}$ ]] || die "BRAND_PRIMARY_COLOR harus warna hex #rrggbb (mis. #3f67ad)." ;;
    BRAND_SUPPORT_EMAIL)
      [[ "${VALUE}" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] || die "BRAND_SUPPORT_EMAIL bukan alamat e-mail yang valid." ;;
    CEN_AUTO_CATCH_UP_DAYS)
      [[ "${VALUE}" =~ ^[0-9]+$ ]] && (( VALUE <= 365 )) || die "CEN_AUTO_CATCH_UP_DAYS harus angka 0-365." ;;
    CEN_OPT_OUT_PATH)
      [[ "${VALUE}" =~ ^/[a-z0-9/_-]+$ ]] || die "CEN_OPT_OUT_PATH harus path FE yang diawali '/', mis. /cen/berhenti-langganan." ;;
    CERTIFICATE_NUMBER_MIN_LENGTH)
      [[ "${VALUE}" =~ ^[0-9]+$ ]] && (( VALUE >= 1 && VALUE <= 50 )) || die "CERTIFICATE_NUMBER_MIN_LENGTH harus angka 1-50." ;;
    COURSE_CODE_MAX_DURATION_DAYS)
      [[ "${VALUE}" =~ ^[0-9]+$ ]] && (( VALUE >= 1 && VALUE <= 3650 )) || die "COURSE_CODE_MAX_DURATION_DAYS harus angka 1-3650." ;;
    COURSE_CODE_ONLINE_LOCATION_PATTERN)
      QUOTE=2   # single quotes: backslashes are kept literally
      [[ "${VALUE}" != *"'"* && "${VALUE}" =~ ^/.+/[imsux]*$ ]] || die "COURSE_CODE_ONLINE_LOCATION_PATTERN harus regex PHP /.../flags tanpa tanda kutip tunggal."
      php -r 'exit(@preg_match($argv[1], "") === false ? 1 : 0);' -- "${VALUE}" || die "COURSE_CODE_ONLINE_LOCATION_PATTERN bukan regex PHP yang valid." ;;
    *) die "Key '${KEY}' tidak diizinkan. Yang boleh: FRONTEND_URL DB_QUEUE_RETRY_AFTER MAIL_FROM_NAME MAIL_FROM_ADDRESS CACHE_STORE QUEUE_CONNECTION PAYMENT_SALES_EMAIL PAYMENT_COURSE_SALES_ENABLED DB_QUEUE DOKU_SNAP_* PAYMENT_STATUS_CHECK_*_SECONDS DOKU_NOTIFICATION_MAX_AGE_SECONDS BRAND_* CEN_AUTO_CATCH_UP_DAYS CEN_OPT_OUT_PATH CERTIFICATE_NUMBER_MIN_LENGTH COURSE_CODE_MAX_DURATION_DAYS COURSE_CODE_ONLINE_LOCATION_PATTERN  (frontend: --fe FRONTEND_REPO_DIR|FRONTEND_DIR|VITE_SUPPORT_EMAIL)" ;;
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
case "${QUOTE}" in 1) NEWLINE="${KEY}=\"${VALUE}\"" ;; 2) NEWLINE="${KEY}='${VALUE}'" ;; *) NEWLINE="${KEY}=${VALUE}" ;; esac
show() { if (( SECRET )); then [[ -n "$1" ]] && printf '<disembunyikan>' || printf '<kosong>'; else printf '%s' "${1:-<kosong>}"; fi; }
if [[ "${OLD}" == "${VALUE}" ]]; then log_ok "${KEY} sudah bernilai '$(show "${VALUE}")'. Tidak ada perubahan."; exit 0; fi

# --- backup, write in place (keeps owner/mode/inode), verify -----------------------------
BAKBASE="${BAKBASE:-${ENVF}}"
BAK="${BAKBASE}.bak-$(timestamp)"
BN=1; while [[ -e "${BAK}" ]]; do BAK="${BAKBASE}.bak-$(timestamp)-${BN}"; BN=$((BN + 1)); done   # never overwrite an earlier backup
cpb "${ENVF}" "${BAK}"
log_ok "Backup: ${BAK}"
TMP="$(mktemp)"; trap 'rm -f -- "${TMP}"' EXIT
{ if [[ -n "${ENV_TXT}" ]]; then printf '%s\n' "${ENV_TXT}"; fi; } | awk -v k="${KEY}" -v line="${NEWLINE}" '
  $0 ~ "^[[:space:]]*" k "=" { if (!done) { print line; done = 1 } ; next }
  { print }
  END { if (!done) print line }' > "${TMP}"
DUPES="$(printf '%s\n' "${ENV_TXT}" | grep -cE "^[[:space:]]*${KEY}=" || true)"
(( DUPES <= 1 )) || log_warn "${KEY} muncul ${DUPES}x di ${ENVF}; duplikat dihapus, satu baris tersisa."
wr "${ENVF}" < "${TMP}" >/dev/null
ENV_TXT="$(rd "${ENVF}")"
[[ "$(envv "${KEY}")" == "${VALUE}" ]] || die "Verifikasi gagal: ${KEY} tidak bernilai '$(show "${VALUE}")'. Pulihkan: cp -p ${BAK} ${ENVF}"
log_ok "${KEY}: '$(show "${OLD}")' -> '$(show "${VALUE}")'"

if (( FE )); then
  if [[ "${KEY}" == VITE_* ]]; then log_info "Selesai: ${ENVF} diperbarui; berlaku pada build/deploy frontend berikutnya (deploy-release.sh <id> fe)."
  else log_info "Selesai: ${ENVF} diperbarui; skrip berikutnya (deploy-release.sh, update-frontend.sh) memakai nilai ini."; fi
else
  cd "${APP}"
  run_as php artisan config:clear || die ".env sudah diubah (backup: ${BAK}) tetapi config:clear GAGAL. Jalankan manual: cd ${APP} && php artisan config:clear"
  log_info "Config cache dihapus. Cache dibangun ulang saat deploy berikutnya (php artisan config:cache); aplikasi memakai nilai baru mulai sekarang."
fi
