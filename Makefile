# ThinkParse — single entry point for local development and CI/CD.
# Every command the pipeline runs lives here; .github/workflows/ci.yml only
# calls these targets. Run `make help` to see everything.

SHELL := /bin/sh
.DEFAULT_GOAL := help
.PHONY: help install install-mcp lint lint-mcp lint-fix test test-mcp \
        test-mcp-integration ci docker-build-control docker-build-mcp \
        docker-build-mineru-cpu docker-build-mineru-gpu env compose-up compose-up-pull \
        compose-up-offline compose-down compose-logs compose-ps clean \
        offline-bundle offline-clean

PYTHON := $(if $(wildcard .venv/bin/python),.venv/bin/python,python3)
UV ?= uv
export PYTHONPATH := .

# Compose resolves .env from the compose file's directory (docker/), not the
# repo root, so --env-file points it back at the root .env explicitly.
# ENGINE overrides COMPOSE_PROFILES from .env:
#   cpu | gpu | gpu,gpu1 | "" (external MinerU, set MINERU_BASE_URLS in .env)
ENGINE ?= gpu
COMPOSE = COMPOSE_PROFILES=$(ENGINE) docker compose --env-file .env -f docker/docker-compose.yml

# Image tags mirror docker/docker-compose.yml.
CONTROL_IMAGE ?= thinkparse-control:2.0
MCP_IMAGE ?= thinkparse-mcp:0.1.0
MINERU_VERSION ?= 4.0.10
MINERU_GPU_TIER ?= standard
POSTGRES_IMAGE ?= postgres:16
# Target platform for docker-build-* and offline bundles. Empty = the host's
# own architecture. Set it when the bundle runs on another architecture than
# the build machine, e.g. built on an Apple Silicon Mac for a Linux x86_64 host:
#   make offline-bundle DOCKER_PLATFORM=linux/amd64
DOCKER_PLATFORM ?=
DOCKER_BUILD_FLAGS := $(if $(DOCKER_PLATFORM),--platform $(DOCKER_PLATFORM),)

# Build sources: the same keys docker-compose.yml reads from .env, so
# `make docker-build-*` / `offline-bundle` and `compose up --build` resolve
# to one mirror. .env is compose syntax, not make syntax, so read single keys
# with sed instead of `include`. Command line / environment wins over .env.
ENV_FILE ?= .env
env_lookup = $(shell sed -n 's/^$(1)=//p' $(ENV_FILE) 2>/dev/null | tail -n 1)
PIP_INDEX_URL ?= $(or $(call env_lookup,PIP_INDEX_URL),https://pypi.org/simple)
CONTROL_BASE_IMAGE ?= $(or $(call env_lookup,CONTROL_BASE_IMAGE),python:3.12-slim)
MINERU_CPU_BASE_IMAGE ?= $(or $(call env_lookup,MINERU_CPU_BASE_IMAGE),python:3.12-slim)
MINERU_GPU_BASE_IMAGE ?= $(or $(call env_lookup,MINERU_GPU_BASE_IMAGE),vllm/vllm-openai:v0.21.0)
MINERU_DOWNLOAD_SOURCE ?= $(or $(call env_lookup,MINERU_DOWNLOAD_SOURCE),modelscope)
# MCP image sources (mcp/Dockerfile ARGs). PIP_INDEX_URL only installs uv itself;
# the uv.lock pins the wheels to its own mirror.
MCP_BUILD_BASE_IMAGE ?= $(or $(call env_lookup,MCP_BUILD_BASE_IMAGE),python:3.12-slim)
MCP_RUNTIME_BASE_IMAGE ?= $(or $(call env_lookup,MCP_RUNTIME_BASE_IMAGE),python:3.12-slim)
MCP_PIP_INDEX_URL ?= $(or $(call env_lookup,MCP_PIP_INDEX_URL),https://pypi.org/simple)

##@ Setup
install: ## Create .venv and install control-plane dev dependencies
	@test -x .venv/bin/python || python3 -m venv .venv
	.venv/bin/python -m pip install --upgrade pip
	.venv/bin/python -m pip install -r control/requirements-dev.txt

install-mcp: ## Install the thinkparse-mcp project into mcp/.venv
	$(UV) --directory mcp sync

##@ Quality
lint: ## Ruff-check the control plane and its tests
	$(PYTHON) -m ruff check control tests

lint-mcp: ## Ruff-check the MCP server sources and tests
	$(UV) --directory mcp run ruff check src tests

lint-fix: ## Auto-fix lint findings (both projects)
	$(PYTHON) -m ruff check --fix control tests
	$(UV) --directory mcp run ruff check --fix src tests

##@ Tests
test: ## Run the control-plane unittest suite (tests/test_*.py)
	$(PYTHON) -m unittest discover -s tests -p 'test_*.py'

test-mcp: ## Run the MCP server unit tests (integration tests skipped)
	$(UV) --directory mcp run pytest

test-mcp-integration: ## Run MCP integration tests against the stub gateway
	MCP_IT=1 $(UV) --directory mcp run pytest tests/integration

ci: lint test lint-mcp test-mcp ## Full local CI gate: lint and test everything

##@ Docker images
docker-build-control: ## Build the gateway/reconciler image
	docker build $(DOCKER_BUILD_FLAGS) -f control/Dockerfile \
		--build-arg CONTROL_BASE_IMAGE=$(CONTROL_BASE_IMAGE) \
		--build-arg PIP_INDEX_URL=$(PIP_INDEX_URL) \
		-t $(CONTROL_IMAGE) .

docker-build-mcp: ## Build the MCP server image
	docker build $(DOCKER_BUILD_FLAGS) \
		--build-arg BUILD_BASE=$(MCP_BUILD_BASE_IMAGE) \
		--build-arg RUNTIME_BASE=$(MCP_RUNTIME_BASE_IMAGE) \
		--build-arg PIP_INDEX_URL=$(MCP_PIP_INDEX_URL) \
		-t $(MCP_IMAGE) mcp

docker-build-mineru-cpu: ## Build the MinerU CPU image
	docker build $(DOCKER_BUILD_FLAGS) -f docker/mineru-cpu.Dockerfile \
		--build-arg MINERU_VERSION=$(MINERU_VERSION) \
		--build-arg MINERU_DOWNLOAD_SOURCE=$(MINERU_DOWNLOAD_SOURCE) \
		--build-arg CPU_BASE_IMAGE=$(MINERU_CPU_BASE_IMAGE) \
		--build-arg PIP_INDEX_URL=$(PIP_INDEX_URL) \
		-t thinkparse-mineru:$(MINERU_VERSION)-cpu docker

docker-build-mineru-gpu: ## Build the MinerU GPU image (MINERU_GPU_TIER=standard|basic)
	docker build $(DOCKER_BUILD_FLAGS) -f docker/mineru.Dockerfile \
		--build-arg MINERU_VERSION=$(MINERU_VERSION) \
		--build-arg MINERU_GPU_TIER=$(MINERU_GPU_TIER) \
		--build-arg MINERU_DOWNLOAD_SOURCE=$(MINERU_DOWNLOAD_SOURCE) \
		--build-arg VLLM_BASE_IMAGE=$(MINERU_GPU_BASE_IMAGE) \
		--build-arg PIP_INDEX_URL=$(PIP_INDEX_URL) \
		-t thinkparse-mineru:$(MINERU_VERSION)-gpu-$(MINERU_GPU_TIER) docker

##@ Local stack (docker compose)
env: ## Create .env from .env.example if missing
	@test -f .env || { cp .env.example .env; \
		echo "Created .env from .env.example — set POSTGRES_PASSWORD before exposing the host."; }

compose-up: env ## Build and start the stack (make compose-up ENGINE=cpu)
	$(COMPOSE) up -d --build

compose-up-offline: env ## Start from preloaded images, no build or pull (offline bundle)
	$(COMPOSE) up -d --no-build --pull never

compose-up-pull: env ## Pull prebuilt images (IMAGE_PREFIX in .env, e.g. the CNB registry) and start
	$(COMPOSE) pull
	$(COMPOSE) up -d --no-build

compose-down: ## Stop the stack (volumes are kept)
	$(COMPOSE) down

compose-logs: ## Follow stack logs
	$(COMPOSE) logs -f

compose-ps: ## Show stack status
	$(COMPOSE) ps

##@ Offline delivery
# Version label for offline bundles: git describe, or "dev" outside git.
OFFLINE_VERSION ?= $(shell git describe --tags --always --dirty 2>/dev/null || echo dev)

offline-bundle: ## Build images for ENGINE and pack dist/thinkparse-offline-<ver>-<engine>.tar.gz
	ENGINE=$(ENGINE) MINERU_VERSION=$(MINERU_VERSION) MINERU_GPU_TIER=$(MINERU_GPU_TIER) \
	CONTROL_IMAGE=$(CONTROL_IMAGE) MCP_IMAGE=$(MCP_IMAGE) POSTGRES_IMAGE=$(POSTGRES_IMAGE) \
	DOCKER_PLATFORM=$(DOCKER_PLATFORM) \
	sh docker/offline/bundle.sh --version $(OFFLINE_VERSION) $(OFFLINE_FLAGS)

offline-clean: ## Remove dist/
	rm -rf dist

##@ Maintenance
clean: ## Remove caches (keeps .venv directories)
	find . -path ./.venv -prune -o -path ./mcp/.venv -prune -o \
		-name '__pycache__' -type d -prune -exec rm -rf {} +
	rm -rf .pytest_cache mcp/.pytest_cache .ruff_cache mcp/.ruff_cache

help: ## Show this help
	@awk 'BEGIN {FS = ":.*##"} \
		/^##@/ {printf "\n\033[1m%s\033[0m\n", substr($$0, 5)} \
		/^[a-zA-Z_-]+:.*##/ {printf "  \033[36m%-22s\033[0m %s\n", $$1, $$2}' $(MAKEFILE_LIST)
