#!/usr/bin/env bash
# =============================================================================
# last-log.sh - open the newest log in ~/deploy-logs (written by deploy-release.sh,
# rollback-release.sh and cen-setup.sh) with `less -R +G`.
#
# Usage:  ./scripts/last-log.sh [filter]
#         filter  optional word that must appear in the log file name, e.g. api, fe,
#                 check, rollback, cen-setup, 2026-11-30.
# In less: starts at the bottom; PageUp/PageDown scroll, g = top, G = bottom, q = quit.
# Without a terminal (pipe/console capture) it prints the last 200 lines instead.
# =============================================================================
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
refuse_root last-log.sh "$@"

FILTER=""
case "${1:-}" in
  -h|--help) awk 'NR>1 && /^#/ {print; next} NR>1 {exit}' "${BASH_SOURCE[0]}"; exit 0 ;;
  -*) die "Unknown option: $1" ;;
  "") ;;
  *) FILTER="$1" ;;
esac
[[ "$#" -le 1 ]] || die "Usage: $0 [filter]"
[[ -z "${FILTER}" || "${FILTER}" =~ ^[A-Za-z0-9._-]+$ ]] || die "Filter hanya boleh huruf, angka, titik, garis bawah, dan minus."

DIR="${HOME}/deploy-logs"
LATEST=""
if [[ -d "${DIR}" ]]; then
  LATEST="$(ls -t "${DIR}"/*"${FILTER}"*.log 2>/dev/null | head -n 1 || true)"
fi
if [[ -z "${LATEST}" ]]; then
  log_warn "Tidak ada log${FILTER:+ yang cocok dengan '${FILTER}'} di ${DIR}."
  exit 0
fi

log_info "Log: ${LATEST} ($(date -r "${LATEST}" '+%F %T' 2>/dev/null || true))"
if [[ -t 1 ]] && command -v less >/dev/null 2>&1; then
  exec less -R +G "${LATEST}"
fi
tail -n 200 "${LATEST}"
