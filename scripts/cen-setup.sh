#!/usr/bin/env bash
# =============================================================================
# cen-setup.sh - first-time CEN setup after the 2026-11-30 deploy (API VM).
#
# Usage:  ./scripts/cen-setup.sh [--yes]
# 1. certification:backfill-course-codes --dry-run -> shows it -> y/N -> runs it.
# 2. Checks that the sanctum role "Management Perencanaan PMLI" exists and counts
#    its users (read-only); with 0 users it tells you to create the PIC account.
# 3. cen:scan --dry-run (expected: 0 tasks - no course code is eligible yet).
# 4. Prints the checklist of the next steps in the UI.
# Only step 1 writes (after the y/N). Run as the deploy user WITHOUT sudo (refused as root). Log: ~/deploy-logs/cen-setup-<ts>.log
# =============================================================================
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
refuse_root cen-setup.sh "$@"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --yes|-y) AUTO_YES=1; shift ;;
    -h|--help) awk 'NR>1 && /^#/ {print; next} NR>1 {exit}' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) die "Unknown argument: $1" ;;
  esac
done

for c in php sudo stat timeout; do require_command "${c}"; done
sudo_session   # one password prompt (if needed) + keepalive
resolve_role api
[[ -f "${APP}/artisan" && -f "${APP}/.env" ]] || die "${APP} bukan aplikasi Laravel (artisan/.env tidak ada)."
OWNER="$(owner_of "${APP}")"; [[ "${OWNER}" != "root" ]] || die "${APP} dimiliki root."
init_privs "${OWNER}"
start_log "cen-setup"
trap 'rc=$?; stop_sudo_keepalive; echo; if (( rc == 0 )); then log_ok "Selesai. Log: ${LOG_FILE}"; else log_error "Gagal (exit ${rc}). Log: ${LOG_FILE}"; fi; stop_log' EXIT
cd "${APP}"

log_info "[1/4] Backfill course code (dry-run) ..."
run_as php artisan certification:backfill-course-codes --dry-run
if ask_yn "Jalankan backfill course code (menulis ke database)?"; then
  log_info "Backfill ..."
  run_as php artisan certification:backfill-course-codes
  log_ok "Backfill selesai (jumlah course code yang dibuat ada di output di atas)."
else
  log_warn "Backfill dilewati."
fi

log_info "[2/4] Role PIC 'Management Perencanaan PMLI' (read-only) ..."
ROLE_PHP='$r = DB::table("roles")->where("name", "Management Perencanaan PMLI")->where("guard_name", "sanctum")->first();
echo $r ? "ROLE=1 USERS=" . DB::table("model_has_roles")->where("role_id", $r->id)->count() : "ROLE=0 USERS=0";'
OUT="$(run_as php -d display_errors=stderr artisan tinker --execute="${ROLE_PHP}" 2>&1 || true)"
RES="$(grep -oE 'ROLE=[01] USERS=[0-9]+' <<<"${OUT}" | tail -n 1 || true)"
if [[ -z "${RES}" ]]; then log_warn "Tidak bisa membaca role (tinker): $(tail -n 2 <<<"${OUT}")"
elif [[ "${RES}" == ROLE=0* ]]; then
  log_error "Role 'Management Perencanaan PMLI' (guard sanctum) BELUM ada. Jalankan: php artisan permissions:sync --dry-run, lalu permissions:sync."
else
  N="${RES##*USERS=}"
  log_ok "Role ada; jumlah user: ${N}"
  if [[ "${N}" == "0" ]]; then log_warn "Belum ada akun PIC. Buat akun PIC lewat User Management lalu beri role ini."; fi
fi

log_info "[3/4] cen:scan --dry-run (diharapkan 0 task: belum ada course code eligible) ..."
run_as php artisan cen:scan --dry-run

log_info "[4/4] Langkah berikutnya (UI admin):"
cat <<'LIST'
    [ ] Tandai course code K3 / QRMP sebagai eligible CEN (Admin > Course Code).
    [ ] Isi peran kontak di Master SDM (penempatan / asal / owner subdivision).
    [ ] Re-import sertifikat dengan kolom ENTITAS_PENEMPATAN, ENTITAS_ASAL, EMAIL, NO_HP.
    [ ] Atur aturan CEN per course code (alur, tahapan, penerima) lalu KONFIRMASI aturannya.
    [ ] CEN Manual: pilot dengan satu pemegang sertifikat (cek email dan lonceng notifikasi).
    Catatan: sebelum course code ditandai dan aturan dikonfirmasi, TIDAK ada email CEN yang terkirim.
LIST
