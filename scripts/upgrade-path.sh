#!/usr/bin/env bash
# Resolve the sequential minor-version upgrade path between two RKE2 versions.
# For each intermediate minor version, finds the highest available patch release
# from GitHub. Outputs one version per line in upgrade order (FROM excluded, TO included).
#
# Usage:
#   ./scripts/upgrade-path.sh --from v1.33.12+rke2r1 --to v1.36.1+rke2r1
#
# Example output (to stdout):
#   v1.34.5+rke2r2
#   v1.35.3+rke2r1
#   v1.36.1+rke2r1
set -euo pipefail

FROM_VERSION=""
TO_VERSION=""
GITHUB_API="https://api.github.com/repos/rancher/rke2/releases"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --from|-f) FROM_VERSION="$2"; shift 2 ;;
        --to|-t)   TO_VERSION="$2";   shift 2 ;;
        --help|-h)
            grep '^#' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *) echo "ERROR: Unknown argument: $1  (use --help for usage)"; exit 1 ;;
    esac
done

[[ -z "$FROM_VERSION" ]] && { echo "ERROR: --from is required (e.g. v1.33.12+rke2r1)" >&2; exit 1; }
[[ -z "$TO_VERSION" ]]   && { echo "ERROR: --to is required (e.g. v1.36.1+rke2r1)" >&2;   exit 1; }

# ── Version parsing helpers ───────────────────────────────────────────────────
minor_of() { echo "$1" | sed 's/v1\.\([0-9]*\)\..*/\1/'; }
patch_of() { echo "$1" | sed 's/v1\.[0-9]*\.\([0-9]*\)+.*/\1/'; }
rev_of()   { echo "$1" | sed 's/.*rke2r\([0-9]*\)$/\1/'; }

FROM_MINOR=$(minor_of "$FROM_VERSION")
TO_MINOR=$(minor_of "$TO_VERSION")

if ! [[ "$FROM_MINOR" =~ ^[0-9]+$ && "$TO_MINOR" =~ ^[0-9]+$ ]]; then
    echo "ERROR: Could not parse minor versions from '$FROM_VERSION' and '$TO_VERSION'" >&2
    exit 1
fi

if [[ "$FROM_MINOR" -ge "$TO_MINOR" ]]; then
    echo "ERROR: FROM version (v1.${FROM_MINOR}.x) must be older than TO version (v1.${TO_MINOR}.x)" >&2
    exit 1
fi

# ── Fetch all release tags from GitHub (paginated) ────────────────────────────
echo "Fetching RKE2 release list from GitHub..." >&2
ALL_TAGS=""
page=1
while true; do
    page_tags=$(curl -fsSL "${GITHUB_API}?per_page=100&page=${page}" \
        | grep '"tag_name"' \
        | sed 's/.*"tag_name": *"\(.*\)".*/\1/' \
        | grep -E '^v1\.[0-9]+\.[0-9]+\+rke2r[0-9]+$' || true)
    [[ -z "$page_tags" ]] && break
    ALL_TAGS="${ALL_TAGS}${page_tags}"$'\n'
    count=$(printf '%s\n' "$page_tags" | grep -c . || true)
    [[ "$count" -lt 100 ]] && break
    ((page++))
done

if [[ -z "$ALL_TAGS" ]]; then
    echo "ERROR: Failed to fetch release list from GitHub" >&2
    exit 1
fi

# ── Find highest patch release for a given minor version ─────────────────────
latest_for_minor() {
    local minor="$1"
    local candidates
    candidates=$(printf '%s\n' "$ALL_TAGS" \
        | grep -E "^v1\.${minor}\.[0-9]+\+rke2r[0-9]+$" || true)
    [[ -z "$candidates" ]] && return

    # Sort numerically by patch then rke2 revision, pick the highest
    printf '%s\n' "$candidates" | while IFS= read -r tag; do
        [[ -z "$tag" ]] && continue
        printf '%05d %05d %s\n' "$(patch_of "$tag")" "$(rev_of "$tag")" "$tag"
    done | sort -k1,1n -k2,2n | tail -1 | awk '{print $3}'
}

# ── Build and emit the upgrade path ──────────────────────────────────────────
echo "Upgrade path from v1.${FROM_MINOR}.x to v1.${TO_MINOR}.x:" >&2
for ((minor = FROM_MINOR + 1; minor <= TO_MINOR; minor++)); do
    if [[ "$minor" -eq "$TO_MINOR" ]]; then
        version="$TO_VERSION"
    else
        version=$(latest_for_minor "$minor")
        if [[ -z "$version" ]]; then
            echo "ERROR: No RKE2 releases found for v1.${minor}.x — cannot build upgrade path" >&2
            exit 1
        fi
    fi
    echo "  step: ${version}" >&2
    echo "$version"
done
