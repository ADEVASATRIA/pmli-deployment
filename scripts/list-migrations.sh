#!/usr/bin/env bash
# =============================================================================
# list-migrations.sh - migration files ADDED to the backend between two commits,
# in the order `php artisan migrate` runs them (sorted by file name, not by
# folder). Read-only; run it on a machine that has the backend repo.
#
# Usage:  ./scripts/list-migrations.sh REPO_DIR FROM TO [--conf]
#         FROM = commit/tag, or a release manifest (its EXPECT_COMMIT is used),
#                e.g. releases/2026-11-23/api.conf
#         --conf prints one MIGRATIONS="..." line for releases/<date>/api.conf
# Modified or deleted migration files are reported on stderr (never listed).
# =============================================================================
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

CONF=0; ARGS=()
for a in "$@"; do
  case "${a}" in
    --conf) CONF=1 ;;
    -h|--help) awk 'NR>1 && /^#/ {print; next} NR>1 {exit}' "${BASH_SOURCE[0]}"; exit 0 ;;
    -*) die "Unknown option: ${a}" ;;
    *) ARGS+=("${a}") ;;
  esac
done
(( ${#ARGS[@]} == 3 )) || die "Usage: $0 REPO_DIR FROM TO [--conf]"
REPO="${ARGS[0]}"; FROM="${ARGS[1]}"; TO="${ARGS[2]}"
require_command git
[[ -d "${REPO}/.git" ]] || die "${REPO} is not a git repository."

if [[ -f "${FROM}" ]]; then
  FROM="$(sed -n 's/^EXPECT_COMMIT="\(.*\)"$/\1/p' "${FROM}" | tail -n 1)"
  [[ -n "${FROM}" ]] || die "No EXPECT_COMMIT in the manifest given as FROM."
  log_info "FROM = ${FROM} (EXPECT_COMMIT of the manifest)" >&2
fi
for c in "${FROM}" "${TO}"; do git -C "${REPO}" cat-file -e "${c}^{commit}" 2>/dev/null || die "Commit not found in ${REPO}: ${c}"; done

PATHS=(-- 'Modules/*/database/migrations/*.php' 'database/migrations/*.php')
OTHER="$(git -C "${REPO}" diff --name-only --diff-filter=MDR "${FROM}" "${TO}" "${PATHS[@]}")"
[[ -z "${OTHER}" ]] || { log_warn "Migration files MODIFIED/DELETED/RENAMED (not listed - review by hand):" >&2; printf '%s\n' "${OTHER}" | sed 's/^/    /' >&2; }

# Laravel sorts the migration files of all paths by file name.
LIST="$(git -C "${REPO}" diff --name-only --diff-filter=A "${FROM}" "${TO}" "${PATHS[@]}" \
  | awk -F/ '{print $NF "\t" $0}' | LC_ALL=C sort | cut -f2-)"
COUNT="$(printf '%s\n' "${LIST}" | grep -c . || true)"
log_info "${COUNT} new migration(s) between ${FROM:0:7} and ${TO:0:7}" >&2
if (( CONF )); then printf 'MIGRATIONS="%s"\n' "$(printf '%s\n' "${LIST}" | tr '\n' ' ' | sed 's/ $//')"
else printf '%s\n' "${LIST}"; fi
