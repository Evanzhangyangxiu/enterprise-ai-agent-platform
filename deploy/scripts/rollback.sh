#!/usr/bin/env bash
# 回滚到上一个成功发布的版本
#
# 依赖 deploy.sh 维护的 .current_release.prev（上一版本）
set -euo pipefail

APP_DIR="${APP_DIR:-/opt/enterprise-ai-agent}"
STATE_FILE="$APP_DIR/.current_release"
PREV_FILE="$STATE_FILE.prev"
COMPOSE_FILE="${COMPOSE_FILE:-production/docker-compose.yml}"
API_IMAGE="${API_IMAGE:-enterprise-ai-agent-api}"

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" | tee -a "$APP_DIR/deploy.log"; }

cd "$APP_DIR" || { echo "目录不存在: $APP_DIR"; exit 1; }

if [ ! -f "$PREV_FILE" ]; then
    log "回滚失败: 找不到上一版本记录（$PREV_FILE）"
    exit 1
fi

PREV_TAG="$(cat "$PREV_FILE")"
log "========== 开始回滚 =========="
log "回滚到版本: $PREV_TAG"

export IMAGE_TAG="$PREV_TAG" API_IMAGE

if ! docker compose -f "$COMPOSE_FILE" up -d; then
    log "回滚失败: 容器启动异常"
    exit 1
fi

if ./scripts/healthcheck.sh; then
    echo "$PREV_TAG" > "$STATE_FILE"
    log "回滚成功，当前版本: $PREV_TAG"
    log "========== 回滚结束 =========="
    exit 0
else
    log "回滚后健康检查仍未通过，需要人工介入"
    exit 1
fi
