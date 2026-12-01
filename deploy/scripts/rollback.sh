#!/usr/bin/env bash
# 回滚到上一个成功发布的版本
#
# 用法: ./rollback.sh [导致回滚的失败版本标签]
#   例: ./rollback.sh 82148bb548da
#   失败版本会被记到 .last_failed_release，供事后排查；不传则跳过记录。
#
# 判定标准（关键设计）：
#   回滚后的验活用 verify.sh（容器级），不用 healthcheck.sh（外部 HTTP 探活）。
#   因为触发回滚的故障往往正好发生在"探针/网关"这一层（地址写错、端口不通、
#   nginx 配置错）。用同一个坏探针去验回滚，只会得出"回滚也失败"的错误结论。
#
# 重试策略：
#   第 1 次常规 up -d（版本变化时 compose 会自动重建容器）
#   第 2 次 --force-recreate（应对"标签没变但进程僵死"这类隐性故障）
set -euo pipefail

APP_DIR="${APP_DIR:-/opt/enterprise-ai-agent}"
STATE_FILE="$APP_DIR/.current_release"
PREV_FILE="$STATE_FILE.prev"
FAILED_FILE="$APP_DIR/.last_failed_release"
COMPOSE_FILE="${COMPOSE_FILE:-production/docker-compose.yml}"
API_IMAGE="${API_IMAGE:-enterprise-ai-agent-api}"
FAILED_TAG="${1:-}"

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" | tee -a "$APP_DIR/deploy.log"; }

cd "$APP_DIR" || { echo "目录不存在: $APP_DIR"; exit 1; }

if [ ! -f "$PREV_FILE" ]; then
    log "回滚失败: 找不到上一版本记录（$PREV_FILE）"
    exit 1
fi

PREV_TAG="$(cat "$PREV_FILE" | tr -d '[:space:]')"
if [ -z "$PREV_TAG" ]; then
    log "回滚失败: 上一版本记录为空（$PREV_FILE）"
    exit 1
fi

log "========== 开始回滚 =========="
log "回滚到版本: $PREV_TAG"
if [ -n "$FAILED_TAG" ]; then
    log "本次失败版本: $FAILED_TAG"
fi

export IMAGE_TAG="$PREV_TAG" API_IMAGE

attempt=0
for attempt in 1 2; do
    if [ "$attempt" = "1" ]; then
        force_flag=""
        log "第 1 次尝试：常规重建（up -d）"
    else
        force_flag="--force-recreate"
        log "第 2 次尝试：强制重建（up -d --force-recreate）"
    fi

    if ! docker compose -f "$COMPOSE_FILE" up -d ${force_flag}; then
        log "第 ${attempt} 次回滚：容器启动异常"
        continue
    fi

    # 容器级验活：同时核对"真的回到 $PREV_TAG"与"回到的版本确实健康"
    if ./scripts/verify.sh "$PREV_TAG"; then
        echo "$PREV_TAG" > "$STATE_FILE"
        if [ -n "$FAILED_TAG" ]; then
            echo "$FAILED_TAG" > "$FAILED_FILE"
            log "失败版本已记录: $FAILED_FILE"
        fi
        # 清空上一版本记录：否则它仍指向"当前版本本身"，
        # 下次回滚会变成"用同一版本重建一次"却报成功——假成功比报错更危险。
        rm -f "$PREV_FILE"
        log "已清空 .current_release.prev（下次部署会重新写入）"
        log "回滚成功，当前版本: $PREV_TAG"
        log "========== 回滚结束 =========="
        exit 0
    fi

    log "第 ${attempt} 次回滚后验活未通过"
done

log "回滚后验活仍未通过，需要人工介入"
log "排查建议: docker compose -f $COMPOSE_FILE ps; docker logs --tail 50 ai-agent-api"
log "========== 回滚结束（失败）=========="
exit 1
