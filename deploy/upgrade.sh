#!/usr/bin/env bash
#
# LiteGate 安全升级：优雅停旧容器（stop_grace_period 排空在途请求）→
# 起新容器 → 健康检查，失败自动回滚到旧镜像。
#
# 用法：   ./deploy/upgrade.sh [NEW_TAG]          # 缺省取 rebar.config 的 release 版本
# 回滚：   ./deploy/upgrade.sh --rollback OLD_TAG  # 手动切回旧镜像
set -euo pipefail

COMPOSE_FILE="$(cd "$(dirname "$0")/.." && pwd)/docker-compose.yml"
HEALTH_PATH="/api/version"
DRAIN_WAIT=5    # 停旧容器后等端口释放的秒数
READY_WAIT=180  # 新容器启动后等健康检查的秒数（启动约 90–100s 才监听端口）

ENV_FILE="$(cd "$(dirname "$0")/.." && pwd)/.env"
# 宿主机端口与 docker-compose.yml 的 "${LITEGATE_HTTP_PORT:-4000}:4000" 一致：
# 与 compose 相同，shell 环境变量优先于仓库根 .env，都没有时 4000（容器内固定监听 4000）
SHELL_HTTP_PORT="${LITEGATE_HTTP_PORT:-}"
if [[ -f "$ENV_FILE" ]]; then
    # shellcheck source=/dev/null
    source "$ENV_FILE"
fi
# 也可写成 "地址:端口"（compose 的 "127.0.0.1:8080:4000" 写法），此时探测该地址（0.0.0.0 探 127.0.0.1）
HOST_BIND="${SHELL_HTTP_PORT:-${LITEGATE_HTTP_PORT:-4000}}"
HOST_PORT="${HOST_BIND##*:}"
PROBE_HOST=127.0.0.1
if [[ "$HOST_BIND" == *:* && "${HOST_BIND%:*}" != "0.0.0.0" ]]; then
    PROBE_HOST="${HOST_BIND%:*}"
fi
[[ "$HOST_PORT" =~ ^[0-9]+$ ]] || { printf '[upgrade] FATAL: invalid LITEGATE_HTTP_PORT: %s\n' "$HOST_BIND" >&2; exit 1; }

log() { printf '[upgrade] %s\n' "$*" >&2; }
die() { log "FATAL: $*"; exit 1; }

# rebar.config 里 {release, {litegate, "X.Y.Z"}, ...} 的版本号
release_version() {
    sed -n "s/.*{release, *{litegate, *\"\([^\"]*\)\"}.*/\1/p" "$(dirname "$COMPOSE_FILE")/rebar.config" | head -n1
}

current_tag() {
    docker inspect litegate --format '{{.Config.Image}}' 2>/dev/null | sed 's/^litegate://'
}

health_ok() {
    local port=$1
    curl -sf --max-time 3 "http://${PROBE_HOST}:${port}${HEALTH_PATH}" >/dev/null 2>&1
}

stop_service() {
    docker compose -f "$COMPOSE_FILE" stop litegate
}

start_service() {
    local tag=$1
    LITEGATE_IMAGE_TAG="$tag" docker compose -f "$COMPOSE_FILE" up -d litegate
}

wait_healthy() {
    local port=$1 wait=$2 label=$3
    for _ in $(seq 1 "$wait"); do
        health_ok "$port" && return 0
        sleep 1
    done
    log "$label did not become healthy in ${wait}s"
    return 1
}

do_rollback() {
    local tag=$1
    log "Rolling back to litegate:${tag} ..."
    stop_service
    sleep "$DRAIN_WAIT"
    start_service "$tag"
    wait_healthy "$HOST_PORT" "$READY_WAIT" "rollback (${tag})" || die "rollback failed too; manual intervention needed"
    log "Rollback to ${tag} OK"
}

# --- main ---
cd "$(dirname "$0")/.."

if [[ "${1:-}" = "--rollback" ]]; then
    [[ -n "${2:-}" ]] || die "usage: $0 --rollback OLD_TAG"
    do_rollback "$2"
    exit 0
fi

NEW_TAG="${1:-$(release_version)}"
[[ -n "$NEW_TAG" ]] || die "no NEW_TAG given and no release version found in rebar.config"
RUNNING=$(current_tag)
log "Currently running: litegate:${RUNNING:-none} on ${PROBE_HOST}:${HOST_PORT}"
log "Upgrading to:      litegate:${NEW_TAG}"

[[ "${RUNNING:-}" != "$NEW_TAG" ]] || { log "Already running ${NEW_TAG}, nothing to do."; exit 0; }

docker image inspect "litegate:${NEW_TAG}" >/dev/null 2>&1 \
    || die "image litegate:${NEW_TAG} not found; build it first (docker compose build)"

# ── Step 1: graceful stop of old container ───────────────────────────
log "Step 1/3: gracefully stopping litegate:${RUNNING} (stop_grace_period 60s drains in-flight requests) ..."
stop_service
sleep "$DRAIN_WAIT"

# ── Step 2: start new container ──────────────────────────────────────
log "Step 2/3: starting litegate:${NEW_TAG} on ${PROBE_HOST}:${HOST_PORT} ..."
start_service "$NEW_TAG"

if ! wait_healthy "$HOST_PORT" "$READY_WAIT" "new container"; then
    log "New container failed to become healthy; rolling back to ${RUNNING} ..."
    do_rollback "$RUNNING"
    die "upgrade failed; rolled back to ${RUNNING}"
fi

VERSION=$(curl -sf --max-time 3 "http://${PROBE_HOST}:${HOST_PORT}${HEALTH_PATH}" 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin).get("version","?"))' 2>/dev/null || echo '?')

# ── Step 3: done ─────────────────────────────────────────────────────
log "Step 3/3: upgrade complete. Running litegate:${NEW_TAG} (API reports version ${VERSION})."
log "Previous image litegate:${RUNNING} is still available for rollback: $0 --rollback ${RUNNING}"
