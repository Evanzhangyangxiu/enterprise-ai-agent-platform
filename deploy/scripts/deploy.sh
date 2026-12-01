#!/usr/bin/env bash
# 部署主流程：记录版本 → 拉镜像 → 启动 → 健康检查 → 失败自动回滚
#
# 用法: ./deploy.sh <镜像标签>
#   例: ./deploy.sh 20261201-001
set -euo pipefail

APP_DIR="${APP_DIR:-/opt/enterprise-ai-agent}"
IMAGE_TAG="${1:-latest}"
STATE_FILE="$APP_DIR/.current_release"
PREV_FILE="$STATE_FILE.prev"
# 生产编排文件位于 production/ 子目录
COMPOSE_FILE="${COMPOSE_FILE:-production/docker-compose.yml}"
# 镜像地址：本机构建时是本地名字，CI 部署时是 ghcr.io/owner/repo
API_IMAGE="${API_IMAGE:-enterprise-ai-agent-api}"

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" | tee -a "$APP_DIR/deploy.log"; }

cd "$APP_DIR" || { echo "目录不存在: $APP_DIR"; exit 1; }

log "========== 开始部署 =========="
log "镜像地址: $API_IMAGE"
log "目标版本: $IMAGE_TAG"

# 1. 把当前版本保存为"上一版本"，供回滚使用
if [ -f "$STATE_FILE" ]; then
    current="$(cat "$STATE_FILE")"
    echo "$current" > "$PREV_FILE"
    log "上一版本已记录: $current"
else
    log "首次部署，无历史版本"
fi

export IMAGE_TAG API_IMAGE

# 2. 拉取新镜像（把 pull 的原始输出也写进日志，便于排查认证/网络问题）
log "拉取镜像: $API_IMAGE:$IMAGE_TAG"
if ! docker compose -f "$COMPOSE_FILE" pull api 2>&1 | tee -a "$APP_DIR/deploy.log"; then
    log "错误: 镜像拉取失败"
    ./scripts/rollback.sh || true
    exit 1
fi

# 3. 启动/更新容器
log "启动容器..."
if ! docker compose -f "$COMPOSE_FILE" up -d; then
    log "错误: 容器启动失败"
    ./scripts/rollback.sh || true
    exit 1
fi

# 4. 健康检查（不通过就回滚）
log "执行健康检查..."
if ! ./scripts/healthcheck.sh; then
    log "错误: 健康检查未通过，触发自动回滚"
    ./scripts/rollback.sh || true
    exit 1
fi

# 5. 只在成功后才更新"当前版本"
echo "$IMAGE_TAG" > "$STATE_FILE"
log "部署成功: $IMAGE_TAG"
log "========== 部署结束 =========="
