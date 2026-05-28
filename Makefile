DOCKER_IMAGE    := rke2-ansible
DOCKER_TAG      := latest
INVENTORY       := inventory/hosts.yml
SSH_KEY         ?= $(HOME)/.ssh/id_rsa
EXTRA_VARS      ?=
LIMIT           ?=
RKE2_VERSION    ?=
FROM_VERSION    ?=
REGISTRY        ?= docker.io/yourorg
RELEASE_VERSION ?= v0.1
DIST_DIR        := dist
DIST_NAME       := rke2-ansible-$(RELEASE_VERSION)
DIST_IMAGE_FILE ?= image.tar
# Target platform for the Docker image.
# Always linux/amd64 so the image runs on Linux servers regardless of build host.
# Override only if your cluster nodes use a different arch (e.g. linux/arm64).
PLATFORM        ?= linux/amd64
CNI             ?=
AIRGAP_DIR      := $(CURDIR)/airgap-artifacts

_EV   := $(if $(EXTRA_VARS),-e "$(EXTRA_VARS)")
_LIM  := $(if $(LIMIT),--limit "$(LIMIT)")
_VER  := $(if $(RKE2_VERSION),-e "rke2_version=$(RKE2_VERSION)")

DOCKER_RUN := docker run --rm \
    --platform $(PLATFORM) \
    -v "$(CURDIR):/ansible" \
    -v "$(SSH_KEY):/root/.ssh/id_rsa:ro" \
    -v "$(HOME)/.ssh/known_hosts:/root/.ssh/known_hosts:ro" \
    -e ANSIBLE_FORCE_COLOR=true \
    $(DOCKER_IMAGE):$(DOCKER_TAG)

.PHONY: build _image install upgrade sequential-upgrade remove add-worker \
        shell lint check ping \
        dist load push pull \
        download-airgap

## Always rebuild the image from Dockerfile (targets PLATFORM, default linux/amd64)
build:
	docker build --platform $(PLATFORM) -t $(DOCKER_IMAGE):$(DOCKER_TAG) .

## Internal: build only when image is absent (used by operation targets)
_image:
	@docker image inspect $(DOCKER_IMAGE):$(DOCKER_TAG) >/dev/null 2>&1 || \
	    $(MAKE) build

## ── Cluster operations ───────────────────────────────────────────────────────
## RKE2_VERSION overrides the version set in inventory/group_vars/all.yml:
##   make install RKE2_VERSION=v1.31.0+rke2r1

install: _image
	$(DOCKER_RUN) playbooks/install.yml -i $(INVENTORY) $(_VER) $(_EV)

upgrade: _image
	$(DOCKER_RUN) playbooks/upgrade.yml -i $(INVENTORY) $(_VER) $(_EV) $(_LIM)

## Sequential minor-version upgrade — steps through each intermediate minor release,
## using the highest available patch for each intermediate version.
##   make sequential-upgrade FROM_VERSION=v1.33.12+rke2r1 RKE2_VERSION=v1.36.1+rke2r1
sequential-upgrade: _image
	@[ -n "$(FROM_VERSION)" ] || { echo "ERROR: FROM_VERSION is required (current cluster version)"; exit 1; }
	@[ -n "$(RKE2_VERSION)" ] || { echo "ERROR: RKE2_VERSION is required (target version)"; exit 1; }
	@scripts/upgrade-path.sh --from "$(FROM_VERSION)" --to "$(RKE2_VERSION)" | \
	    while IFS= read -r _ver; do \
	        echo ""; \
	        echo "==> Upgrading to $${_ver} ..."; \
	        $(MAKE) upgrade RKE2_VERSION="$${_ver}" LIMIT="$(LIMIT)" EXTRA_VARS="$(EXTRA_VARS)"; \
	    done

remove: _image
	$(DOCKER_RUN) playbooks/remove.yml -i $(INVENTORY) $(_EV)

add-worker: _image
	$(DOCKER_RUN) playbooks/add-worker.yml -i $(INVENTORY) $(_VER) $(_EV)

## ── Development helpers ──────────────────────────────────────────────────────

shell: _image
	docker run --rm -it \
	    --platform $(PLATFORM) \
	    -v "$(CURDIR):/ansible" \
	    -v "$(SSH_KEY):/root/.ssh/id_rsa:ro" \
	    -v "$(HOME)/.ssh/known_hosts:/root/.ssh/known_hosts:ro" \
	    --entrypoint bash \
	    $(DOCKER_IMAGE):$(DOCKER_TAG)

lint: _image
	docker run --rm \
	    --platform $(PLATFORM) \
	    -v "$(CURDIR):/ansible" \
	    --entrypoint ansible-lint \
	    $(DOCKER_IMAGE):$(DOCKER_TAG) playbooks/

check: _image
	$(DOCKER_RUN) playbooks/install.yml -i $(INVENTORY) --check $(_VER) $(_EV)

ping: _image
	docker run --rm \
	    --platform $(PLATFORM) \
	    -v "$(CURDIR):/ansible" \
	    -v "$(SSH_KEY):/root/.ssh/id_rsa:ro" \
	    -v "$(HOME)/.ssh/known_hosts:/root/.ssh/known_hosts:ro" \
	    --entrypoint ansible \
	    $(DOCKER_IMAGE):$(DOCKER_TAG) all -i $(INVENTORY) -m ping

## ── Distribution ─────────────────────────────────────────────────────────────

## Build and package into a self-contained tarball.
## inventory/hosts.yml is intentionally excluded — edit it on the target host.
dist: build
	@mkdir -p $(DIST_DIR)/$(DIST_NAME)/inventory/group_vars
	@echo "==> Saving Docker image (may take a moment)..."
	docker save $(DOCKER_IMAGE):$(DOCKER_TAG) -o $(DIST_DIR)/$(DIST_NAME)/image.tar
	@echo "==> Staging project files..."
	@cp Makefile Dockerfile requirements.yml ansible.cfg setup.sh \
	    $(DIST_DIR)/$(DIST_NAME)/
	@cp -r playbooks roles scripts $(DIST_DIR)/$(DIST_NAME)/
	@cp inventory/hosts.yml.example \
	    $(DIST_DIR)/$(DIST_NAME)/inventory/
	@cp inventory/group_vars/all.yml \
	    inventory/group_vars/servers.yml \
	    inventory/group_vars/agents.yml \
	    $(DIST_DIR)/$(DIST_NAME)/inventory/group_vars/
	@echo "==> Packing $(DIST_DIR)/$(DIST_NAME).tar.gz"
	tar czf $(DIST_DIR)/$(DIST_NAME).tar.gz -C $(DIST_DIR) $(DIST_NAME)
	@rm -rf $(DIST_DIR)/$(DIST_NAME)
	@echo "Done → $(DIST_DIR)/$(DIST_NAME).tar.gz"

## ── Air-gap ──────────────────────────────────────────────────────────────────

## Download RKE2 artifacts into airgap-artifacts/ for offline installation.
## Set CNI=canal or CNI=cilium to also fetch CNI-specific image tarballs.
## RKE2_VERSION is read from group_vars/all.yml when not set on the command line.
##
##   make download-airgap                        # core images only
##   make download-airgap CNI=canal              # core + Canal images
##   make download-airgap CNI=cilium RKE2_VERSION=v1.36.1+rke2r1
download-airgap:
	@scripts/download-airgap.sh \
	    $(if $(RKE2_VERSION),--version "$(RKE2_VERSION)") \
	    $(if $(CNI),--cni "$(CNI)") \
	    --output "$(AIRGAP_DIR)"

## ── Distribution ─────────────────────────────────────────────────────────────

## Load a saved image into Docker  (DIST_IMAGE_FILE=image.tar by default)
load:
	docker load -i $(DIST_IMAGE_FILE)

## Push image to a registry  (set REGISTRY=registry.example.com/myorg)
push: build
	docker tag $(DOCKER_IMAGE):$(DOCKER_TAG) $(REGISTRY)/$(DOCKER_IMAGE):$(DOCKER_TAG)
	docker push $(REGISTRY)/$(DOCKER_IMAGE):$(DOCKER_TAG)

## Pull image from a registry and re-tag it locally
pull:
	docker pull $(REGISTRY)/$(DOCKER_IMAGE):$(DOCKER_TAG)
	docker tag $(REGISTRY)/$(DOCKER_IMAGE):$(DOCKER_TAG) $(DOCKER_IMAGE):$(DOCKER_TAG)
