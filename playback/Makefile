# =============================================================================
# Makefile -- forensic playback stack (Prometheus + Grafana + Perses)
#
# Drives docker-compose.yml via podman-compose. SNAPSHOT_DIR can be:
#   * the TSDB root (.../prometheus-snapshot/<TS>)
#   * prometheus-snapshot/, a quay-io-* dir, or the gather root
#     (resolved via resolve-snapshot-dir.sh)
#
#   make up SNAPSHOT_DIR=/abs/path/to/ocp1-prometheus-tsdb-gather-24hrs
#   make up SNAPSHOT_DIR=/abs/path/to/prometheus-snapshot/<TS>
#
# Auto-detect falls back to the newest must-gather drop under ../../demo-run.
# =============================================================================

SHELL        := /bin/bash
COMPOSE      ?= podman-compose
COMPOSE_FILE ?= docker-compose.yml
PROM_HOST_PORT ?= 9091
RESOLVE      := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))/resolve-snapshot-dir.sh)

DEMO_RUN ?= $(abspath $(dir $(lastword $(MAKEFILE_LIST)))/../../demo-run)
SNAP_PARENT_TMP := $(strip $(shell test -d "$(DEMO_RUN)" && find "$(DEMO_RUN)" -type d -name prometheus-snapshot 2>/dev/null | sort))
SNAP_PARENT     := $(lastword $(SNAP_PARENT_TMP))
SNAP_LATEST     := $(shell test -n "$(SNAP_PARENT)" && ls -td "$(SNAP_PARENT)"/*/ 2>/dev/null | head -1)

# SNAPSHOT_DIR: command-line / env value is the *input* (gather root or TS path).
# `override` is required: without it, `make up SNAPSHOT_DIR=/gather` keeps the
# CLI value and skips makefile resolution (GNU make CLI vars win otherwise).
SNAPSHOT_DIR ?= $(SNAP_LATEST)
override SNAPSHOT_DIR := $(SNAPSHOT_DIR:%/=%)
override SNAPSHOT_DIR := $(shell if [[ -n "$(SNAPSHOT_DIR)" ]]; then "$(RESOLVE)" "$(SNAPSHOT_DIR)" 2>/dev/null; fi)
export SNAPSHOT_DIR

# Effective data window — auto from sibling prometheus-metadata/time-window.json
# when present; override per snapshot if needed.
_META_WINDOW := $(abspath $(SNAPSHOT_DIR)/../../prometheus-metadata/time-window.json)
_WIN_START   := $(shell test -f "$(_META_WINDOW)" && python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["since"])' "$(_META_WINDOW)" 2>/dev/null)
_WIN_END     := $(shell test -f "$(_META_WINDOW)" && python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["until"])' "$(_META_WINDOW)" 2>/dev/null)
WINDOW_START ?= $(if $(_WIN_START),$(_WIN_START),2026-11-21T00:00:00Z)
WINDOW_END   ?= $(if $(_WIN_END),$(_WIN_END),2026-11-22T00:00:00Z)

.PHONY: help up down restart ps logs verify clean resolve

help: ## Show available targets
	@grep -E '^[a-zA-Z_-]+:.*## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*## "}; {printf "  \033[36m%-10s\033[0m %s\n", $$1, $$2}'

resolve: ## Resolve + validate SNAPSHOT_DIR (accepts gather root or TS path)
	@"$(RESOLVE)" "$(or $(PATH_IN),$(SNAPSHOT_DIR))"

pre: ## (internal) validate SNAPSHOT_DIR
	@test -n "$(SNAPSHOT_DIR)" || { echo "ERROR: SNAPSHOT_DIR is empty and auto-detect failed (no prometheus-snapshot found under $(DEMO_RUN))"; echo "       make up SNAPSHOT_DIR=/path/to/gather-or-.../prometheus-snapshot/<TS>"; exit 1; }
	@test -d "$(SNAPSHOT_DIR)" || { echo "ERROR: SNAPSHOT_DIR does not exist: $(SNAPSHOT_DIR)"; exit 1; }
	@test -d "$(SNAPSHOT_DIR)/wal" || { echo "ERROR: SNAPSHOT_DIR is not a TSDB root (missing wal/): $(SNAPSHOT_DIR)"; echo "       tip: SNAPSHOT_DIR=\$$($(RESOLVE) /path/to/gather)"; exit 1; }
	@test -n "$$(find "$(SNAPSHOT_DIR)" -mindepth 2 -maxdepth 2 -name meta.json | head -1)" || { echo "ERROR: no ULID blocks (*/meta.json) under $(SNAPSHOT_DIR)"; exit 1; }
	@"$(RESOLVE)" "$(SNAPSHOT_DIR)" >/dev/null

up: pre ## Create + start the stack (fg-prometheus, fg-grafana, fg-perses)
	PROM_HOST_PORT="$(PROM_HOST_PORT)" $(COMPOSE) -f $(COMPOSE_FILE) up -d
	@echo
	@echo "Prometheus: http://127.0.0.1:$(PROM_HOST_PORT)"
	@echo "  Head Stats on /tsdb-status will show 0 series when WAL was not gathered."
	@echo "  Query the block window instead, e.g.:"
	@echo "    curl -sG 'http://127.0.0.1:$(PROM_HOST_PORT)/api/v1/query' \\"
	@echo "      --data-urlencode 'query=up' --data-urlencode 'time=$(WINDOW_START)'"

down: pre ## Teardown the stack
	$(COMPOSE) -f $(COMPOSE_FILE) down

restart: pre ## Restart one service: make restart SERVICE=prometheus|grafana|perses
	@test -n "$(SERVICE)" || { echo "usage: make restart SERVICE=prometheus|grafana|perses"; exit 1; }
	$(COMPOSE) -f $(COMPOSE_FILE) restart $(SERVICE)

ps: ## Show stack containers
	@podman ps --format 'table {{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}' | { read -r h; echo "$$h"; grep -E '^fg-' || echo "  (no fg- containers running)"; }

logs: ## Tail logs: make logs SERVICE=prometheus|grafana|perses (default prometheus)
	podman logs -f --tail 100 fg-$(or $(SERVICE),prometheus)

verify: ## Health-check all services + query the block window
	@echo "== containers =="
	@podman ps --format '{{.Names}}: {{.Status}}' | grep '^fg-'
	@echo
	@echo "== prometheus (127.0.0.1:$(PROM_HOST_PORT)) =="
	@echo "  ready:        $$(curl -s 'http://127.0.0.1:$(PROM_HOST_PORT)/-/ready')"
	@curl -s 'http://127.0.0.1:$(PROM_HOST_PORT)/metrics' | grep -E '^prometheus_tsdb_blocks_loaded |^prometheus_tsdb_head_series |^prometheus_tsdb_lowest_timestamp |^prometheus_tsdb_storage_blocks_bytes ' | sed 's/^/  /'
	@echo "  query window: $(WINDOW_START) -> $(WINDOW_END)"
	@echo "  node_memory in window:"
	@curl -sG 'http://127.0.0.1:$(PROM_HOST_PORT)/api/v1/query_range' \
		--data-urlencode 'query=avg by (instance) (node_memory_MemAvailable_bytes)' \
		--data-urlencode "start=$(WINDOW_START)" \
		--data-urlencode "end=$(WINDOW_END)" \
		--data-urlencode 'step=30m' \
		| python3 -c 'import json,sys; r=json.load(sys.stdin)["data"]["result"]; [print("   ", x["metric"], "points:", len(x["values"]), "avg GiB:", round(sum(float(v) for _, v in x["values"])/len(x["values"])/1e9, 2)) for x in r] or print("    (no data in window)")'
	@echo "  series at mid-window:"
	@curl -sG 'http://127.0.0.1:$(PROM_HOST_PORT)/api/v1/query' \
		--data-urlencode 'query=count({__name__=~".+"})' \
		--data-urlencode "time=$(WINDOW_START)" \
		| python3 -c 'import json,sys; r=json.load(sys.stdin)["data"]["result"]; print("   ", r[0]["value"][1] if r else 0, "series")'
	@echo
	@echo "== grafana (127.0.0.1:3000, admin/admin) =="
	@curl -s 'http://127.0.0.1:3000/api/health' | sed 's/^/  /'
	@echo
	@echo "== perses (127.0.0.1:8080) =="
	@curl -s 'http://127.0.0.1:8080/api/v1/health' | sed 's/^/  /'
	@curl -s 'http://127.0.0.1:8080/api/v1/globaldatasources' | python3 -c 'import json,sys; [print("  global datasource:", d["metadata"]["name"]) for d in json.load(sys.stdin)]'

clean: down ## Teardown + remove container remnants if any
	@echo "done (use \`podman volume prune\` if you also want to drop anonymous volumes)"
