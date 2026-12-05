#!/usr/bin/env bash
# =============================================================================
# payment-verify.sh - READ-ONLY check of the Payment feature after the 2026-12-04 deploy (API VM).
#
# Usage:  ./scripts/payment-verify.sh [MANIFEST]
#         MANIFEST defaults to releases/2026-12-04/api.conf (its MIGRATIONS are checked).
# Prints OK / FAIL / INFO per point; exit 1 when any FAIL. Writes nothing (only artisan
# migrate:status, schedule:list and a read-only tinker query). Run as the deploy user WITHOUT
# sudo (refused as root); uses `sudo -n -u <app owner>` only when the app belongs to another user.
# Log: ~/deploy-logs/payment-verify-<ts>.log
#   1. every manifest migration is Ran            5. schedule:list has the 4 payment:* commands
#   2. payment_methods: only bank_transfer active 6. pmli-queue unit includes the pmli-v2 queue
#      (4 rows before 2026-12-05-2, 5 after)      7. config payment.course_sales_enabled = false
#   3. payment_bank_accounts count (info)         8. jobs per queue pmli-v2/cen/default and
#   4. permissions payment.view/update/verify/       failed_jobs (info)
#      methods exist (guard sanctum)             9. (2026-12-05-2, DOKU SNAP) payments has columns api, channel,
#                                                    va_number, external_id; payment_methods qris is_active=0
# =============================================================================
set -Eeuo pipefail
export SYSTEMD_PAGER=cat PAGER=cat

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
refuse_root payment-verify.sh "$@"

MANIFEST="${REPO_DIR}/releases/2026-12-04/api.conf"
case "${1:-}" in
  -h|--help) awk 'NR>1 && /^#/ {print; next} NR>1 {exit}' "${BASH_SOURCE[0]}"; exit 0 ;;
  -*) die "Unknown option: $1" ;;
  "") ;;
  *) MANIFEST="$1" ;;
esac
[[ "$#" -le 1 ]] || die "Usage: $0 [MANIFEST]"
[[ -f "${MANIFEST}" ]] || die "Manifest tidak ada: ${MANIFEST}"

for c in php timeout; do require_command "${c}"; done
resolve_role api
[[ -f "${APP}/artisan" && -f "${APP}/.env" ]] || die "${APP} bukan aplikasi Laravel (artisan/.env tidak ada)."
OWNER="$(owner_of "${APP}")"; [[ "${OWNER}" != "root" ]] || die "${APP} dimiliki root."
if [[ "${OWNER}" != "$(id -un)" ]]; then require_sudo_n; fi
init_privs "${OWNER}"
unset MIGRATIONS
load_env_file "${MANIFEST}" >/dev/null
MIGRATIONS="${MIGRATIONS:-}"

start_log "payment-verify"
trap 'rc=$?; echo; log_info "Log: ${LOG_FILE}"; stop_log' EXIT
cd "${APP}"

N_OK=0; N_FAIL=0
ok()   { log_ok   "OK    $1"; N_OK=$((N_OK + 1)); }
fail() { log_error "FAIL  $1"; N_FAIL=$((N_FAIL + 1)); }
info() { log_info "INFO  $1"; }

# 1. migrations ---------------------------------------------------------------------
if ST="$(run_as timeout 60 php artisan migrate:status --no-ansi 2>&1)"; then
  mig_parse "${ST}"; total=0; ran=0; notran=""
  for p in ${MIGRATIONS}; do
    total=$((total + 1)); n="$(basename "${p}" .php)"
    if grep -Fxq -- "${n}" <<<"${RAN_NAMES}"; then ran=$((ran + 1)); else notran="${notran} ${n}"; fi
  done
  if (( total > 0 && ran == total )); then ok "${ran}/${total} migration Payment berstatus Ran"
  else fail "${ran}/${total} migration Payment berstatus Ran; belum:${notran:- (manifest tanpa MIGRATIONS)}"; fi
else fail "migrate:status gagal: $(tail -n 1 <<<"${ST}" | cut -c1-120)"; fi

# 2-4, 7-8. one read-only tinker query --------------------------------------------------
PHP='$h = fn ($t) => Illuminate\Support\Facades\Schema::hasTable($t);
if ($h("payment_methods")) {
  echo "PV methods_total=" . DB::table("payment_methods")->count() . "\n";
  $q = DB::table("payment_methods")->where("code", "qris")->first();
  echo "PV qris=" . ($q ? ($q->is_active ? "1" : "0") : "none") . "\n";
  echo "PV methods_active=" . DB::table("payment_methods")->where("is_active", true)->orderBy("code")->pluck("code")->implode(",") . "\n";
} else { echo "PV methods_total=missing\n"; }
echo "PV bank_accounts=" . ($h("payment_bank_accounts") ? DB::table("payment_bank_accounts")->count() : "missing") . "\n";
$want = ["payment.view", "payment.update", "payment.verify", "payment.methods"];
$have = DB::table("permissions")->where("guard_name", "sanctum")->whereIn("name", $want)->pluck("name")->all();
echo "PV perms_missing=" . implode(",", array_diff($want, $have)) . "\n";
echo "PV course_sales=" . var_export(config("payment.course_sales_enabled"), true) . "\n";
foreach (["pmli-v2", "cen", "default"] as $q) { echo "PV jobs_" . $q . "=" . ($h("jobs") ? DB::table("jobs")->where("queue", $q)->count() : "missing") . "\n"; }
$S = Illuminate\Support\Facades\Schema::class;
echo "PV snap_cols_missing=" . implode(",", $S::hasTable("payments") ? array_values(array_filter(["api", "channel", "va_number", "external_id"], fn ($c) => ! $S::hasColumn("payments", $c))) : ["payments"]) . "\n";
echo "PV failed_jobs=" . ($h("failed_jobs") ? DB::table("failed_jobs")->count() : "missing") . "\n";'
OUT="$(run_as timeout 60 php -d display_errors=stderr artisan tinker --execute="${PHP}" 2>&1 || true)"
pv() { grep -E "^PV $1=" <<<"${OUT}" | tail -n 1 | cut -d= -f2-; }
if ! grep -q '^PV ' <<<"${OUT}"; then
  fail "query tinker gagal: $(tail -n 2 <<<"${OUT}" | tr '\n' ' ' | cut -c1-160)"
else
  t="$(pv methods_total)"; a="$(pv methods_active)"
  if [[ "${a}" == "bank_transfer" ]] && [[ "${t}" =~ ^[0-9]+$ ]] && (( t >= 4 )); then ok "payment_methods: ${t} baris, hanya bank_transfer aktif"
  else fail "payment_methods: baris=${t:-?} aktif=${a:-<tidak ada>} (harus hanya bank_transfer aktif)"; fi
  # DOKU SNAP groundwork (release 2026-12-05-2): checked only when that migration is part of the manifest
  if grep -q 'add_snap_columns_to_payments_table' <<<"${MIGRATIONS}"; then
    m="$(pv snap_cols_missing)"
    if [[ -z "${m}" ]]; then ok "payments: kolom api, channel, va_number, external_id ada"; else fail "payments: kolom belum ada: ${m}"; fi
    case "$(pv qris)" in
      0) ok "payment_methods qris ada, is_active=0" ;;
      1) fail "payment_methods qris AKTIF (harus nonaktif sampai go-live DOKU SNAP)" ;;
      *) fail "payment_methods qris tidak ada" ;;
    esac
  fi
  info "payment_bank_accounts: $(pv bank_accounts) rekening$( [[ "$(pv bank_accounts)" == "0" ]] && echo ' (isi lewat admin Metode Pembayaran sebelum dibuka ke peserta)')"
  m="$(pv perms_missing)"
  if [[ -z "${m}" ]]; then ok "permission payment.view/update/verify/methods ada (sanctum)"
  else fail "permission belum ada: ${m}"; fi
  c="$(pv course_sales)"
  if [[ "${c}" == "false" ]]; then ok "config payment.course_sales_enabled = false"
  else fail "config payment.course_sales_enabled = ${c:-?} (harus false; ./scripts/env-set.sh PAYMENT_COURSE_SALES_ENABLED false)"; fi
  info "jobs antrean: pmli-v2=$(pv jobs_pmli-v2) cen=$(pv jobs_cen) default=$(pv jobs_default); failed_jobs=$(pv failed_jobs)"
fi

# 5. scheduler ------------------------------------------------------------------------
SL="$(run_as timeout 60 php artisan schedule:list --no-ansi 2>&1 || true)"
miss=""
for cmd in payment:expire payment:reconcile payment:invoice-reminders payment:form-reminders; do grep -q -- "${cmd}" <<<"${SL}" || miss="${miss} ${cmd}"; done
if [[ -z "${miss}" ]]; then ok "schedule:list memuat 4 perintah payment:*"
else fail "schedule:list tidak memuat:${miss}"; fi

# 6. worker unit ------------------------------------------------------------------------
UNIT_FILE="/etc/systemd/system/pmli-queue.service"
if grep -q -- 'pmli-v2' "${UNIT_FILE}" 2>/dev/null; then ok "unit pmli-queue memuat antrean pmli-v2 ($(sd is-active pmli-queue.service 2>/dev/null || echo '?'))"
else fail "unit pmli-queue belum memuat pmli-v2. Jalankan: sudo ./scripts/setup-workers.sh"; fi

echo
log_info "Ringkasan: OK=${N_OK} FAIL=${N_FAIL}"
(( N_FAIL == 0 ))
