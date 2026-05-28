#!/usr/bin/env bash
# Download RKE2 air-gap artifacts from GitHub releases.
# Places all files into OUTPUT_DIR, ready for use with install_method: airgap.
#
# Usage:
#   ./scripts/download-airgap.sh --version v1.36.1+rke2r1 --cni canal
#   ./scripts/download-airgap.sh --version v1.36.1+rke2r1 --cni cilium --output /tmp/rke2-artifacts
#   ./scripts/download-airgap.sh --version v1.36.1+rke2r1          # core only, no CNI images
set -euo pipefail

# ── Defaults ──────────────────────────────────────────────────────────────────
VERSION=""
CNI=""
ARCH="amd64"
OUTPUT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/airgap-artifacts"
GITHUB_BASE="https://github.com/rancher/rke2/releases/download"

# ── Argument parsing ───────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
    case "$1" in
        --version|-v)  VERSION="$2";    shift 2 ;;
        --cni|-c)      CNI="$2";        shift 2 ;;
        --arch|-a)     ARCH="$2";       shift 2 ;;
        --output|-o)   OUTPUT_DIR="$2"; shift 2 ;;
        --help|-h)
            grep '^#' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *) echo "ERROR: Unknown argument: $1  (use --help for usage)"; exit 1 ;;
    esac
done

if [[ -z "${VERSION}" ]]; then
    # Try to read from group_vars/all.yml if not supplied
    ALLVARS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/inventory/group_vars/all.yml"
    if [[ -f "${ALLVARS}" ]]; then
        VERSION="$(grep '^rke2_version:' "${ALLVARS}" | awk '{print $2}' | tr -d '"')"
    fi
fi

if [[ -z "${VERSION}" ]]; then
    echo "ERROR: --version is required (e.g. v1.36.1+rke2r1)"
    exit 1
fi

if [[ -n "${CNI}" && "${CNI}" != "canal" && "${CNI}" != "cilium" ]]; then
    echo "ERROR: --cni must be 'canal' or 'cilium'"
    exit 1
fi

# URL-encode '+' in the version string for GitHub download URLs
VERSION_URL="${VERSION//+/%2B}"
BASE_URL="${GITHUB_BASE}/${VERSION_URL}"

# Artifacts are stored under a version-named subdirectory so multiple versions
# can coexist (needed for sequential minor-version upgrades).
OUTPUT_DIR="${OUTPUT_DIR}/${VERSION}"
mkdir -p "${OUTPUT_DIR}"

echo "=== RKE2 Air-gap Artifact Downloader ==="
echo "  Version : ${VERSION}"
echo "  Arch    : ${ARCH}"
echo "  CNI     : ${CNI:-none (core images only)}"
echo "  Output  : ${OUTPUT_DIR}"
echo ""

# ── Helper: download with skip-if-exists ──────────────────────────────────────
download() {
    local url="$1"
    local dest="${OUTPUT_DIR}/$(basename "$1")"

    if [[ -f "${dest}" ]]; then
        echo "  [skip]  $(basename "${dest}") already exists"
        return
    fi

    echo "  [get]   $(basename "${dest}")"
    curl -fL --progress-bar "${url}" -o "${dest}"
}

# ── Core artifacts ────────────────────────────────────────────────────────────
echo "--> Core artifacts"
download "${BASE_URL}/rke2.linux-${ARCH}.tar.gz"

# Detect core image filename — renamed to rke2-images-core in RKE2 v1.28+
# GitHub release URLs redirect to S3; -L follows redirects so the HEAD probe works.
CORE_IMG="rke2-images-core.linux-${ARCH}.tar.zst"
if ! curl -fsIL "${BASE_URL}/${CORE_IMG}" >/dev/null 2>&1; then
    CORE_IMG="rke2-images.linux-${ARCH}.tar.zst"
fi
download "${BASE_URL}/${CORE_IMG}"

download "${BASE_URL}/sha256sum-${ARCH}.txt"

# ── CNI images (optional) ─────────────────────────────────────────────────────
if [[ -n "${CNI}" ]]; then
    echo "--> CNI images (${CNI})"
    download "${BASE_URL}/rke2-images-${CNI}.linux-${ARCH}.tar.zst"
fi

# ── install.sh ────────────────────────────────────────────────────────────────
INSTALL_SH="${OUTPUT_DIR}/install.sh"
if [[ -f "${INSTALL_SH}" ]]; then
    echo "  [skip]  install.sh already exists"
else
    echo "--> Installer script"
    curl -fsSL --progress-bar "https://get.rke2.io" -o "${INSTALL_SH}"
    chmod +x "${INSTALL_SH}"
fi

# ── Checksum verification ─────────────────────────────────────────────────────
echo ""
echo "--> Verifying checksums..."
cd "${OUTPUT_DIR}"
# Filter checksum file to only lines matching files we downloaded
sha256sum --check --ignore-missing "sha256sum-${ARCH}.txt"
cd - >/dev/null

# ── Summary ───────────────────────────────────────────────────────────────────
echo ""
echo "All artifacts verified. Directory contents:"
ls -lh "${OUTPUT_DIR}"
echo ""
echo "Next: set in inventory/group_vars/all.yml:"
echo "  install_method: airgap"
echo "  airgap_path: /ansible/airgap-artifacts"
if [[ -n "${CNI}" ]]; then
    echo "  cni: ${CNI}"
fi
echo ""
echo "Then run: make install"
