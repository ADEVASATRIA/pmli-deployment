#!/usr/bin/env bash
# =============================================================================
# deploy-release.sh - one command per VM to deploy a release described in
# releases/<tanggal>/ (api.conf on the API VM, frontend.conf on the Frontend VM).
#
# Usage:  ./scripts/deploy-release.sh <YYYY-MM-DD[-N]> [api|fe] [--yes] [--check] [--swagger]
#   Run it as the deploy user WITHOUT sudo (refused as root); root steps use `sudo -n`,
#   so run `sudo -v` first when sudo asks for a password.
#   role      auto: api when APP_DIR/artisan exists (env/api.env), fe when
#             FRONTEND_REPO_DIR (env/frontend.env) is a git checkout; the 2nd argument overrides.
#   --yes     skip the existing y/N questions (pull, migrate) in update-api.sh / update-frontend.sh.
#   --check   ONLY the preflight + read-only checks, changes nothing (no pull, composer, backup,
#             migrate, restart; `git fetch` only updates remote refs). Ends with a list of
#             OK / PERLU PERBAIKAN, each with a one-line fix command.
#   --swagger optional (api): also regenerate the API docs (update-api.sh --swagger, non-fatal).
# Optional manifest keys: PREV_RELEASE (api: that release must be installed first - HEAD at/after its
#   EXPECT_COMMIT and all its MIGRATIONS Ran), INFO_ROW_COUNTS (api: tables whose row count is
#   printed), API_PROBE (fe: path under VITE_API_BASE_URL that exists only in the matching API
#   release; 404 = API not deployed yet -> warning), SMOKE_LOGIN (api: login smoke checks).
# Everything is also written to ~/deploy-logs/<date>-<role>[-check]-<timestamp>.log.
#
# api: preflight -> update-api.sh (pull, composer, config:clear, migrate plan, backup,
#      --pretend, y/N, migrate, caches, restart) -> permissions:sync -> worker -> smoke checks.
# fe:  preflight -> update-frontend.sh (build, atomic release, SPA routes, nginx reload).
# Deploys the current main branch (git pull --ff-only); EXPECT_COMMIT is the safeguard.
# Rollback: ./scripts/rollback-release.sh <date> [api|fe]      Fix .env: ./scripts/env-set.sh KEY VALUE
# =============================================================================
set -Eeuo pipefail
export GIT_TERMINAL_PROMPT=0   # never wait for git credentials on a slow console

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
refuse_root deploy-release.sh "$@"

DATE=""; ROLE_ARG=""; YES_ARGS=(); SWAGGER_ARGS=(); POS=0; CHECK=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --yes|-y) AUTO_YES=1; YES_ARGS=(--yes); shift ;;
    --check) CHECK=1; shift ;;
    --swagger) SWAGGER_ARGS=(--swagger); shift ;;
    -h|--help) awk 'NR>1 && /^#/ {print; next} NR>1 {exit}' "${BASH_SOURCE[0]}"; exit 0 ;;
    -*) die "Unknown option: $1" ;;
    *) case "${POS}" in 0) DATE="$1" ;; 1) ROLE_ARG="$1" ;; *) die "Too many arguments." ;; esac; POS=$((POS + 1)); shift ;;
  esac
done
valid_release_id "${DATE}" || die "Release id '${DATE}' tidak valid: pakai YYYY-MM-DD atau YYYY-MM-DD-N (mis. 2026-11-30 atau 2026-11-30-2). Usage: $0 <YYYY-MM-DD|YYYY-MM-DD-N> [api|fe] [--yes] [--check]"
[[ -z "${ROLE_ARG}" || "${ROLE_ARG}" == "api" || "${ROLE_ARG}" == "fe" ]] || die "Role harus api atau fe."

for c in git curl sudo stat timeout; do require_command "${c}"; done
resolve_role "${ROLE_ARG}"
WEB_USER="${WEB_USER:-www-data}"
MANIFEST="${REPO_DIR}/releases/${DATE}/$([[ "${ROLE}" == "api" ]] && echo api.conf || echo frontend.conf)"
if [[ ! -f "${MANIFEST}" ]]; then
  # A release for the other role only (e.g. API-only release on the Frontend VM): not an error.
  if [[ -d "${REPO_DIR}/releases/${DATE}" ]] && compgen -G "${REPO_DIR}/releases/${DATE}/*.conf" >/dev/null; then
    log_info "Rilis ${DATE} tidak punya bagian $([[ "${ROLE}" == "api" ]] && echo API || echo frontend) (tidak ada $(basename "${MANIFEST}")): tidak ada yang perlu dikerjakan di VM ini."
    exit 0
  fi
  die "Manifest tidak ada: ${MANIFEST}"
fi

(( CHECK )) || sudo_session   # one password prompt (if needed) + keepalive; --check never prompts
start_log "${DATE}-${ROLE}$( ((CHECK)) && echo -check)"
trap 'rc=$?; stop_sudo_keepalive; echo; if (( rc == 0 )); then log_ok "Selesai. Log: ${LOG_FILE}"; elif (( CHECK )); then log_info "Check selesai (exit ${rc}: ada yang perlu diperbaiki). Log: ${LOG_FILE}"; else log_error "Berhenti (exit ${rc}). Log: ${LOG_FILE}"; fi; stop_log' EXIT
log_info "Release ${DATE} - role ${ROLE}$( ((CHECK)) && echo ' - MODE --check (tidak mengubah apa pun)') - manifest ${MANIFEST}"

unset EXPECT_COMMIT EXPECT_REMOTE SMOKE_LOGIN PREV_RELEASE INFO_ROW_COUNTS API_PROBE
load_env_file "${MANIFEST}"
EXPECT_REMOTE="${EXPECT_REMOTE:-}"; SMOKE_LOGIN="${SMOKE_LOGIN:-0}"
[[ "${SMOKE_LOGIN}" =~ ^[01]$ ]] || die "SMOKE_LOGIN di manifest harus 0 atau 1."
PREV_RELEASE="${PREV_RELEASE:-}"; INFO_ROW_COUNTS="${INFO_ROW_COUNTS:-}"; API_PROBE="${API_PROBE:-}"
[[ -z "${PREV_RELEASE}" ]] || valid_release_id "${PREV_RELEASE}" || die "PREV_RELEASE di manifest harus id rilis (YYYY-MM-DD[-N])."
for t in ${INFO_ROW_COUNTS}; do [[ "${t}" =~ ^[A-Za-z0-9_]+$ ]] || die "INFO_ROW_COUNTS: nama tabel tidak valid '${t}'."; done
[[ -z "${API_PROBE}" || "${API_PROBE}" =~ ^/[A-Za-z0-9/_.-]+$ ]] || die "API_PROBE di manifest harus path, mis. /admin/cen/mail-templates."
[[ "${EXPECT_COMMIT:-}" =~ ^[0-9a-fA-F]{7,40}$ ]] || die "EXPECT_COMMIT di manifest wajib (hex 7-40)."
[[ -z "${EXPECT_REMOTE}" || "${EXPECT_REMOTE}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die "EXPECT_REMOTE di manifest harus berformat owner/repo (atau kosong)."

# --- preflight bookkeeping ---------------------------------------------------------
PF_OK=(); PF_FIX=(); PF_INFO=(); PF_BLOCK=0
pf_ok()   { log_ok "$1"; PF_OK+=("$1"); }
pf_info() { log_info "$1"; PF_INFO+=("$1"); }
# pf_fix MSG FIXCMD [BLOCKING=1] - a problem and the one-line command that fixes it.
pf_fix() {
  local blocking="${3:-1}"
  PF_FIX+=("$1"$'\t'"$2")
  if (( blocking )); then PF_BLOCK=$((PF_BLOCK + 1)); log_error "PERLU PERBAIKAN: $1"
  else log_warn "PERLU PERBAIKAN (tidak memblokir deploy): $1"; fi
  log_info "    perbaiki: $2"
}
print_summary() {
  local i m c
  echo; log_info "=== HASIL PREFLIGHT ==="
  echo "OK (${#PF_OK[@]}):"
  for (( i = 0; i < ${#PF_OK[@]}; i++ )); do echo "  [OK] ${PF_OK[$i]}"; done
  echo "PERLU PERBAIKAN (${#PF_FIX[@]}):"
  for (( i = 0; i < ${#PF_FIX[@]}; i++ )); do
    m="${PF_FIX[$i]%%$'\t'*}"; c="${PF_FIX[$i]#*$'\t'}"
    echo "  $((i + 1)). ${m}"; echo "       -> ${c}"
  done
  if (( ${#PF_INFO[@]} )); then echo "INFO:"; for (( i = 0; i < ${#PF_INFO[@]}; i++ )); do echo "  - ${PF_INFO[$i]}"; done; fi
}
# gate - --check stops here; a normal deploy stops only on blocking problems.
gate() {
  print_summary
  if (( CHECK )); then
    echo
    if (( PF_BLOCK == 0 )); then log_ok "Siap deploy: ./scripts/deploy-release.sh ${DATE} ${ROLE}"; else log_warn "BELUM siap deploy: ${PF_BLOCK} masalah memblokir."; fi
    (( ${#PF_FIX[@]} == 0 )) || exit 1
    exit 0
  fi
  (( PF_BLOCK == 0 )) || die "Preflight gagal (${PF_BLOCK} masalah memblokir). Jalankan perintah perbaikan di atas lalu ulangi."
}

# --- sudo -n ------------------------------------------------------------------------
SUDO_OK=1
if [[ "$(id -u)" -ne 0 ]] && ! sudo -n true 2>/dev/null; then SUDO_OK=0; fi
if (( SUDO_OK )); then pf_ok "sudo -n true"
else pf_fix "sudo meminta password (sudo -n true gagal)" "sudo -v   # lalu ulangi perintah ini" 1; fi
(( CHECK )) || (( SUDO_OK )) || gate

# git_preflight DIR - branch main, clean tree, origin = EXPECT_REMOTE of the manifest (empty = only printed),
# EXPECT_COMMIT on origin/main. A failing fetch is reported and the other checks continue.
git_preflight() {
  local dir="$1" br url slug dirty fetched=1 cur
  log_info "[preflight] git: ${dir}"
  br="$(run_as git -C "${dir}" rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?')"
  if [[ "${br}" == "main" ]]; then pf_ok "branch main"
  else pf_fix "repo ada di branch '${br}', harus 'main'" "${OWN_PFX}git -C ${dir} checkout main"; fi
  dirty="$(run_as git -C "${dir}" status --porcelain --untracked-files=no 2>/dev/null || true)"
  if [[ -z "${dirty}" ]]; then pf_ok "working tree bersih (file ter-track)"
  else pf_fix "ada perubahan pada file ter-track di ${dir}" "${OWN_PFX}git -C ${dir} status --short   # lalu git stash / git checkout -- <file>"; fi
  url="$(run_as git -C "${dir}" remote get-url origin 2>/dev/null || true)"
  log_info "[preflight] remote origin: ${url:-<tidak ada>}"
  slug="$(remote_slug "${url}")"
  if [[ -z "${url}" ]]; then pf_fix "repo ini tidak punya remote origin" "periksa EXPECT_REMOTE di manifest ${MANIFEST} dan: ${OWN_PFX}git -C ${dir} remote -v"
  elif [[ -z "${EXPECT_REMOTE}" ]]; then pf_info "remote origin = ${slug} (EXPECT_REMOTE kosong di manifest: tidak diperiksa)"
  elif [[ "${slug}" == "$(tr 'A-Z' 'a-z' <<<"${EXPECT_REMOTE}")" ]]; then pf_ok "remote origin = ${slug} (sesuai EXPECT_REMOTE)"
  else pf_fix "remote origin ${slug} berbeda dari EXPECT_REMOTE ${EXPECT_REMOTE} (${url})" "periksa EXPECT_REMOTE di manifest ${MANIFEST}"; fi
  log_info "[preflight] git fetch origin main ..."
  if ! run_as timeout 60 env GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=15" git -C "${dir}" fetch origin main; then
    fetched=0; pf_fix "git fetch origin main gagal atau timeout 60 detik (jaringan/kredensial/kunci SSH)" "${OWN_PFX}git -C ${dir} fetch origin main"
  fi
  if run_as git -C "${dir}" merge-base --is-ancestor "${EXPECT_COMMIT}" origin/main 2>/dev/null; then pf_ok "EXPECT_COMMIT ${EXPECT_COMMIT:0:7} ada di origin/main"
  else pf_fix "EXPECT_COMMIT ${EXPECT_COMMIT:0:7} TIDAK ada di origin/main$( ((fetched)) || echo ' (fetch gagal: ref lokal bisa usang)')" "pastikan merge ke main sudah di-push, lalu: ${OWN_PFX}git -C ${dir} fetch origin main"; fi
  cur="$(run_as git -C "${dir}" rev-parse --short HEAD 2>/dev/null || echo '?')"
  if run_as git -C "${dir}" merge-base --is-ancestor HEAD "${EXPECT_COMMIT}" 2>/dev/null; then pf_info "commit server ${cur} adalah leluhur EXPECT_COMMIT (fast-forward)"
  else pf_info "commit server ${cur} BUKAN leluhur EXPECT_COMMIT (sudah lebih maju/menyimpang atau belum ter-fetch)"; fi
}

# =============================================================================
if [[ "${ROLE}" == "fe" ]]; then
  if [[ -z "${FE_REPO}" || ! -d "${FE_REPO}/.git" ]]; then
    pf_fix "FRONTEND_REPO_DIR kosong dan tidak ketemu otomatis (atau bukan repo git)" "./scripts/env-set.sh --fe FRONTEND_REPO_DIR <path-repo-frontend>"
    gate
  fi
  OWNER="$(owner_of "${FE_REPO}")"; OWN_PFX=""; [[ "${OWNER}" == "$(id -un)" ]] || OWN_PFX="sudo -u ${OWNER} "
  [[ "${OWNER}" != "root" ]] || { pf_fix "${FE_REPO} dimiliki root" "sudo chown -R $(id -un) ${FE_REPO}"; gate; }
  if (( ! SUDO_OK )) && [[ "${OWNER}" != "$(id -un)" ]]; then gate; fi
  init_privs "${OWNER}"
  git_preflight "${FE_REPO}"
  if run_as test -f "${FE_REPO}/.env.production" || run_as test -f "${FE_REPO}/.env.production.local"; then pf_ok ".env.production(.local) ada di ${FE_REPO}"
  else pf_fix "tidak ada .env.production di ${FE_REPO} (build akan salah URL API)" "buat ${FE_REPO}/.env.production (VITE_*; lihat .env.example di repo FE)"; fi
  if [[ -n "${FRONTEND_DIR:-}" ]]; then pf_ok "FRONTEND_DIR=${FRONTEND_DIR}"
  else pf_fix "FRONTEND_DIR kosong di env/frontend.env" "nano ${REPO_DIR}/env/frontend.env   # isi FRONTEND_DIR (web root)"; fi
  SITE="/etc/nginx/sites-available/${FRONTEND_DOMAIN:-lms.pmli.co.id}.conf"
  if [[ -r "${SITE}" ]]; then
    if grep -Eq 'try_files[^;]*/index\.html' "${SITE}"; then pf_ok "nginx ${SITE}: try_files ... /index.html (SPA fallback)"
    else pf_fix "nginx ${SITE} tanpa fallback SPA (try_files ... /index.html)" "sudo ./scripts/06-update-frontend-nginx.sh"; fi
    if [[ "${REQUIRE_HTTPS:-0}" == "1" ]]; then
      if grep -Eq 'listen[^;]*(443[^;]*ssl|ssl[^;]*443)' "${SITE}"; then pf_ok "nginx ${SITE}: listen 443 ssl"
      else pf_fix "nginx ${SITE} tanpa 'listen 443 ssl' padahal REQUIRE_HTTPS=1" "sudo ./scripts/06-update-frontend-nginx.sh"; fi
    fi
  else pf_info "nginx ${SITE} tidak terbaca (dilewati)"; fi
  pf_info "node $(run_as node -v 2>/dev/null || echo '?') / npm $(run_as npm -v 2>/dev/null || echo '?')"
  if [[ -n "${API_PROBE}" ]]; then
    # read-only: unauthenticated GET; the route exists only in the matching API release
    # (exists -> 401/403 from auth or 422 from validation, missing -> 404). Never blocks: the API may be unreachable from here.
    API_BASE="$(run_as cat "${FE_REPO}/.env.production" "${FE_REPO}/.env.production.local" 2>/dev/null | sed -n 's/^[[:space:]]*VITE_API_BASE_URL=//p' | tail -n 1 | tr -d "\"'\r" || true)"
    API_BASE="${API_BASE%/}"
    if [[ "${API_BASE}" == http* ]]; then
      PC="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 -H 'Accept: application/json' "${API_BASE}${API_PROBE}" 2>/dev/null || true)"
      case "${PC}" in
        401|403|422|200) pf_ok "API sudah di rilis ini (GET ${API_BASE}${API_PROBE} -> ${PC})" ;;
        404) pf_fix "API BELUM di rilis ${DATE} (GET ${API_BASE}${API_PROBE} -> 404)" "deploy API dulu di API VM: ./scripts/deploy-release.sh ${DATE}" 0 ;;
        *) pf_info "status API tidak bisa dicek (GET ${API_BASE}${API_PROBE} -> ${PC}). Pastikan API ${DATE} sudah dideploy." ;;
      esac
    else pf_info "VITE_API_BASE_URL tidak terbaca; status API tidak dicek. Pastikan API ${DATE} sudah dideploy."; fi
  fi
  gate
  log_info "[1/2] update-frontend.sh ..."
  "${SCRIPT_DIR}/update-frontend.sh" "${FE_REPO}" --release "${MANIFEST}" --reload-nginx ${YES_ARGS[@]+"${YES_ARGS[@]}"} \
    || die "update-frontend.sh gagal. Rollback: ./scripts/rollback-release.sh ${DATE} fe"
  log_info "[2/2] Ringkasan"
  SF="$(state_dir)/${DATE}-fe.env"
  log_info "State: ${SF}"
  log_info "  before: $(kv_get "${SF}" BEFORE_COMMIT | cut -c1-7)  after: $(kv_get "${SF}" AFTER_COMMIT | cut -c1-7)"
  log_info "  release sebelumnya: $(kv_get "${SF}" PREV_RELEASE)  baru: $(kv_get "${SF}" NEW_RELEASE)"
  log_info "Rollback: ./scripts/rollback-release.sh ${DATE} fe"
  exit 0
fi

# ------------------------------------ API ------------------------------------
if [[ ! -f "${APP}/artisan" || ! -f "${APP}/.env" ]]; then
  pf_fix "${APP} bukan aplikasi Laravel (artisan/.env tidak ada)" "nano ${REPO_DIR}/env/api.env   # periksa APP_DIR (sekarang: ${APP})"
  gate
fi
OWNER="$(owner_of "${APP}")"; OWN_PFX=""; [[ "${OWNER}" == "$(id -un)" ]] || OWN_PFX="sudo -u ${OWNER} "
[[ "${OWNER}" != "root" ]] || { pf_fix "${APP} dimiliki root" "sudo chown -R $(id -un) ${APP}"; gate; }
if (( ! SUDO_OK )) && [[ "${OWNER}" != "$(id -un)" ]]; then gate; fi
init_privs "${OWNER}"
ENV_TXT="$(run_as cat "${APP}/.env")" || { pf_fix "tidak bisa membaca ${APP}/.env sebagai ${OWNER}" "${OWN_PFX}cat ${APP}/.env >/dev/null"; gate; }
cd "${APP}"
ENVSET="./scripts/env-set.sh"

log_info "[1/6] Preflight"
git_preflight "${APP}"
v="$(envv APP_ENV)"
if [[ "${v}" == "production" ]]; then pf_ok ".env APP_ENV=production"
else pf_fix ".env APP_ENV='${v:-<kosong>}' (harus production)" "nano ${APP}/.env   # APP_ENV=production, lalu: cd ${APP} && php artisan config:clear"; fi
v="$(envv FRONTEND_URL)"
if [[ "${v}" != https://* || "${v}" == *localhost* || "${v}" == *127.0.0.1* ]]; then
  pf_fix ".env FRONTEND_URL='${v:-<kosong>}' harus https:// dan bukan localhost" "${ENVSET} FRONTEND_URL https://${FRONTEND_DOMAIN:-lms.pmli.co.id}"
elif [[ "${v}" == */ ]]; then
  pf_fix ".env FRONTEND_URL='${v}' diakhiri '/' (tautan email bisa ganda)" "${ENVSET} FRONTEND_URL ${v%/}" 0
else pf_ok ".env FRONTEND_URL=${v}"; fi
v="$(envv MAIL_MAILER)"
if [[ -n "${v}" && "${v}" != "log" && "${v}" != "array" ]]; then pf_ok ".env MAIL_MAILER=${v}"
else pf_fix ".env MAIL_MAILER='${v:-<kosong>}' tidak boleh kosong/log/array (email CEN tidak terkirim)" "nano ${APP}/.env   # MAIL_MAILER=smtp + MAIL_HOST/MAIL_PORT/MAIL_USERNAME/MAIL_PASSWORD/MAIL_ENCRYPTION (rahasia, isi manual)"; fi
v="$(envv QUEUE_CONNECTION)"
if [[ "${v}" == "database" ]]; then pf_ok ".env QUEUE_CONNECTION=database"
else pf_fix ".env QUEUE_CONNECTION='${v:-<kosong>}' (harus database)" "${ENVSET} QUEUE_CONNECTION database"; fi
v="$(envv CACHE_STORE | tr 'A-Z' 'a-z')"
if [[ "${v}" != "array" && "${v}" != "null" ]]; then pf_ok ".env CACHE_STORE=${v:-<default>}"
else pf_fix ".env CACHE_STORE='${v}' tidak boleh array/null" "${ENVSET} CACHE_STORE database"; fi
v="$(envv DB_QUEUE_RETRY_AFTER)"
if [[ "${v}" =~ ^[0-9]+$ ]] && (( v > 120 )); then pf_ok ".env DB_QUEUE_RETRY_AFTER=${v} (> worker --timeout 120)"
else pf_fix ".env DB_QUEUE_RETRY_AFTER='${v:-<kosong, default 90>}' harus > 120 (worker --timeout=120), atau job bisa jalan dua kali" "${ENVSET} DB_QUEUE_RETRY_AFTER 180" 0; fi

log_info "[preflight] tabel legacy (read-only): engine dan jumlah baris ..."
LEGACY_PHP='foreach (["certificate_generals","course_codes","certificate_events"] as $t) {
  try { $r = DB::connection("legacy")->selectOne("select ENGINE as e from information_schema.TABLES where TABLE_SCHEMA = database() and TABLE_NAME = ?", [$t]);
    if (!$r) { echo "LEGACY $t: (tidak ada)\n"; continue; }
    echo "LEGACY $t: engine=" . $r->e . " baris=" . DB::connection("legacy")->table($t)->count() . "\n";
  } catch (\Throwable $e) { echo "LEGACY $t: tidak terbaca (" . get_class($e) . ")\n"; } }'
LEG=""; if command -v php >/dev/null 2>&1; then LEG="$(run_as php -d display_errors=stderr "${APP}/artisan" tinker --execute="${LEGACY_PHP}" 2>&1 || true)"; fi
if grep -q '^LEGACY ' <<<"${LEG}"; then while read -r l; do pf_info "${l}"; done < <(grep '^LEGACY ' <<<"${LEG}")
else pf_info "tabel legacy tidak terbaca (php/tinker/koneksi legacy) - dilewati"; fi

# failed-jobs baseline (the smoke check compares against it)
failed_count() {
  local out; out="$(run_as php artisan queue:failed --no-ansi 2>&1 || true)"
  if grep -qi 'no failed jobs' <<<"${out}"; then echo 0; else grep -cE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-' <<<"${out}" || true; fi
}
FAILED_BEFORE="$(failed_count)"; pf_info "queue:failed sebelum deploy: ${FAILED_BEFORE}"

SCHED_AT="$(sched_where "${OWNER}" "${WEB_USER}" root || true)"
UNIT_FILE="/etc/systemd/system/pmli-queue.service"
if [[ -n "${SCHED_AT}" ]]; then pf_ok "scheduler: schedule:run ada (${SCHED_AT})"
else pf_fix "scheduler: tidak ada 'schedule:run' di crontab ${OWNER}/${WEB_USER}/root atau /etc/cron.d" "sudo ./scripts/setup-workers.sh   # dikerjakan otomatis oleh deploy" 0; fi
QS="$(sd is-active pmli-queue.service 2>/dev/null || true)"
if [[ "${QS}" == "active" ]] && grep -q -- '--timeout=120' "${UNIT_FILE}" 2>/dev/null; then pf_ok "worker: pmli-queue active dengan --timeout=120"
else pf_fix "worker: pmli-queue ${QS:-tidak ada}${QS:+ / unit tanpa --timeout=120}" "sudo ./scripts/setup-workers.sh   # dikerjakan otomatis oleh deploy" 0; fi
if grep -q -- 'pmli-v2' "${UNIT_FILE}" 2>/dev/null; then pf_ok "worker: unit memuat antrean pmli-v2"
else pf_fix "worker: unit pmli-queue belum memuat antrean pmli-v2 (antrean default BE)" "sudo ./scripts/setup-workers.sh   # dikerjakan otomatis oleh deploy" 0; fi

# PREV_RELEASE: the previous release must be installed (HEAD at/after its commit, its migrations Ran).
if [[ -n "${PREV_RELEASE}" ]]; then
  PREV_MF="${REPO_DIR}/releases/${PREV_RELEASE}/api.conf"
  PREV_FIX="Jalankan rilis ${PREV_RELEASE} dulu: ./scripts/deploy-release.sh ${PREV_RELEASE}"
  log_info "[preflight] rilis sebelumnya ${PREV_RELEASE} harus sudah terpasang ..."
  if [[ ! -f "${PREV_MF}" ]]; then pf_fix "manifest rilis sebelumnya tidak ada: ${PREV_MF}" "git -C ${REPO_DIR} pull   # repo deployment usang?"
  else
    PREV_COMMIT="$(kv_get "${PREV_MF}" EXPECT_COMMIT)"; PREV_MIGS="$(kv_get "${PREV_MF}" MIGRATIONS)"
    HEAD_NOW="$(run_as git -C "${APP}" rev-parse HEAD 2>/dev/null || echo '?')"
    if [[ -n "${PREV_COMMIT}" ]] && run_as git -C "${APP}" merge-base --is-ancestor "${PREV_COMMIT}" HEAD 2>/dev/null; then
      pf_ok "HEAD server ${HEAD_NOW:0:7} = / setelah ${PREV_RELEASE} (${PREV_COMMIT:0:7})"
    else pf_fix "HEAD server ${HEAD_NOW:0:7} belum mencapai rilis ${PREV_RELEASE} (${PREV_COMMIT:0:7}). Jalankan rilis ${PREV_RELEASE} dulu" "${PREV_FIX}"; fi
    if [[ -n "${PREV_MIGS}" ]]; then
      if PST2="$(run_as php artisan migrate:status --no-ansi 2>&1)"; then
        mig_parse "${PST2}"; NOT_RAN=""
        for p in ${PREV_MIGS}; do n="$(basename "${p}" .php)"; grep -Fxq -- "${n}" <<<"${RAN_NAMES}" || NOT_RAN="${NOT_RAN} ${n}"; done
        if [[ -z "${NOT_RAN}" ]]; then pf_ok "semua $(wc -w <<<"${PREV_MIGS}" | tr -d ' ') migration rilis ${PREV_RELEASE} sudah Ran"
        else
          NR_N="$(wc -w <<<"${NOT_RAN}" | tr -d ' ')"; NR_SHOW="$(tr ' ' '\n' <<<"${NOT_RAN}" | grep . | head -n 3 | tr '\n' ' ')"
          pf_fix "migration rilis ${PREV_RELEASE} belum Ran (${NR_N}): ${NR_SHOW}$( ((NR_N > 3)) && echo '...'). Jalankan rilis ${PREV_RELEASE} dulu" "${PREV_FIX}"
        fi
      else pf_fix "migrate:status gagal ($(tail -n 1 <<<"${PST2}" | cut -c1-100))" "cd ${APP} && php artisan migrate:status"; fi
    fi
  fi
fi
# INFO_ROW_COUNTS: row counts (read-only), e.g. to estimate how long an ALTER TABLE takes.
if [[ -n "${INFO_ROW_COUNTS}" ]]; then
  RC_PHP='foreach (array_filter(explode(" ", getenv("PV_TABLES") ?: "")) as $t) {
    echo "ROWS $t=" . (Illuminate\Support\Facades\Schema::hasTable($t) ? DB::table($t)->count() : "tidak ada") . "\n"; }'
  RC_OUT="$(run_as env PV_TABLES="${INFO_ROW_COUNTS}" php -d display_errors=stderr artisan tinker --execute="${RC_PHP}" 2>&1 || true)"
  if grep -q '^ROWS ' <<<"${RC_OUT}"; then
    while read -r l; do pf_info "jumlah baris ${l#ROWS } (untuk perkiraan lama ALTER TABLE)"; done < <(grep '^ROWS ' <<<"${RC_OUT}")
  else pf_info "jumlah baris ${INFO_ROW_COUNTS} tidak terbaca (tinker) - dilewati"; fi
fi

# Release without migrations: the DB must already be fully migrated; any Pending stops the deploy.
if [[ -z "${MIGRATIONS:-}" ]]; then
  log_info "[preflight] MIGRATIONS kosong: rilis ini tanpa migration, migrate:status tidak boleh punya Pending ..."
  if PST="$(run_as php artisan migrate:status --no-ansi 2>&1)"; then
    mig_parse "${PST}"
    if [[ -z "${PENDING_NAMES}" ]]; then pf_ok "migrate:status: tidak ada Pending (rilis tanpa migration)"
    else pf_fix "ada migration Pending ($(grep -c . <<<"${PENDING_NAMES}")) padahal rilis ini tanpa migration: $(tr '\n' ' ' <<<"${PENDING_NAMES}")" "jangan deploy; periksa rilis sebelumnya / manifest. Daftar: cd ${APP} && php artisan migrate:status | grep Pending"; fi
  else pf_fix "migrate:status gagal ($(tail -n 1 <<<"${PST}" | cut -c1-100))" "cd ${APP} && php artisan migrate:status   # periksa koneksi DB/.env"; fi
fi

if (( CHECK )); then
  log_info "[check] daftar migration pending vs manifest (dihitung pada kode SAAT INI; setelah pull daftar final dihitung ulang)"
  if ST="$(run_as php artisan migrate:status --no-ansi 2>&1)"; then
    mig_parse "${ST}"; N_RAN=0; N_PEND=0; N_NEW=0; LISTED=""
    for p in ${MIGRATIONS:-}; do
      n="$(basename "${p}" .php)"; LISTED="${LISTED}${n}"$'\n'
      if grep -Fxq -- "${n}" <<<"${RAN_NAMES}"; then N_RAN=$((N_RAN + 1)); log_info "  Ran      ${n}"
      elif grep -Fxq -- "${n}" <<<"${PENDING_NAMES}"; then N_PEND=$((N_PEND + 1)); log_info "  Pending  ${n}"
      else N_NEW=$((N_NEW + 1)); log_info "  (belum ada di kode saat ini) ${n}"; fi
    done
    pf_info "manifest: $(wc -w <<<"${MIGRATIONS:-}" | tr -d ' ') migration = Ran ${N_RAN}, Pending ${N_PEND}, baru di kode yang akan di-pull ${N_NEW}"
    OTHER=""; while read -r n; do [[ -n "${n}" ]] || continue; grep -Fxq -- "${n}" <<<"${LISTED}" || OTHER="${OTHER}${n} "; done <<<"${PENDING_NAMES}"
    if [[ -z "${OTHER}" ]]; then pf_ok "tidak ada migration pending di luar manifest (pada kode saat ini)"
    else pf_fix "migration pending di luar manifest: ${OTHER}" "./scripts/list-migrations.sh <repo-be> <dari> <ke> --conf   # tambahkan ke MIGRATIONS di ${MANIFEST}"; fi
  else pf_info "migrate:status gagal pada kode saat ini ($(tail -n 1 <<<"${ST}" | cut -c1-100)) - dilewati"; fi
  CMDS="$(run_as php artisan list --raw 2>/dev/null || true)"
  for cmd in certification:backfill-course-codes cen:scan permissions:sync; do
    if grep -q "^${cmd} " <<<"${CMDS}"; then pf_ok "perintah artisan ${cmd} ada"
    else pf_info "perintah artisan ${cmd} belum ada di kode saat ini (normal sebelum pull)"; fi
  done
fi
gate

log_info "[2/6] update-api.sh (pull, composer, config:clear, cek migration vs manifest, backup, --pretend, konfirmasi, migrate, cache, restart) ..."
"${SCRIPT_DIR}/update-api.sh" "${APP}" --release "${MANIFEST}" ${YES_ARGS[@]+"${YES_ARGS[@]}"} ${SWAGGER_ARGS[@]+"${SWAGGER_ARGS[@]}"} \
  || die "update-api.sh gagal. Lihat log; rollback: ./scripts/rollback-release.sh ${DATE} api"

log_info "[3/6] permissions:sync (tanpa --prune) ..."
run_as php artisan permissions:sync --dry-run
run_as php artisan permissions:sync
run_as php artisan permission:cache-reset || log_warn "permission:cache-reset gagal (non-fatal)."
run_as php artisan view:clear || log_warn "view:clear gagal (non-fatal)."
run_as php artisan optimize || log_warn "optimize gagal (non-fatal)."
fix_permissions || true

log_info "[4/6] Worker (pmli-queue) dan scheduler ..."
NEED_WORKERS=0
if ! sd is-active --quiet pmli-queue.service 2>/dev/null; then log_info "pmli-queue belum aktif -> setup-workers.sh"; NEED_WORKERS=1
elif ! grep -q -- '--timeout=120' "${UNIT_FILE}" 2>/dev/null; then log_info "unit pmli-queue belum memakai --timeout=120 -> setup-workers.sh"; NEED_WORKERS=1
elif ! grep -q -- 'pmli-v2' "${UNIT_FILE}" 2>/dev/null; then log_info "unit pmli-queue belum memuat antrean pmli-v2 -> setup-workers.sh"; NEED_WORKERS=1
elif [[ -z "${SCHED_AT}" ]]; then log_info "scheduler belum ada -> setup-workers.sh"; NEED_WORKERS=1; fi
if (( NEED_WORKERS )); then priv env WEB_USER="${WEB_USER}" "${SCRIPT_DIR}/setup-workers.sh" "${APP}" || log_warn "setup-workers.sh selesai dengan peringatan (lihat di atas)."; fi
WORKER_V2=1
if ! grep -q -- 'pmli-v2' "${UNIT_FILE}" 2>/dev/null; then
  WORKER_V2=0
  log_warn "PERINGATAN: unit ${UNIT_FILE} belum memuat antrean pmli-v2 - job Payment/email TIDAK diproses. Jalankan: sudo ./scripts/setup-workers.sh"
fi
run_as php artisan queue:restart || log_warn "queue:restart gagal (non-fatal)."
QS="inactive"; for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do QS="$(sd is-active pmli-queue.service 2>/dev/null || true)"; [[ "${QS}" == "active" ]] && break; sleep 1; done
log_info "systemctl is-active pmli-queue: ${QS}"

log_info "[5/6] Smoke check (read-only) ..."
SM_OK=0; SM_FAIL=0; SM_LINES=""
# smoke NAME CMD... - run a function/command; OK when it returns 0.
smoke() {
  local name="$1"; shift
  if "$@"; then log_ok "SMOKE OK    ${name}"; SM_OK=$((SM_OK + 1)); SM_LINES="${SM_LINES}OK     ${name}"$'\n'
  else log_error "SMOKE GAGAL ${name}"; SM_FAIL=$((SM_FAIL + 1)); SM_LINES="${SM_LINES}GAGAL  ${name}"$'\n'; fi
}
route_count() { run_as php artisan route:list --path="$1" --json 2>/dev/null | grep -o '"uri"' | wc -l | tr -d ' '; }
chk_pending()  { local s n; s="$(run_as php artisan migrate:status --no-ansi)"; n="$(awk '$NF=="Pending"' <<<"${s}" | wc -l)"; (( n == 0 )); }
chk_cen()      { local n; n="$(route_count admin/cen)"; log_info "  route admin/cen: ${n}"; (( n > 0 )); }
chk_notif()    { local n; n="$(route_count admin/notifications)"; log_info "  route admin/notifications: ${n}"; (( n == 3 )); }
chk_schedule() { local s; s="$(run_as php artisan schedule:list --no-ansi 2>&1)"; grep -q 'cen:scan' <<<"${s}"; }
chk_scan()     { local o; o="$(run_as php artisan cen:scan --dry-run 2>&1)" || { printf '%s\n' "${o}" | tail -n 5 | sed 's/^/    /'; return 1; }; printf '%s\n' "${o}" | tail -n 8 | sed 's/^/    /'; }
chk_about()    { local o; o="$(run_as php artisan about --only=environment,cache,queue --no-ansi 2>&1)" || return 1; printf '%s\n' "${o}" | sed 's/^/    /'; }
chk_failed()   { local n; n="$(failed_count)"; log_info "  queue:failed: ${FAILED_BEFORE} -> ${n}"; (( n <= FAILED_BEFORE )); }
chk_up()       { local b c; b="$(envv APP_URL)"; b="${b%/}"; [[ -n "${b}" ]] || return 1; c="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "${b}/up" 2>/dev/null || true)"; log_info "  ${b}/up -> HTTP ${c}"; [[ "${c}" == "200" ]]; }
smoke "migrate:status tanpa Pending"          chk_pending
smoke "route admin/cen (> 0)"                 chk_cen
smoke "route admin/notifications (= 3)"       chk_notif
smoke "schedule:list memuat cen:scan"         chk_schedule
smoke "cen:scan --dry-run"                    chk_scan
smoke "about (environment, cache, queue)"     chk_about
smoke "queue:failed tidak bertambah"          chk_failed
smoke "GET /up = 200"                         chk_up
smoke "pmli-queue active"                     test "${QS}" = "active"
if [[ "${SMOKE_LOGIN}" == "1" ]]; then
  # read-only: no real login is attempted (empty body must fail validation = 422, never 500)
  chk_login_route() { local n; n="$(route_count auth/login)"; log_info "  route auth/login: ${n}"; (( n > 0 )); }
  chk_cache_store() { local v; v="$(envv CACHE_STORE | tr 'A-Z' 'a-z')"; log_info "  CACHE_STORE=${v:-<default>}"; [[ "${v}" != "array" && "${v}" != "null" ]]; }
  chk_login_422() {
    local b c; b="$(envv APP_URL)"; b="${b%/}"; [[ -n "${b}" ]] || return 1
    c="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 -X POST -H 'Accept: application/json' -H 'Content-Type: application/json' -d '{}' "${b}/api/v1/auth/login" 2>/dev/null || true)"
    log_info "  POST ${b}/api/v1/auth/login (body kosong) -> HTTP ${c}"; [[ "${c}" == "422" ]]
  }
  smoke "route auth/login ada"                  chk_login_route
  smoke "CACHE_STORE bukan array/null"          chk_cache_store
  smoke "POST /api/v1/auth/login body kosong = 422" chk_login_422
fi

log_info "[6/6] Ringkasan"
SF="$(state_dir)/${DATE}-api.env"
echo "  Commit:     $(kv_get "${SF}" BEFORE_COMMIT | cut -c1-7) -> $(kv_get "${SF}" AFTER_COMMIT | cut -c1-7)"
echo "  Migration:  $(kv_get "${SF}" MIGRATED | wc -w | tr -d ' ') dijalankan"
echo "  Backup:     $(kv_get "${SF}" BACKUP_DEFAULT)"
echo "              $(kv_get "${SF}" BACKUP_LEGACY)"
echo "  Worker:     pmli-queue ${QS}$( ((WORKER_V2)) && echo ' (antrean pmli-v2 OK)' || echo ' - BELUM memuat pmli-v2! Jalankan: sudo ./scripts/setup-workers.sh')"
echo "  Smoke:      OK=${SM_OK} GAGAL=${SM_FAIL}"; printf '%s' "${SM_LINES}" | sed 's/^/              /'
echo "  Log:        ${LOG_FILE}"
echo "  Rollback:   ./scripts/rollback-release.sh ${DATE} api"
(( SM_FAIL == 0 )) || die "${SM_FAIL} smoke check GAGAL - periksa log; rollback bila perlu."
