#!/usr/bin/env bash
# =============================================================================
# cen-verify.sh - READ-ONLY check of the CEN mail editor after the 2026-12-05 deploy (API VM).
#
# Usage:  ./scripts/cen-verify.sh [MANIFEST]
#         MANIFEST defaults to releases/2026-12-05/api.conf (its MIGRATIONS are checked).
# Prints OK / FAIL / INFO per point; exit 1 when any FAIL. Writes nothing (only artisan
# migrate:status and a read-only tinker query). Run as the deploy user WITHOUT sudo (refused as
# root); uses `sudo -n -u <app owner>` only when the app belongs to another user.
# Log: ~/deploy-logs/cen-verify-<ts>.log
#   1. the release's migrations are Ran           5. pmli-queue unit includes the pmli-v2 queue
#   2. table cen_mail_templates exists            6. failed_jobs (info)
#   3. cen_notification_logs has event_ids,       7. CEN logs with status queued (info)
#      subject, body_html, template_source
#   4. Symfony HtmlSanitizer class loads (composer package symfony/html-sanitizer)
#   8. (2026-12-06, only when the manifest has its migrations) tables cen_stage_dispatches,
#      cen_opt_outs, cen_audit_logs; columns auto_reminders, auto_expired_notice, pic_lead_days
#      (cen_course_settings) and trigger, stage_id (cen_notification_logs); default row of
#      cen_course_settings has auto_reminders=0 and auto_expired_notice=0 (automatic CEN emails OFF).
# =============================================================================
set -Eeuo pipefail
export SYSTEMD_PAGER=cat PAGER=cat

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
refuse_root cen-verify.sh "$@"

MANIFEST="${REPO_DIR}/releases/2026-12-05/api.conf"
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

start_log "cen-verify"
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
  if (( total > 0 && ran == total )); then ok "${ran}/${total} migration rilis ini berstatus Ran"
  else fail "${ran}/${total} migration rilis ini berstatus Ran; belum:${notran:- (manifest tanpa MIGRATIONS)}"; fi
else fail "migrate:status gagal: $(tail -n 1 <<<"${ST}" | cut -c1-120)"; fi

# 2-4, 6-7. one read-only tinker query ---------------------------------------------------
PHP='$S = Illuminate\Support\Facades\Schema::class;
echo "PV templates=" . ($S::hasTable("cen_mail_templates") ? "1" : "0") . "\n";
$want = ["event_ids", "subject", "body_html", "template_source"];
$miss = $S::hasTable("cen_notification_logs") ? array_values(array_filter($want, fn ($c) => ! $S::hasColumn("cen_notification_logs", $c))) : $want;
echo "PV cols_missing=" . implode(",", $miss) . "\n";
echo "PV sanitizer=" . (class_exists(Symfony\Component\HtmlSanitizer\HtmlSanitizer::class) ? "1" : "0") . "\n";
echo "PV qw_tables_missing=" . implode(",", array_values(array_filter(["cen_stage_dispatches", "cen_opt_outs", "cen_audit_logs"], fn ($t) => ! $S::hasTable($t)))) . "\n";
$qc = [];
foreach (["cen_course_settings" => ["auto_reminders", "auto_expired_notice", "pic_lead_days"], "cen_notification_logs" => ["trigger", "stage_id"]] as $t => $cs) {
  foreach ($cs as $c) { if (! $S::hasTable($t) || ! $S::hasColumn($t, $c)) { $qc[] = "$t.$c"; } } }
echo "PV qw_cols_missing=" . implode(",", $qc) . "\n";
$d = ($S::hasTable("cen_course_settings") && $S::hasColumn("cen_course_settings", "auto_reminders") && $S::hasColumn("cen_course_settings", "auto_expired_notice"))
  ? DB::table("cen_course_settings")->where("is_default", true)->first(["auto_reminders", "auto_expired_notice"]) : null;
echo "PV qw_default=" . ($d ? ((int) $d->auto_reminders) . "," . ((int) $d->auto_expired_notice) : "none") . "\n";
echo "PV failed_jobs=" . ($S::hasTable("failed_jobs") ? DB::table("failed_jobs")->count() : "missing") . "\n";
echo "PV cen_queued=" . ($S::hasTable("cen_notification_logs") ? DB::table("cen_notification_logs")->where("status", "queued")->count() : "missing") . "\n";
echo "PV cen_queued_old=" . ($S::hasTable("cen_notification_logs") ? DB::table("cen_notification_logs")->where("status", "queued")->where("created_at", "<", now()->subMinutes(15))->count() : "missing") . "\n";'
OUT="$(run_as timeout 60 php -d display_errors=stderr artisan tinker --execute="${PHP}" 2>&1 || true)"
pv() { grep -E "^PV $1=" <<<"${OUT}" | tail -n 1 | cut -d= -f2-; }
if ! grep -q '^PV ' <<<"${OUT}"; then
  fail "query tinker gagal: $(tail -n 2 <<<"${OUT}" | tr '\n' ' ' | cut -c1-160)"
else
  if [[ "$(pv templates)" == "1" ]]; then ok "tabel cen_mail_templates ada"; else fail "tabel cen_mail_templates TIDAK ada"; fi
  m="$(pv cols_missing)"
  if [[ -z "${m}" ]]; then ok "cen_notification_logs punya kolom event_ids, subject, body_html, template_source"
  else fail "cen_notification_logs belum punya kolom: ${m}"; fi
  if [[ "$(pv sanitizer)" == "1" ]]; then ok "class Symfony\\Component\\HtmlSanitizer\\HtmlSanitizer bisa dimuat"
  else fail "class Symfony HtmlSanitizer tidak bisa dimuat (composer install belum jalan? cd ${APP} && composer install --no-dev)"; fi
  # 2026-12-06 (CEN quick wins): only when the manifest carries its migrations (older manifests unchanged)
  if grep -q 'create_cen_audit_logs_table' <<<"${MIGRATIONS}"; then
    m="$(pv qw_tables_missing)"
    if [[ -z "${m}" ]]; then ok "tabel cen_stage_dispatches, cen_opt_outs, cen_audit_logs ada"; else fail "tabel belum ada: ${m}"; fi
    m="$(pv qw_cols_missing)"
    if [[ -z "${m}" ]]; then ok "kolom auto_reminders, auto_expired_notice, pic_lead_days, trigger, stage_id ada"; else fail "kolom belum ada: ${m}"; fi
    case "$(pv qw_default)" in
      0,0) ok "cen_course_settings baris default: auto_reminders=0, auto_expired_notice=0 (otomatis OFF)" ;;
      none) fail "cen_course_settings baris default (is_default=1) tidak ada / kolom belum ada" ;;
      *) fail "cen_course_settings baris default: auto_reminders,auto_expired_notice=$(pv qw_default) (harus 0,0 sampai PMLI setuju)" ;;
    esac
  fi
  info "failed_jobs: $(pv failed_jobs)"
  info "log CEN status queued: $(pv cen_queued) (lebih dari 15 menit: $(pv cen_queued_old); > 0 berarti worker tidak memproses)"
fi

# 5. worker unit ------------------------------------------------------------------------
UNIT_FILE="/etc/systemd/system/pmli-queue.service"
if grep -q -- 'pmli-v2' "${UNIT_FILE}" 2>/dev/null; then ok "unit pmli-queue memuat antrean pmli-v2 ($(sd is-active pmli-queue.service 2>/dev/null || echo '?'))"
else fail "unit pmli-queue belum memuat pmli-v2. Jalankan: sudo ./scripts/setup-workers.sh"; fi

echo
log_info "Ringkasan: OK=${N_OK} FAIL=${N_FAIL}"
(( N_FAIL == 0 ))
