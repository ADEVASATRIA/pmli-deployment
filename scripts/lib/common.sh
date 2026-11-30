#!/usr/bin/env bash
# =============================================================================
# common.sh - shared helpers for the PMLI deployment scripts.
#
# This file is meant to be SOURCED, never executed:
#     source "${SCRIPT_DIR}/lib/common.sh"
#
# It deliberately does not change shell options; each calling script sets
#     set -Eeuo pipefail
# =============================================================================

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "[ERROR] common.sh must be sourced, not executed." >&2
  exit 1
fi

# --- Colours (only when stdout is a terminal) --------------------------------
if [[ -t 1 ]]; then
  C_RESET=$'\033[0m'; C_RED=$'\033[31m'; C_GREEN=$'\033[32m'
  C_YELLOW=$'\033[33m'; C_BLUE=$'\033[34m'
else
  C_RESET=''; C_RED=''; C_GREEN=''; C_YELLOW=''; C_BLUE=''
fi

# --- Logging -----------------------------------------------------------------
log_info()  { printf '%s[INFO]%s  %s\n'  "${C_BLUE}"   "${C_RESET}" "$*"; }
log_warn()  { printf '%s[WARN]%s  %s\n'  "${C_YELLOW}" "${C_RESET}" "$*" >&2; }
log_error() { printf '%s[ERROR]%s %s\n'  "${C_RED}"    "${C_RESET}" "$*" >&2; }
log_ok()    { printf '%s[OK]%s    %s\n'  "${C_GREEN}"  "${C_RESET}" "$*"; }

# die MESSAGE - log an error and exit non-zero.
die() { log_error "$*"; exit 1; }

# --- Generic helpers ---------------------------------------------------------
timestamp() { date +%Y%m%d-%H%M%S; }

# Backups are kept outside the config directories so a stray *.bak can never
# be picked up as live configuration (e.g. by MySQL's !includedir).
BACKUP_ROOT="${BACKUP_ROOT:-/var/backups/pmli-deploy}"
BACKUP_LAST_PATH=""

require_root() {
  [[ "${EUID}" -eq 0 ]] || die "This script must run as root (use: sudo $0 ...)."
}

# require_command CMD [HINT]
require_command() {
  local cmd="$1" hint="${2:-}"
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    die "Required command '${cmd}' not found.${hint:+ ${hint}}"
  fi
}

# require_file PATH [DESCRIPTION]
require_file() {
  local path="$1" desc="${2:-file}"
  [[ -f "${path}" ]] || die "Required ${desc} not found: ${path}"
}

# require_var NAME - fail if the named variable is unset or empty.
require_var() {
  local name="$1"
  [[ -n "${!name:-}" ]] || die "Required variable '${name}' is not set (check your env file)."
}

# confirm_hostname EXPECTED - refuse to continue on the wrong machine.
confirm_hostname() {
  local expected="$1" actual
  actual="$(hostname)"
  if [[ "${actual}" != "${expected}" ]]; then
    die "Hostname mismatch: this host is '${actual}', expected '${expected}'. Refusing to continue on the wrong server."
  fi
  log_ok "Hostname confirmed: ${actual}"
}

# backup_file PATH - copy PATH to ${BACKUP_ROOT} with a timestamp.
# Sets BACKUP_LAST_PATH. Does nothing (and returns 0) if PATH does not exist.
backup_file() {
  local src="$1" dest
  BACKUP_LAST_PATH=""
  if [[ ! -e "${src}" ]]; then
    log_info "No existing ${src} to back up."
    return 0
  fi
  install -d -m 0700 "${BACKUP_ROOT}"
  dest="${BACKUP_ROOT}/$(basename "${src}").$(timestamp).bak"
  cp -a -- "${src}" "${dest}"
  BACKUP_LAST_PATH="${dest}"
  log_ok "Backed up ${src} -> ${dest}"
}

# validate_ipv4 ADDRESS - returns 0 if valid dotted-quad IPv4.
validate_ipv4() {
  local ip="$1" octet
  local IFS=.
  [[ "${ip}" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
  for octet in ${ip}; do
    (( 10#${octet} <= 255 )) || return 1
  done
  return 0
}

# ip_present ADDRESS - is ADDRESS assigned to a local interface?
ip_present() {
  ip -4 -o addr show 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | grep -Fxq -- "$1"
}

# check_port HOST PORT [TIMEOUT_SECONDS] - TCP connect test, no data sent.
check_port() {
  local host="$1" port="$2" t="${3:-5}"
  timeout "${t}" bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "${host}" "${port}" >/dev/null 2>&1
}

# version_ge A B - returns 0 if version A >= version B.
version_ge() {
  printf '%s\n%s\n' "$2" "$1" | sort -V -C
}

# safe_systemctl_restart UNIT - restart, then verify the unit is active.
safe_systemctl_restart() {
  local unit="$1"
  require_command systemctl
  if ! systemctl cat "${unit}" >/dev/null 2>&1; then
    log_error "systemd unit '${unit}' does not exist."
    return 1
  fi
  log_info "Restarting ${unit} ..."
  if ! systemctl restart "${unit}"; then
    log_error "Restart of ${unit} failed. Recent log:"
    journalctl -u "${unit}" -n 30 --no-pager >&2 || true
    return 1
  fi
  sleep 2
  if ! systemctl is-active --quiet "${unit}"; then
    log_error "${unit} is not active after restart. Recent log:"
    journalctl -u "${unit}" -n 30 --no-pager >&2 || true
    return 1
  fi
  log_ok "${unit} is active."
}

# --- Env-file handling -------------------------------------------------------

# load_env_file PATH - read KEY=VALUE lines WITHOUT executing the file.
# Variables already present in the environment win, so a secret supplied at
# runtime (e.g. DB_APP_PASSWORD) is never overridden by a file.
load_env_file() {
  local file="$1" line key val
  require_file "${file}" "env file"
  while IFS= read -r line || [[ -n "${line}" ]]; do
    line="${line%$'\r'}"
    [[ -z "${line}" || "${line}" =~ ^[[:space:]]*# ]] && continue
    if [[ "${line}" =~ ^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
      key="${BASH_REMATCH[1]}"
      val="${BASH_REMATCH[2]}"
      if [[ "${val}" =~ ^\"(.*)\"$ || "${val}" =~ ^\'(.*)\'$ ]]; then
        val="${BASH_REMATCH[1]}"
      fi
      if [[ -z "${!key+x}" ]]; then
        export "${key}=${val}"
      fi
    else
      log_warn "Ignoring unparsable line in ${file}"
    fi
  done < "${file}"
  log_info "Loaded env file: ${file}"
}

# env_get FILE KEY - print the value of KEY from a Laravel-style .env file.
# Prints nothing if absent. Never logs the value; callers decide what to show.
env_get() {
  local file="$1" key="$2" line val
  line="$(grep -E "^[[:space:]]*${key}=" "${file}" 2>/dev/null | tail -n 1 || true)"
  [[ -n "${line}" ]] || return 0
  val="${line#*=}"
  val="${val%$'\r'}"
  if [[ "${val}" =~ ^\"(.*)\"[[:space:]]*(#.*)?$ ]]; then
    val="${BASH_REMATCH[1]}"
  elif [[ "${val}" =~ ^\'(.*)\'[[:space:]]*(#.*)?$ ]]; then
    val="${BASH_REMATCH[1]}"
  else
    val="${val%%[[:space:]]#*}"
    val="${val%"${val##*[![:space:]]}"}"
  fi
  printf '%s' "${val}"
}

# --- System info helpers -----------------------------------------------------

# free_disk_kb PATH - free space (KiB) on the filesystem holding PATH.
free_disk_kb() { df -Pk -- "$1" | awk 'NR==2 {print $4}'; }

# show_disk LABEL - print human-readable free space for /.
show_disk() {
  log_info "Disk ($1):"
  df -h / | sed 's/^/        /'
}

# os_field KEY - read a field from /etc/os-release.
os_field() {
  ( . /etc/os-release 2>/dev/null && printf '%s' "${!1:-}" )
}

# =============================================================================
# Release/deploy helpers (update-api.sh, deploy-release.sh, rollback-release.sh,
# cen-setup.sh, setup-workers.sh). Safe on slow consoles: no pager, no hidden
# sudo password prompt, bounded systemd calls.
# =============================================================================
export SYSTEMD_PAGER=cat PAGER=cat

# sd ARGS / jd ARGS - systemctl / journalctl that never page and never hang.
sd() { timeout 15 systemctl --no-pager "$@"; }
jd() { timeout 15 journalctl --no-pager "$@"; }

# require_sudo_n - fail fast (instead of hanging on a password prompt).
require_sudo_n() {
  [[ "$(id -u)" -eq 0 ]] && return 0
  sudo -n true 2>/dev/null || die "sudo meminta password (sudo -n true gagal). Jalankan 'sudo -v' dulu lalu ulangi, atau beri NOPASSWD untuk user deploy."
}

# init_privs OWNER - defines run_as (as the folder OWNER) and priv (as root), both with sudo -n.
init_privs() {
  local owner="$1"
  if [[ "$(id -un)" == "${owner}" ]]; then run_as() { "$@"; }; else run_as() { sudo -n -H -u "${owner}" -- "$@"; }; fi
  if [[ "$(id -u)" -eq 0 ]]; then priv() { "$@"; }; else priv() { sudo -n "$@"; }; fi
}

# ask_yn PROMPT - y/N; auto-yes when AUTO_YES=1 (--yes); dies without a terminal.
AUTO_YES="${AUTO_YES:-0}"
ask_yn() {
  local ans
  if [[ "${AUTO_YES}" == "1" ]]; then log_info "$1 -> y (--yes)"; return 0; fi
  [[ -t 0 ]] || die "Confirmation needed but no terminal available."
  read -r -p "$1 [y/N] " ans; [[ "${ans}" =~ ^[yY]$ ]]
}

# envv KEY - value of KEY from ENV_TXT (the Laravel .env text read as the app owner).
envv() {
  local line val
  line="$(printf '%s\n' "${ENV_TXT}" | grep -E "^[[:space:]]*$1=" | tail -n 1 || true)"
  val="${line#*=}"; val="${val%$'\r'}"
  if [[ "${val}" =~ ^\"(.*)\"$ || "${val}" =~ ^\'(.*)\'$ ]]; then val="${BASH_REMATCH[1]}"; fi
  printf '%s' "${val}"
}

# fix_permissions - needs APP OWNER WEB_USER and priv: storage + bootstrap/cache must stay
# usable by PHP-FPM (owner = deploy user, group = WEB_USER, group rwX, setgid dirs).
fix_permissions() {
  local d rc=0
  for d in "${APP}/storage" "${APP}/bootstrap/cache"; do
    [[ -d "${d}" ]] || continue
    priv chown -R "${OWNER}:${WEB_USER}" "${d}" || rc=1
    priv chmod -R ug+rwX "${d}" || rc=1
    priv find "${d}" -type d -exec chmod g+s {} + || rc=1
  done
  (( rc == 0 )) && log_ok "Permissions fixed (storage, bootstrap/cache: ${OWNER}:${WEB_USER}, ug+rwX, setgid dirs)." \
    || log_warn "fix_permissions had errors; check ownership of ${APP}/storage and ${APP}/bootstrap/cache."
  return "${rc}"
}

# valid_release_id ID - YYYY-MM-DD or YYYY-MM-DD-N (N = 1..99, second release of the same day).
valid_release_id() { [[ "${1:-}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}(-[0-9]{1,2})?$ ]]; }

# release_date MANIFEST - full release id from the manifest's folder (releases/<id>/x.conf), else today.
# (The name is historical: it returns the id incl. any -N suffix, so state files never collide.)
release_date() {
  local d; d="$(basename "$(dirname "$(readlink -f "$1" 2>/dev/null || echo "$1")")")"
  if valid_release_id "${d}"; then printf '%s' "${d}"; else date +%F; fi
}

# start_log NAME - tee all further output into ~/deploy-logs/NAME-<ts>.log (0600); the console keeps
# its colours, the log does not. Output goes through a FIFO to a background `tee | sed`, so the
# script can wait for it: every EXIT trap of a script that calls start_log MUST end with stop_log,
# otherwise the shell prompt can come back before the last lines are printed.
LOG_FILE=""; TEE_PID=""
start_log() {
  local dir="${HOME}/deploy-logs" fifo
  install -d -m 0700 "${dir}"
  LOG_FILE="${dir}/$1-$(timestamp).log"
  ( umask 077; : > "${LOG_FILE}" )
  fifo="$(mktemp -u "${TMPDIR:-/tmp}/pmli-log.XXXXXX")"; mkfifo -m 600 "${fifo}"
  exec 3>&1 4>&2                                  # the real console, restored by stop_log
  tee -a /dev/fd/3 < "${fifo}" | sed -u $'s/\033\\[[0-9;]*m//g' >> "${LOG_FILE}" &
  TEE_PID=$!                                      # PID of the last stage: it ends only after tee flushed
  exec > "${fifo}" 2>&1
  rm -f -- "${fifo}"
  log_info "Log: ${LOG_FILE}"
}
# stop_log - put the console back, close our end of the pipe (tee then sees EOF) and wait until
# everything has been printed and written to the log (at most ~10 s). Idempotent.
stop_log() {
  local i
  [[ -n "${TEE_PID}" ]] || return 0
  exec 1>&3 2>&4
  for (( i = 0; i < 100; i++ )); do kill -0 "${TEE_PID}" 2>/dev/null || break; sleep 0.1; done
  if ! kill -0 "${TEE_PID}" 2>/dev/null; then wait "${TEE_PID}" 2>/dev/null || true; fi
  exec 3>&- 4>&-
  TEE_PID=""
}

# state_dir - ~/deploy-state (0700); prints the path.
state_dir() { install -d -m 0700 "${HOME}/deploy-state"; printf '%s' "${HOME}/deploy-state"; }

# kv_get FILE KEY - value of KEY="value" in a state file (empty if absent); never sources the file.
kv_get() { if [[ -f "$1" ]]; then sed -n "s/^$2=\"\\(.*\\)\"\$/\\1/p" "$1" | tail -n 1; fi; }

# resolve_role [api|fe] - needs SCRIPT_DIR. Loads env/api.env and env/frontend.env (when present)
# and sets ROLE, APP (APP_DIR) and FE_REPO (FRONTEND_REPO_DIR). Role is auto-detected: api when
# APP/artisan exists, fe when FRONTEND_REPO_DIR is a git checkout.
resolve_role() {
  local root; root="$(cd "${SCRIPT_DIR}/.." && pwd)"
  if [[ -f "${root}/env/api.env" ]]; then load_env_file "${root}/env/api.env"; fi
  if [[ -f "${root}/env/frontend.env" ]]; then load_env_file "${root}/env/frontend.env"; fi
  APP="${APP_DIR:-/var/www/pmli-backend}"; APP="${APP%/}"
  FE_REPO="${FRONTEND_REPO_DIR:-}"; FE_REPO="${FE_REPO%/}"
  ROLE="${1:-}"
  if [[ -z "${ROLE}" ]]; then
    if [[ -f "${APP}/artisan" ]]; then ROLE=api
    else
      [[ -n "${FE_REPO}" ]] || detect_fe_repo "${root}/env/frontend.env" || true
      if [[ -n "${FE_REPO}" && -d "${FE_REPO}/.git" ]]; then ROLE=fe
      else die "Role tidak terdeteksi (tidak ada ${APP}/artisan; repo frontend tidak ditemukan). Perbaiki: ./scripts/env-set.sh --fe FRONTEND_REPO_DIR <path-repo-frontend>   (atau beri argumen api|fe)"; fi
    fi
  elif [[ "${ROLE}" == "fe" && -z "${FE_REPO}" ]]; then
    detect_fe_repo "${root}/env/frontend.env" || true
  fi
  [[ "${ROLE}" == "api" || "${ROLE}" == "fe" ]] || die "Role harus api atau fe."
}

# --- invocation / portability helpers --------------------------------------------
# refuse_root NAME ARGS... - the release scripts run as the deploy user and use `sudo -n` for
# root steps; ~/deploy-logs, ~/deploy-state and ~/backups must all be the deploy user's.
refuse_root() {
  local n="$1"; shift
  if [[ "$(id -u)" -eq 0 ]]; then die "Jalankan tanpa sudo: ./scripts/${n} $*"; fi
}

# owner_of PATH - owning user (GNU or BSD stat).
owner_of() { stat -c '%U' "$1" 2>/dev/null || stat -f '%Su' "$1"; }

# sched_where USER... - where a `schedule:run` entry lives (crontab of one of USERs, or /etc/cron.d); rc 1 if none.
sched_where() {
  local u ct
  for u in "$@"; do
    ct="$(timeout 15 sudo -n crontab -l -u "${u}" 2>/dev/null || true)"
    if grep -q 'schedule:run' <<<"${ct}"; then printf 'crontab %s' "${u}"; return 0; fi
  done
  if grep -qsr 'schedule:run' /etc/cron.d 2>/dev/null; then printf '/etc/cron.d'; return 0; fi
  return 1
}

# mig_parse STATUS_TEXT - sets RAN_NAMES and PENDING_NAMES from `artisan migrate:status` output.
mig_parse() {
  RAN_NAMES="$(printf '%s\n' "$1" | awk '$NF=="Ran" {print $1}')"
  PENDING_NAMES="$(printf '%s\n' "$1" | awk '$NF=="Pending" {print $1}')"
}

# --- sudo session (non-root, non --check runs) -------------------------------------------
SUDO_KEEPALIVE_PID=""
# stop_sudo_keepalive - kill the background refresher (idempotent; also called from EXIT traps).
stop_sudo_keepalive() {
  if [[ -n "${SUDO_KEEPALIVE_PID}" ]]; then
    pkill -P "${SUDO_KEEPALIVE_PID}" 2>/dev/null || true   # its current `sleep`
    kill "${SUDO_KEEPALIVE_PID}" 2>/dev/null || true
    SUDO_KEEPALIVE_PID=""
  fi
}
# sudo_session - when `sudo -n true` fails, ask for the password ONCE (`sudo -v`, the only password
# prompt of the run); then refresh the sudo timestamp every 50s in the background until the script
# ends (EXIT/INT/TERM). Does nothing as root. Dies without a terminal when a password is needed.
sudo_session() {
  [[ "$(id -u)" -ne 0 ]] || return 0
  if ! sudo -n true 2>/dev/null; then
    [[ -t 0 ]] || die "sudo meminta password dan tidak ada terminal. Jalankan 'sudo -v' dulu lalu ulangi."
    log_info "sudo memerlukan password (ini satu-satunya prompt password)."
    sudo -v || die "sudo -v gagal."
  fi
  local parent=$$   # the loop also ends by itself when this script is gone (e.g. kill -9)
  ( while kill -0 "${parent}" 2>/dev/null; do sudo -n -v 2>/dev/null || exit 0; sleep "${SUDO_KEEPALIVE_INTERVAL:-50}"; done ) 2>/dev/null &
  SUDO_KEEPALIVE_PID=$!
  trap 'stop_sudo_keepalive; exit 130' INT
  trap 'stop_sudo_keepalive; exit 143' TERM
  log_ok "Sesi sudo aktif (keepalive pid ${SUDO_KEEPALIVE_PID} setiap 50 detik)."
}

# remote_slug URL - "owner/repo" (lower-case, without .git) from an SSH (git@host:owner/repo.git)
# or HTTPS (https://[user@]host/owner/repo[.git]) git remote URL.
remote_slug() {
  local u="${1%/}" repo rest owner
  u="${u%.git}"; repo="${u##*[/:]}"; rest="${u%[/:]*}"; owner="${rest##*[/:]}"
  printf '%s/%s' "${owner}" "${repo}" | tr 'A-Z' 'a-z'
}

# detect_fe_repo [ENV_FILE] - for when FRONTEND_REPO_DIR is not set. Tries, in order:
#   (a) another key in env/frontend.env whose name contains REPO/SRC/SOURCE/PROJECT and whose
#       value is a git checkout (the keys that really exist on the server are not known here),
#   (b) $HOME/Learning-Course-FE,
#   (c) the first directory in $HOME that is a git repo with a package.json mentioning "vite".
# Sets FE_REPO (and exports FRONTEND_REPO_DIR); returns 1 when nothing is found.
detect_fe_repo() {
  local envf="${1:-}" cand="" k v d
  if [[ -n "${envf}" && -f "${envf}" ]]; then
    while IFS='=' read -r k v; do
      k="${k//[[:space:]]/}"
      [[ "${k}" =~ ^[A-Z_]*(REPO|SRC|SOURCE|PROJECT)[A-Z_]*$ ]] || continue
      v="${v%$'\r'}"; v="${v#\"}"; v="${v%\"}"; v="${v#\'}"; v="${v%\'}"; v="${v%/}"
      if [[ "${v}" == /* && -d "${v}/.git" ]]; then cand="${v}"; break; fi
    done < <(grep -E '^[[:space:]]*[A-Z_]+=' "${envf}" || true)
  fi
  if [[ -z "${cand}" && -d "${HOME}/Learning-Course-FE/.git" ]]; then cand="${HOME}/Learning-Course-FE"; fi
  if [[ -z "${cand}" ]]; then
    for d in "${HOME}"/*/; do
      d="${d%/}"
      if [[ -d "${d}/.git" && -f "${d}/package.json" ]] && grep -q '"vite"' "${d}/package.json" 2>/dev/null; then cand="${d}"; break; fi
    done
  fi
  [[ -n "${cand}" ]] || return 1
  FE_REPO="${cand}"; export FRONTEND_REPO_DIR="${cand}"
  log_info "FRONTEND_REPO_DIR otomatis: ${cand} (tambahkan ke env/frontend.env agar permanen)"
  log_info "  satu baris: ./scripts/env-set.sh --fe FRONTEND_REPO_DIR ${cand}"
}
