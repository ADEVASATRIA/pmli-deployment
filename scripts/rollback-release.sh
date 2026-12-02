#!/usr/bin/env bash
# =============================================================================
# rollback-release.sh - go back to the state recorded by deploy-release.sh.
#
# Usage:  ./scripts/rollback-release.sh <YYYY-MM-DD> [api|fe] [--yes]
# api: reads ~/deploy-state/<date>-api.env, shows BEFORE/AFTER, asks y/N, then
#      maintenance down -> git reset --hard <BEFORE> (branch main) -> composer install ->
#      optimize:clear + caches -> queue:restart -> restart php-fpm -> up.
#      The DATABASE is NOT restored; the exact manual restore commands are printed.
#      New tables/columns do not disturb the old code, so a DB restore is usually unnecessary.
# fe:  update-frontend.sh --rollback (previous release directory).
# Run as the deploy user WITHOUT sudo (refused as root); root steps use `sudo -n`.
# Output is also written to ~/deploy-logs/<date>-rollback-<role>-<timestamp>.log.
# =============================================================================
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
refuse_root rollback-release.sh "$@"

DATE=""; ROLE_ARG=""; POS=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --yes|-y) AUTO_YES=1; shift ;;
    -h|--help) awk 'NR>1 && /^#/ {print; next} NR>1 {exit}' "${BASH_SOURCE[0]}"; exit 0 ;;
    -*) die "Unknown option: $1" ;;
    *) case "${POS}" in 0) DATE="$1" ;; 1) ROLE_ARG="$1" ;; *) die "Too many arguments." ;; esac; POS=$((POS + 1)); shift ;;
  esac
done
valid_release_id "${DATE}" || die "Release id '${DATE}' tidak valid: pakai YYYY-MM-DD atau YYYY-MM-DD-N (mis. 2026-11-30 atau 2026-11-30-2). Usage: $0 <YYYY-MM-DD|YYYY-MM-DD-N> [api|fe] [--yes]"
[[ -z "${ROLE_ARG}" || "${ROLE_ARG}" == "api" || "${ROLE_ARG}" == "fe" ]] || die "Role harus api atau fe."

for c in git sudo stat timeout; do require_command "${c}"; done
resolve_role "${ROLE_ARG}"
_mf="$([[ "${ROLE}" == "api" ]] && echo api.conf || echo frontend.conf)"
if [[ ! -f "${SCRIPT_DIR}/../releases/${DATE}/${_mf}" ]] && compgen -G "${SCRIPT_DIR}/../releases/${DATE}/*.conf" >/dev/null; then
  log_info "Rilis ${DATE} tidak punya bagian $([[ "${ROLE}" == "api" ]] && echo API || echo frontend): tidak ada yang di-rollback di VM ini."
  exit 0
fi
sudo_session   # one password prompt (if needed) + keepalive
WEB_USER="${WEB_USER:-www-data}"
PHP_VERSION="${PHP_VERSION:-8.3}"
start_log "${DATE}-rollback-${ROLE}"
trap 'rc=$?; stop_sudo_keepalive; echo; if (( rc == 0 )); then log_ok "Selesai. Log: ${LOG_FILE}"; else log_error "Gagal (exit ${rc}). Log: ${LOG_FILE}"; fi; stop_log' EXIT

if [[ "${ROLE}" == "fe" ]]; then
  SF="$(state_dir)/${DATE}-fe.env"
  if [[ -f "${SF}" ]]; then
    log_info "State ${SF}: status=$(kv_get "${SF}" STATUS) release $(kv_get "${SF}" PREV_RELEASE) <- $(kv_get "${SF}" NEW_RELEASE)"
  else log_warn "Tidak ada state ${SF}; rollback tetap memakai release sebelumnya di server."; fi
  ask_yn "Kembali ke release frontend sebelumnya?" || die "Dibatalkan."
  "${SCRIPT_DIR}/update-frontend.sh" --rollback
  exit 0
fi

# ------------------------------------ API ------------------------------------
SF="$(state_dir)/${DATE}-api.env"
[[ -f "${SF}" ]] || die "State tidak ditemukan: ${SF} (dibuat oleh update-api.sh saat deploy ${DATE})."
BEFORE_C="$(kv_get "${SF}" BEFORE_COMMIT)"; AFTER_C="$(kv_get "${SF}" AFTER_COMMIT)"
[[ "${BEFORE_C}" =~ ^[0-9a-f]{40}$ ]] || die "BEFORE_COMMIT di state tidak valid: '${BEFORE_C}'."
OWNER="$(owner_of "${APP}")"; [[ "${OWNER}" != "root" ]] || die "${APP} dimiliki root."
init_privs "${OWNER}"
ENV_TXT="$(run_as cat "${APP}/.env")" || die "Tidak bisa membaca ${APP}/.env."
echo "  State:      ${SF} (status $(kv_get "${SF}" STATUS))"
echo "  BEFORE:     ${BEFORE_C}"
echo "  AFTER:      ${AFTER_C}"
echo "  Migration:  $(kv_get "${SF}" MIGRATED | wc -w | tr -d ' ') dijalankan (TIDAK dibatalkan oleh rollback ini)"
BR="$(run_as git -C "${APP}" rev-parse --abbrev-ref HEAD)"
[[ "${BR}" == "main" ]] || die "Repo ada di branch '${BR}', harus 'main'."
run_as git -C "${APP}" cat-file -e "${BEFORE_C}^{commit}" 2>/dev/null || die "Commit ${BEFORE_C} tidak ada di repo lokal."
CHANGES="$(run_as git -C "${APP}" status --porcelain --untracked-files=no)"
log_warn "git reset --hard ${BEFORE_C:0:7} pada branch main akan MEMBUANG semua perubahan lokal ber-track dan commit setelahnya (sekarang HEAD $(run_as git -C "${APP}" rev-parse --short HEAD))."
[[ -z "${CHANGES}" ]] || { log_warn "Perubahan lokal yang akan hilang:"; printf '%s\n' "${CHANGES}" | sed 's/^/    /'; }
ask_yn "Rollback backend ke ${BEFORE_C:0:7}?" || die "Dibatalkan oleh operator. Tidak ada perubahan."

MAINT=0
on_fail() { if (( MAINT )); then fix_permissions || true; run_as php artisan up || log_error "GAGAL 'artisan up': cd ${APP} && sudo -u ${OWNER} php artisan up"; fi; }
trap 'rc=$?; stop_sudo_keepalive; on_fail; echo; if (( rc == 0 )); then log_ok "Selesai. Log: ${LOG_FILE}"; else log_error "Rollback gagal (exit ${rc}) - cek log: ${LOG_FILE}"; fi; stop_log' EXIT

cd "${APP}"
log_info "[1/6] artisan down"; run_as php artisan down --retry=60; MAINT=1
log_info "[2/6] git reset --hard ${BEFORE_C:0:7}"; run_as git -C "${APP}" reset --hard "${BEFORE_C}"
log_info "[3/6] composer install --no-dev --optimize-autoloader"
run_as composer install --no-dev --prefer-dist --optimize-autoloader --no-interaction
log_info "[4/6] caches"
run_as php artisan optimize:clear
run_as php artisan config:cache
run_as php artisan route:cache
run_as php artisan event:cache || log_warn "event:cache gagal (non-fatal)."
run_as php artisan permission:cache-reset || log_warn "permission:cache-reset gagal (non-fatal)."
fix_permissions || true
log_info "[5/6] artisan up"; run_as php artisan up; MAINT=0
log_info "[6/6] queue:restart dan restart php${PHP_VERSION}-fpm"
run_as php artisan queue:restart || log_warn "queue:restart gagal (non-fatal)."
priv timeout 15 systemctl --no-pager restart "php${PHP_VERSION}-fpm"
sleep 2
priv timeout 15 systemctl --no-pager is-active --quiet "php${PHP_VERSION}-fpm" || die "php${PHP_VERSION}-fpm tidak aktif."
BASE="$(envv APP_URL)"; BASE="${BASE%/}"
if [[ -n "${BASE}" ]]; then log_info "GET ${BASE}/up -> HTTP $(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "${BASE}/up" 2>/dev/null || echo 000)"; fi
( umask 077; sed -i 's/^STATUS=".*"$/STATUS="rolled-back"/' "${SF}" ) || true
log_ok "Backend kembali ke $(run_as git -C "${APP}" rev-parse --short HEAD). Database TIDAK dipulihkan."

echo
log_warn "Restore DB (MANUAL, hanya bila perlu - data yang ditulis SETELAH backup akan hilang; dump hanya berisi tabel yang tercantum di manifest):"
for k in BACKUP_DEFAULT BACKUP_LEGACY; do
  f="$(kv_get "${SF}" "${k}")"
  if [[ "${f}" == /* && -f "${f}" ]]; then
    db="$(basename "${f}" .sql | sed -E 's/^legacy-//; s/-[0-9]{8}-[0-9]{6}$//')"
    echo "    ${k}: mysql -u <user_db> -p ${db} < ${f}"
  else echo "    ${k}: tidak ada file backup (${f:-kosong})"; fi
done
echo "    (user/host DB: lihat koneksi default/legacy di ${APP}/.env; jalankan di VM API.)"
