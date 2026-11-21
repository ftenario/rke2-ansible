# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Purpose

Ansible-based automation to install, upgrade, and manage RKE2 Kubernetes clusters. All Ansible execution runs inside a Docker container (no local Ansible install required). Supports:
- **CNI**: Canal (default) or Cilium — selected per inventory
- **Install method**: online (downloads from GitHub) or air-gap (uses pre-staged artifacts)
- **TLS**: TLS 1.3 only, enforced via `tls-min-version: VersionTLS13` in every server config
- **Day-N operations**: add worker nodes to a running cluster without reprovisioning

## Commands (via Makefile)

All operations are driven through `make`. Docker must be running on the host.

```bash
# Cluster lifecycle
make install        # Bootstrap full cluster (servers + agents)
make upgrade        # Rolling upgrade of RKE2 on all nodes (single version)
make sequential-upgrade FROM_VERSION=v1.33.12+rke2r1 RKE2_VERSION=v1.36.1+rke2r1  # Step through each minor version
make remove         # Uninstall RKE2 and clean up all nodes
make add-worker     # Day-N: join one or more new agent nodes

# Development helpers
make build          # Force-rebuild the Docker image from Dockerfile
make shell          # Drop into the Ansible container interactively
make lint           # Run ansible-lint against all playbooks
make check          # Dry-run (--check) the install playbook
make ping           # Test SSH connectivity to all inventory hosts

# Air-gap
make download-airgap          # Download core RKE2 artifacts into airgap-artifacts/
make download-airgap CNI=canal    # Also fetch Canal CNI image tarball
make download-airgap CNI=cilium   # Also fetch Cilium CNI image tarball

# Distribution
make dist           # Build + package into a self-contained tarball
make load           # Load image.tar into Docker (DIST_IMAGE_FILE=image.tar)
make push           # Tag and push image to a registry (set REGISTRY=...)
make pull           # Pull image from registry and re-tag locally
```

Operation targets (`install`, `upgrade`, etc.) use an internal `_image` prerequisite that builds the Docker image only if it is not already present locally. `make build` always forces a full rebuild.

The Docker image is always built for `linux/amd64` (controlled by `PLATFORM ?= linux/amd64`). This ensures the image runs correctly on Linux servers regardless of the build host architecture (e.g. Apple Silicon Mac).

All `make` targets pass through `EXTRA_VARS` and `LIMIT` to ansible-playbook:
```bash
make install EXTRA_VARS="cni=cilium"
make upgrade LIMIT="worker3"
```

### Selecting the RKE2 version

`RKE2_VERSION` overrides the value in `inventory/group_vars/all.yml` at runtime:
```bash
make install RKE2_VERSION=v1.30.2+rke2r1
make upgrade RKE2_VERSION=v1.31.0+rke2r1
```

If `RKE2_VERSION` is not set, the version in `group_vars/all.yml` is used.

### Sequential minor-version upgrade

RKE2 must not skip minor versions during an upgrade (e.g. v1.33 → v1.36 requires passing through v1.34 and v1.35). `make sequential-upgrade` automates this:

```bash
make sequential-upgrade FROM_VERSION=v1.33.12+rke2r1 RKE2_VERSION=v1.36.1+rke2r1
```

What it does:
1. Calls `scripts/upgrade-path.sh` which queries the GitHub releases API to find the highest patch release for each intermediate minor version (e.g. latest v1.34.x, latest v1.35.x).
2. Runs `make upgrade` once per step in order, ending with the target version.

`LIMIT` and `EXTRA_VARS` are forwarded to each upgrade step. The upgrade path is printed to stderr before execution so you can see the plan.

`FROM_VERSION` must be the version currently running on the cluster. `RKE2_VERSION` is the final target version.

## Distribution

### Self-contained tarball (no registry needed)

The distribution version is controlled by `RELEASE_VERSION` in the Makefile (default `v0.1`), independent of the RKE2 version. Increment it manually before each release.

On the build host:
```bash
make dist                            # → dist/rke2-ansible-v0.1.tar.gz
make dist RELEASE_VERSION=v0.2       # → dist/rke2-ansible-v0.2.tar.gz
```

The tarball bundles the Docker image (`image.tar`) + all playbooks and roles. **`inventory/hosts.yml` is intentionally excluded** — it is generated fresh on the target host so you edit it there.

On the target host:
```bash
tar xzf rke2-ansible-v0.1.tar.gz
cd rke2-ansible-v0.1

# Basic setup (uses RKE2 version already in group_vars/all.yml):
./setup.sh

# Or pin a specific RKE2 version during setup:
./setup.sh --rke2-version v1.31.0+rke2r1

# setup.sh will:
#  • Load image.tar into Docker (falls back to docker build if absent)
#  • Detect and fix architecture mismatch (e.g. arm64 image on amd64 host)
#  • Copy hosts.yml.example → hosts.yml if hosts.yml doesn't exist yet
#  • Patch rke2_version in group_vars/all.yml (if --rke2-version given)

# Then:
vi inventory/hosts.yml          # set your real IPs
make ping                       # verify SSH
make install                    # deploy
```

### Registry-based distribution

```bash
make push REGISTRY=registry.example.com/myorg   # push from build host
make pull REGISTRY=registry.example.com/myorg   # pull on target host
make install                                     # image present, no build needed
```

## Project Layout

```
rke2-ansible/
├── Makefile
├── Dockerfile              # Ansible + kubectl + helm inside Alpine/python
├── requirements.yml        # Ansible collections (community.general<12.0.0, ansible.posix)
├── ansible.cfg
├── setup.sh                # Bootstrap script for dist packages
├── scripts/
│   └── download-airgap.sh  # Fetch RKE2 artifacts for offline installation
├── airgap-artifacts/       # Created by download-airgap; gitignored; mounted at /ansible/ in Docker
├── inventory/
│   ├── hosts.yml           # Live inventory — edit here, not in version control
│   ├── hosts.yml.example   # Clean template bundled in dist packages
│   └── group_vars/
│       ├── all.yml         # rke2_version, cni, install_method, tls settings, etc.
│       ├── servers.yml     # rke2_type: server
│       └── agents.yml      # rke2_type: agent
├── playbooks/
│   ├── install.yml
│   ├── upgrade.yml
│   ├── remove.yml
│   └── add-worker.yml
└── roles/
    ├── rke2_common/        # prereqs, kernel params, swap-off, RKE2 binary install
    ├── rke2_server/        # server config, service start, kubeconfig, kubectl setup
    ├── rke2_agent/         # agent config, service start
    └── rke2_cni/           # Canal readiness check or Cilium HelmChartConfig + rollout wait
```

## Configuration

Edit `inventory/group_vars/all.yml` before running. Key variables:

| Variable | Values | Description |
|----------|--------|-------------|
| `rke2_version` | e.g. `v1.36.1+rke2r1` | RKE2 release to install |
| `cni` | `canal` \| `cilium` | CNI plugin |
| `install_method` | `online` \| `airgap` | Download vs. local artifacts |
| `airgap_path` | path on controller | Directory with RKE2 tar + images (airgap only) |
| `rke2_token` | string | Shared cluster bootstrap secret — change before deploying |
| `server_fixed_registration_address` | hostname/IP | LB or VIP in front of control-plane nodes (required for HA) |
| `tls_min_version` | `VersionTLS13` | Minimum TLS version enforced on the API server |
| `tls_cipher_suites` | list | TLS cipher suites written to server config |

### TLS hardening

All server nodes are configured with:
```yaml
tls-min-version: VersionTLS13
tls-cipher-suites: TLS_AES_128_GCM_SHA256,TLS_AES_256_GCM_SHA384,TLS_CHACHA20_POLY1305_SHA256
```

`tls_min_version` and `tls_cipher_suites` are defined in `roles/rke2_server/defaults/main.yml` and can be overridden in `group_vars/all.yml`. Note: Go's `crypto/tls` does not allow TLS 1.3 cipher suites to be restricted — all three are always negotiated automatically. The cipher list is explicit for documentation and compliance audit purposes.

### CNI selection

Canal is deployed automatically by RKE2 when `cni: canal`. Cilium sets `disable-kube-proxy: true` in the server config and applies a `HelmChartConfig` with `kubeProxyReplacement: true` and the correct `k8sServiceHost` **before** waiting for the DaemonSet rollout — this ordering is critical because kube-proxy is disabled and Cilium must know the API server address on first start.

**Switching CNI** (e.g. Canal → Cilium) requires cleaning up leftover CNI configs on all nodes first:
```bash
ansible all -i inventory/hosts.yml -b -m file \
  -a "path=/etc/cni/net.d/10-canal.conflist state=absent"
ansible servers -i inventory/hosts.yml -b -m systemd \
  -a "name=rke2-server state=restarted"
ansible agents -i inventory/hosts.yml -b -m systemd \
  -a "name=rke2-agent state=restarted"
```

### Air-gap installation

**Step 1 — Download artifacts** (on any internet-connected machine):
```bash
# Core images only
make download-airgap

# Core + CNI images
make download-airgap CNI=canal
make download-airgap CNI=cilium

# Pin a specific version
make download-airgap CNI=canal RKE2_VERSION=v1.36.1+rke2r1
```

The script (`scripts/download-airgap.sh`) fetches the following from GitHub releases, verifies SHA-256 checksums, and places them in `airgap-artifacts/`:
Artifacts are stored under a version-named subdirectory so multiple versions can coexist side-by-side (needed for sequential upgrades):
```
airgap-artifacts/
  v1.34.8+rke2r1/
    install.sh
    rke2.linux-amd64.tar.gz
    rke2-images-core.linux-amd64.tar.zst   # v1.28+ naming
    rke2-images-canal.linux-amd64.tar.zst  # if CNI=canal
    sha256sum-amd64.txt
  v1.35.5+rke2r1/
    ...
  v1.36.1+rke2r1/
    ...
```

The core image tarball name is probed automatically: `rke2-images-core.linux-amd64.tar.zst` (v1.28+) or `rke2-images.linux-amd64.tar.zst` (older).

Files already present are skipped (safe to re-run).

**Step 2 — Configure inventory**:
```yaml
# inventory/group_vars/all.yml
install_method: airgap
airgap_path: /ansible/airgap-artifacts   # /ansible maps to the project root inside Docker
cni: canal                                # must match the CNI images downloaded
```

**Step 3 — Transfer to the isolated network** (if needed):
```bash
# Copy the entire project dir (including airgap-artifacts/) to the air-gapped host
rsync -av --exclude dist/ . user@jump-host:~/rke2-ansible/
```

**Step 4 — Install**:
```bash
make install
```

## Architecture

**Playbook flow for `install.yml`:**
1. `rke2_common` on all hosts — swap off, kernel modules, sysctl, RKE2 binary install, `kubectl` symlink to `/usr/local/bin`
2. `rke2_server` on first server — write config (token, TLS, CNI, CIDRs), start `rke2-server`, fetch kubeconfig, copy to `~/.kube/config.yaml`, export `KUBECONFIG` via `/etc/profile.d/rke2-kubeconfig.sh`
3. `rke2_server` on remaining servers (serial: 1) — join HA control-plane nodes
4. `rke2_cni` on first server — apply CNI HelmChartConfig (Cilium) or wait for Canal DaemonSet
5. `rke2_agent` on `agents` group — install and join agents

**`add-worker.yml`** only runs `rke2_common` + `rke2_agent` on the `new_agents` group. The bootstrap token is shared via `rke2_token` in `group_vars/all.yml` — not re-read from the cluster.

**Upgrade flow (`upgrade.yml`)**:
- **Servers** (`serial: 1` — one at a time):
  1. Drain — delegated to the *second* server when upgrading the first server, so kubectl always runs from a live node. Skipped on single-node clusters.
  2. Stop `rke2-server`
  3. Install new RKE2 version (via `rke2_common` online or airgap tasks)
  4. Start `rke2-server`
  5. Wait for node Ready (also delegated away from the node being upgraded)
  6. Uncordon
- **Agents** (`serial: "25%"` — 25% at a time): same drain → stop → upgrade → start → wait Ready → uncordon sequence, kubectl always delegated to the first server.

**Node name in kubectl commands**: drain/uncordon/wait use `ansible_hostname` (the OS hostname), not `inventory_hostname` (the Ansible alias). RKE2 registers nodes under their OS hostname. If your inventory aliases differ from the actual hostnames (e.g. inventory alias `cp1` but hostname `ubuntu`), `ansible_hostname` is what matches `kubectl get nodes`.

## kubectl and kubeconfig on server nodes

After `make install`, on every **server** node:
- `kubectl` is available at `/usr/local/bin/kubectl` (symlinked from `/var/lib/rancher/rke2/bin/kubectl`)
- Kubeconfig is at `~/.kube/config.yaml` with the server address set to the reachable IP (not `127.0.0.1`)
- `KUBECONFIG` is exported system-wide via `/etc/profile.d/rke2-kubeconfig.sh` — takes effect on the next SSH login

For the current session before logout/login:
```bash
export KUBECONFIG=~/.kube/config.yaml
kubectl get nodes
```

## Known issues and gotchas

- **RKE2 service file path**: The installer places unit files at `/usr/local/lib/systemd/system/`, not `/etc/systemd/system/`. Both locations are valid; the roles reference the correct path.
- **Uninstall script name**: RKE2 uses one `rke2-uninstall.sh` for both servers and agents. `rke2-agent-uninstall.sh` is a k3s name and does not exist on RKE2 nodes. `remove.yml` looks for the script in `/usr/local/bin`, `/usr/bin` (RPM installs) and `/opt/rke2/bin`, and removes nodes in `agents`, `new_agents` and `servers`.
- **community.general**: Pinned to `<12.0.0` in `requirements.yml`. Version 12.0.0 removed the `yaml` callback plugin and left a tombstone that breaks `stdout_callback = yaml` even when using the built-in callback.
- **`curl | sh` silent failure**: `online.yml` uses `set -eo pipefail` with `executable: /bin/bash` to catch curl failures that would otherwise exit 0 through the pipe.
- **Architecture mismatch**: Always build with `make build` (uses `--platform linux/amd64`) before `make dist`. `setup.sh` detects and auto-corrects a mismatched image on the target host.
- **Air-gap image filename convention**: RKE2 uses `linux-amd64` (hyphen) in image tarballs, e.g. `rke2-images-core.linux-amd64.tar.zst`. The core image was also renamed from `rke2-images.linux-amd64.tar.zst` to `rke2-images-core.linux-amd64.tar.zst` in v1.28+. `download-airgap.sh` probes with a HEAD request and falls back automatically.
- **Kubernetes node name vs Ansible inventory alias**: `kubectl drain/uncordon` must use the OS hostname (`ansible_hostname`), not the Ansible inventory alias (`inventory_hostname`). RKE2 registers nodes under the machine's actual hostname. Using `inventory_hostname` causes `Error from server (NotFound): nodes "<alias>" not found` if the alias differs from the real hostname.

## Inventory

`inventory/hosts.yml` is excluded from `make dist` and from version control (`.gitignore`). Edit it on the target host after extracting the dist package. Use `inventory/hosts.yml.example` as the starting template.

`new_agents` group is used by `add-worker.yml` for Day-N node additions — add hosts there without touching the `agents` group.
