#!/usr/bin/env bash
# 回滚到上一个成功发布的版本（蓝绿）
#
# 用法: ./rollback.sh [导致回滚的失败版本标签]
#   例: ./rollback.sh 95dd92c644e2
#   失败版本会被记到 .last_failed_release，供事后排查；不传则跳过记录。
#
# 蓝绿让回滚变得很便宜：
#   上一版本的容器只是被 stop 了，镜像还在本地，
#   回滚 = start 旧容器 + 切流量，2~3 秒完成，不必重新拉镜像。
#
# 判定标准（关键设计）：
#   回滚后的验活用 verify.sh（容器级），不用 healthcheck.sh（外部 HTTP 探活）。
#   因为触发回滚的故障往往正好发生在"探针/网关"这一层（地址写错、端口不通、
#   nginx 配置错）。用同一个坏探针去验回滚，只会得出"回滚也失败"的错误结论。
#   切流量之后才用 healthcheck.sh 做最后一道外部确认。
#
# 重试策略：
#   第 1 次：容器还在就 start，不在就按镜像新建
#   第 2 次：--force-recreate 重建（应对"标签没变但进程僵死"这类隐性故障）
set -euo pipefail

APP_DIR="${APP_DIR:-/opt/enterprise-ai-agent}"
STATE_FILE="$APP_DIR/.current_release"
PREV_FILE="$STATE_FILE.prev"
SLOT_FILE="$APP_DIR/.active_slot"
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

PREV_TAG="$(cat "$PREV_FILE" 2>/dev/null | tr -d '[:space:]' || true)"
if [ -z "$PREV_TAG" ]; then
    log "回滚失败: 上一版本记录为空（$PREV_FILE）"
    exit 1
fi

# || true 见 deploy.sh 里的说明：pipefail + cat 失败会静默终止脚本
CURRENT_SLOT="$(cat "$SLOT_FILE" 2>/dev/null | tr -d '[:space:]' || true)"
CURRENT_TAG="$(cat "$STATE_FILE" 2>/dev/null | tr -d '[:space:]' || true)"

case "$CURRENT_SLOT" in
    blue) PREV_SLOT="green" ;;
    green) PREV_SLOT="blue" ;;
    *)
        log "回滚失败: .active_slot 内容异常（'${CURRENT_SLOT}'），无法确定回滚目标色"
        exit 1
        ;;
esac

log "========== 开始回滚（蓝绿）=========="
log "当前: ${CURRENT_SLOT} 色 / ${CURRENT_TAG:-<未知>}"
log "回滚到: ${PREV_SLOT} 色 / ${PREV_TAG}"
if [ -n "$FAILED_TAG" ]; then
    log "本次失败版本: $FAILED_TAG"
fi

export API_IMAGE
if [ "$PREV_SLOT" = "blue" ]; then
    export BLUE_TAG="$PREV_TAG"
    export GREEN_TAG="${CURRENT_TAG:-$PREV_TAG}"
else
    export GREEN_TAG="$PREV_TAG"
    export BLUE_TAG="${CURRENT_TAG:-$PREV_TAG}"
fi

# ---------- 1. 中间件 ----------
docker compose -f "$COMPOSE_FILE" up -d postgres redis 2>&1 | tee -a "$APP_DIR/deploy.log"

# ---------- 2/3. 拉起旧色 + 验活（失败重试一次强制重建）----------
attempt=0
ready=0
for attempt in 1 2; do
    if [ "$attempt" = "1" ]; then
        existing="$(docker compose -f "$COMPOSE_FILE" ps -a -q "api_${PREV_SLOT}" 2>/dev/null || true)"
        if [ -z "$existing" ]; then
            log "第 1 次尝试：${PREV_SLOT} 色容器不存在，按镜像 ${PREV_TAG} 新建"
            docker compose -f "$COMPOSE_FILE" up -d --no-deps "api_${PREV_SLOT}" 2>&1 | tee -a "$APP_DIR/deploy.log" || true
        else
            log "第 1 次尝试：start 已有的 ${PREV_SLOT} 色容器（秒级）"
            docker compose -f "$COMPOSE_FILE" start "api_${PREV_SLOT}" 2>&1 | tee -a "$APP_DIR/deploy.log" || true
        fi
    else
        log "第 2 次尝试：强制重建 ${PREV_SLOT} 色"
        docker compose -f "$COMPOSE_FILE" up -d --no-deps --force-recreate "api_${PREV_SLOT}" 2>&1 | tee -a "$APP_DIR/deploy.log" || true
    fi

    # 容器级验活：同时核对"真的是 $PREV_TAG"与"它确实健康"
    if ./scripts/verify.sh "$PREV_TAG" "$PREV_SLOT"; then
        ready=1
        break
    fi

    log "第 ${attempt} 次拉起后验活未通过"
done

if [ "$ready" -ne 1 ]; then
    log "回滚失败: 旧版本本身起不来，需要人工介入"
    log "排查建议: docker compose -f $COMPOSE_FILE ps -a; docker logs --tail 50 ai-agent-api-${PREV_SLOT}"
    log "注意: 流量仍停留在 ${CURRENT_SLOT} 色（${CURRENT_TAG:-未知}）"
    log "========== 回滚结束（失败）=========="
    exit 1
fi

# ---------- 4. 切流量 ----------
if ! ./scripts/switch_traffic.sh "$PREV_SLOT"; then
    log "回滚失败: 切流量失败，流量仍停留在 ${CURRENT_SLOT} 色"
    exit 1
fi

# ---------- 5. 外部探活 ----------
if ! ./scripts/healthcheck.sh; then
    log "回滚失败: 切流量后外部探活未通过，切回 ${CURRENT_SLOT} 色"
    ./scripts/switch_traffic.sh "$CURRENT_SLOT" || log "严重: 切回也失败，需要人工介入"
    exit 1
fi

# ---------- 6. 停掉出问题的那一色 ----------
if [ -n "$CURRENT_SLOT" ]; then
    log "停止 ${CURRENT_SLOT} 色（问题版本，容器保留便于事后排查）"
    docker compose -f "$COMPOSE_FILE" stop "api_${CURRENT_SLOT}" 2>&1 | tee -a "$APP_DIR/deploy.log" || true
fi

# ---------- 7. 写状态 ----------
echo "$PREV_SLOT" >"$SLOT_FILE"
echo "$PREV_TAG" >"$STATE_FILE"
if [ -n "$FAILED_TAG" ]; then
    echo "$FAILED_TAG" >"$FAILED_FILE"
    log "失败版本已记录: $FAILED_FILE"
fi
# 清空上一版本记录：否则它仍指向"当前版本本身"，
# 下次回滚会变成"用同一版本重建一次"却报成功——假成功比报错更危险。
rm -f "$PREV_FILE"
log "已清空 .current_release.prev（下次部署会重新写入）"
log "回滚成功，当前: ${PREV_SLOT} 色 / $PREV_TAG"
log "========== 回滚结束 =========="
