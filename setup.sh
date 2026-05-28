#!/usr/bin/env bash
# Bootstrap script for the rke2-ansible distribution package.
# Run once on a new host after extracting the tarball.
#
# Usage:
#   ./setup.sh [--rke2-version v1.30.2+rke2r1]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMAGE_NAME="rke2-ansible:latest"
RKE2_VERSION=""

# ── Argument parsing ───────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
    case "$1" in
        --rke2-version|-v)
            RKE2_VERSION="$2"
            shift 2
            ;;
        --help|-h)
            echo "Usage: $0 [--rke2-version <version>]"
            echo "  --rke2-version   RKE2 release to write into group_vars/all.yml"
            echo "                   Example: v1.30.2+rke2r1"
            exit 0
            ;;
        *)
            echo "Unknown argument: $1  (use --help for usage)"
            exit 1
            ;;
    esac
done

echo "=== RKE2 Ansible Installer Setup ==="

# ── Prerequisites ──────────────────────────────────────────────────────────────
if ! command -v docker &>/dev/null; then
    echo "ERROR: Docker is required but not found."
    echo "       Install it from: https://docs.docker.com/engine/install/"
    exit 1
fi

if ! docker info &>/dev/null 2>&1; then
    echo "ERROR: Docker daemon is not running, or the current user lacks permission."
    echo "       Try: sudo usermod -aG docker \$USER  (then log out and back in)"
    exit 1
fi

if ! command -v make &>/dev/null; then
    echo "WARNING: 'make' is not installed. Install it before running cluster operations."
    echo "         e.g.  sudo apt install make  |  sudo yum install make"
fi

# ── Load or build the Docker image ────────────────────────────────────────────
HOST_ARCH="$(uname -m)"

if [ -f "${SCRIPT_DIR}/image.tar" ]; then
    echo "--> Loading bundled Docker image..."
    docker load -i "${SCRIPT_DIR}/image.tar"

    # Detect arch mismatch: image may have been built on a different platform (e.g. macOS arm64)
    IMAGE_ARCH="$(docker inspect --format '{{.Architecture}}' "${IMAGE_NAME}" 2>/dev/null || true)"
    if [ -n "${IMAGE_ARCH}" ] && [ "${HOST_ARCH}" = "x86_64" ] && [ "${IMAGE_ARCH}" != "amd64" ]; then
        echo "WARNING: Loaded image architecture (${IMAGE_ARCH}) does not match this host (${HOST_ARCH})."
        echo "         Removing mismatched image and rebuilding natively..."
        docker rmi "${IMAGE_NAME}" >/dev/null
        if [ ! -f "${SCRIPT_DIR}/Dockerfile" ]; then
            echo "ERROR: Dockerfile not found. Cannot rebuild. Provide a correct image.tar."
            exit 1
        fi
        docker build --platform linux/amd64 -t "${IMAGE_NAME}" "${SCRIPT_DIR}"
        echo "    Image rebuilt for linux/amd64."
    else
        echo "    Image loaded: ${IMAGE_NAME} (${IMAGE_ARCH})"
    fi
elif [ -f "${SCRIPT_DIR}/Dockerfile" ]; then
    echo "--> No bundled image found. Building from Dockerfile (requires internet access)..."
    docker build --platform linux/amd64 -t "${IMAGE_NAME}" "${SCRIPT_DIR}"
    echo "    Image built: ${IMAGE_NAME}"
else
    echo "ERROR: Neither image.tar nor Dockerfile found in ${SCRIPT_DIR}"
    exit 1
fi

# ── Initialise inventory/hosts.yml ────────────────────────────────────────────
HOSTS_FILE="${SCRIPT_DIR}/inventory/hosts.yml"
HOSTS_EXAMPLE="${SCRIPT_DIR}/inventory/hosts.yml.example"

if [ ! -f "${HOSTS_FILE}" ]; then
    if [ -f "${HOSTS_EXAMPLE}" ]; then
        cp "${HOSTS_EXAMPLE}" "${HOSTS_FILE}"
        echo "--> Created inventory/hosts.yml from example template."
    fi
else
    echo "--> inventory/hosts.yml already exists, leaving it untouched."
fi

# ── Patch RKE2 version in group_vars/all.yml ──────────────────────────────────
ALL_YML="${SCRIPT_DIR}/inventory/group_vars/all.yml"

if [ -n "${RKE2_VERSION}" ]; then
    sed -i.bak "s|^rke2_version:.*|rke2_version: ${RKE2_VERSION}|" "${ALL_YML}"
    rm -f "${ALL_YML}.bak"
    echo "--> Set rke2_version: ${RKE2_VERSION} in inventory/group_vars/all.yml"
else
    CURRENT_VERSION="$(grep '^rke2_version:' "${ALL_YML}" | awk '{print $2}')"
    echo "--> RKE2 version: ${CURRENT_VERSION} (from inventory/group_vars/all.yml)"
    echo "    To change it: re-run with --rke2-version v1.x.x+rke2r1"
    echo "                  or edit inventory/group_vars/all.yml directly"
    echo "                  or pass it at runtime: make install RKE2_VERSION=v1.x.x+rke2r1"
fi

# ── Next steps ─────────────────────────────────────────────────────────────────
echo ""
echo "Setup complete. Next steps:"
echo ""
echo "  1. Edit inventory/hosts.yml            — add your server and agent IPs"
echo "  2. Edit inventory/group_vars/all.yml   — set rke2_token, cni, install_method"
echo "  3. make ping                           — verify SSH connectivity to all nodes"
echo "  4. make install                        — deploy the cluster"
echo ""
echo "Select a specific RKE2 version at runtime (overrides all.yml):"
echo "  make install  RKE2_VERSION=v1.30.2+rke2r1"
echo "  make upgrade  RKE2_VERSION=v1.31.0+rke2r1"
echo ""
echo "Other useful targets:"
echo "  make add-worker                        — Day-N: join nodes listed in [new_agents]"
echo "  make remove                            — uninstall RKE2 from all nodes"
echo "  make shell                             — interactive shell inside the container"
