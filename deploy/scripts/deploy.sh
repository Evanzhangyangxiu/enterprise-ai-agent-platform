#!/usr/bin/env bash
# 部署主流程（蓝绿）：起新色 → 验活 → 切流量 → 停旧色
#
# 用法: ./deploy.sh <镜像标签>
#   例: ./deploy.sh f77b122ccbe7
#
# 与"就地重建"的本质差别：
#   就地重建是"先拆后建"，拆完到建好之间对外是真空期（实测 84s+）。
#   蓝绿是"先建后切"，新版本在后台起好、验活通过之后才切流量，
#   切流量只是改 nginx 的 upstream 并 reload，毫秒级且不断连接。
#
# 失败时会怎样（这是蓝绿最大的好处）：
#   任何一步失败，流量都还没切走，旧版本全程在对外服务。
#   所以"新版本挂掉"根本不需要回滚动作——停掉半成品就行。
set -euo pipefail

APP_DIR="${APP_DIR:-/opt/enterprise-ai-agent}"
IMAGE_TAG="${1:-latest}"
STATE_FILE="$APP_DIR/.current_release"
PREV_FILE="$STATE_FILE.prev"
SLOT_FILE="$APP_DIR/.active_slot"
COMPOSE_FILE="${COMPOSE_FILE:-production/docker-compose.yml}"
API_IMAGE="${API_IMAGE:-enterprise-ai-agent-api}"
UPSTREAM_FILE="$APP_DIR/production/active_upstream.conf"

# 切流后的观察期（秒）。0 = 跳过。
# 为什么要等：探活只能证明"此刻能通"，证明不了"待得住"。
OBSERVE_SECONDS="${OBSERVE_SECONDS:-20}"
# 外部探活地址（healthcheck.sh 用；容器内自检不走这里）
HEALTHCHECK_URL="${HEALTHCHECK_URL:-http://127.0.0.1:8080/api/v1/docker-deploy/health}"

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" | tee -a "$APP_DIR/deploy.log"; }

# 切流之后才发现问题：把流量切回旧色、停掉新色。
# 只有"新版本已经接过流量"时才需要它；验活阶段就挂掉的情况直接停新色即可。
revert_traffic_and_exit() {
    local reason="$1"
    log "错误: $reason"
    if [ -n "$ACTIVE_SLOT" ]; then
        if ./scripts/switch_traffic.sh "$ACTIVE_SLOT"; then
            log "已切回 ${ACTIVE_SLOT} 色，对外服务已恢复"
        else
            log "严重: 切回失败，需要人工介入"
        fi
    else
        log "严重: 首次迁移且没有旧色可切回，需要人工介入"
        log "  旧单容器可能还在，可把 $UPSTREAM_FILE 指回 ai-agent-api:8000 后 reload"
    fi
    docker compose -f "$COMPOSE_FILE" stop "api_${TARGET_SLOT}" >/dev/null 2>&1 || true
    log "========== 部署结束（失败，已切回）=========="
    exit 1
}

cd "$APP_DIR" || { echo "目录不存在: $APP_DIR"; exit 1; }

log "========== 开始部署（蓝绿）=========="
log "镜像地址: $API_IMAGE"
log "目标版本: $IMAGE_TAG"

# ---------- 0. 确定当前活跃色与本次目标色 ----------
# 注意 || true：set -o pipefail 下 cat 找不到文件会返回 1，让整个管道失败，
# 赋值语句跟着失败，set -e 直接终止脚本——而且一句报错都不给，极难排查。
# 首次部署时 .active_slot 本来就不存在，必须容错。
ACTIVE_SLOT="$(cat "$SLOT_FILE" 2>/dev/null | tr -d '[:space:]' || true)"
case "$ACTIVE_SLOT" in
    blue) TARGET_SLOT="green" ;;
    green) TARGET_SLOT="blue" ;;
    *)
        # 首次从"单容器就地部署"迁移到蓝绿：没有历史活跃色
        ACTIVE_SLOT=""
        TARGET_SLOT="blue"
        log "未找到 .active_slot：按首次蓝绿部署处理（目标 blue，成功后清理旧的单容器）"
        ;;
esac
log "活跃色: ${ACTIVE_SLOT:-<无，单容器旧架构>} → 本次部署到: ${TARGET_SLOT}"

# ---------- 1. 记录上一版本，供回滚使用 ----------
PREVIOUS_TAG=""
if [ -f "$STATE_FILE" ]; then
    PREVIOUS_TAG="$(cat "$STATE_FILE" 2>/dev/null | tr -d '[:space:]' || true)"
    if [ -n "$PREVIOUS_TAG" ]; then
        echo "$PREVIOUS_TAG" >"$PREV_FILE"
        log "上一版本已记录: $PREVIOUS_TAG"
    fi
else
    log "首次部署，无历史版本"
fi

# ---------- 2. 保证流量开关文件存在 ----------
# nginx 把宿主机这个文件以单文件方式挂进去。若宿主机上不存在，
# Docker 会创建一个同名**目录**，nginx 直接起不来。
mkdir -p "$(dirname "$UPSTREAM_FILE")"
if [ ! -f "$UPSTREAM_FILE" ]; then
    cat >"$UPSTREAM_FILE" <<EOF
upstream active_api {
    server ai-agent-api-${ACTIVE_SLOT:-$TARGET_SLOT}:8000;
}
EOF
    log "已初始化 active_upstream.conf（指向 ${ACTIVE_SLOT:-$TARGET_SLOT}）"
fi

# ---------- 3. 组织两色的镜像标签 ----------
export API_IMAGE
if [ "$TARGET_SLOT" = "blue" ]; then
    export BLUE_TAG="$IMAGE_TAG"
    export GREEN_TAG="${PREVIOUS_TAG:-$IMAGE_TAG}"
else
    export GREEN_TAG="$IMAGE_TAG"
    export BLUE_TAG="${PREVIOUS_TAG:-$IMAGE_TAG}"
fi

# ---------- 4. 中间件 ----------
log "确保中间件运行..."
docker compose -f "$COMPOSE_FILE" up -d postgres redis 2>&1 | tee -a "$APP_DIR/deploy.log"

# ---------- 4.5 数据库安全边界检查（只警告，不阻断）----------
# 蓝绿要求新旧两版代码共用一个库，这是硬约束，不是建议。
./scripts/preflight-db.sh || true

# ---------- 5. 拉新镜像 ----------
# 失败时容器完全没被动过，运行态不受影响，不回滚（回滚只会白转一圈）
log "拉取镜像: $API_IMAGE:$IMAGE_TAG"
# --quiet 同理：pull 的逐层进度会往 deploy.log 里灌几百行噪音，
# 而这里 tee 进日志是有意为之的（要留下"为什么失败"的证据），
# 所以更要把进度条过滤掉，只保留错误。
if ! docker compose -f "$COMPOSE_FILE" pull --quiet "api_${TARGET_SLOT}" 2>&1 | tee -a "$APP_DIR/deploy.log"; then
    log "错误: 镜像拉取失败"
    log "旧版本容器未受影响，无需回滚"
    log "========== 部署结束（失败，未改动运行态）=========="
    exit 1
fi

# ---------- 6. 起目标色容器（此时没有任何流量指向它）----------
log "启动 ${TARGET_SLOT} 色容器（尚未接入流量）..."
if ! docker compose -f "$COMPOSE_FILE" up -d --no-deps "api_${TARGET_SLOT}" 2>&1 | tee -a "$APP_DIR/deploy.log"; then
    log "错误: 容器启动失败"
    docker compose -f "$COMPOSE_FILE" stop "api_${TARGET_SLOT}" >/dev/null 2>&1 || true
    log "旧版本仍在服务，无需回滚"
    log "========== 部署结束（失败，未切流量）=========="
    exit 1
fi

# ---------- 7. 验活目标色（容器级，不碰外部探针）----------
log "验活 ${TARGET_SLOT} 色..."
if ! ./scripts/verify.sh "$IMAGE_TAG" "$TARGET_SLOT"; then
    log "错误: 新版本验活未通过"
    docker compose -f "$COMPOSE_FILE" stop "api_${TARGET_SLOT}" >/dev/null 2>&1 || true
    log "${TARGET_SLOT} 色已停止；流量从未切走，旧版本全程在服务，对外无影响"
    log "========== 部署结束（失败，未切流量）=========="
    exit 1
fi

# ---------- 8. 确保网关运行（首次会因挂载变化重建一次）----------
log "确保 nginx 运行..."
if ! docker compose -f "$COMPOSE_FILE" up -d --no-deps nginx 2>&1 | tee -a "$APP_DIR/deploy.log"; then
    log "错误: nginx 启动失败"
    docker compose -f "$COMPOSE_FILE" stop "api_${TARGET_SLOT}" >/dev/null 2>&1 || true
    exit 1
fi

# ---------- 9. 切流量 ----------
if ! ./scripts/switch_traffic.sh "$TARGET_SLOT"; then
    log "错误: 切流量失败，流量仍指向 ${ACTIVE_SLOT:-<旧单容器>}"
    docker compose -f "$COMPOSE_FILE" stop "api_${TARGET_SLOT}" >/dev/null 2>&1 || true
    log "========== 部署结束（失败，未切流量）=========="
    exit 1
fi

# ---------- 10. 外部探活（这时才真正有意义：流量已经在新的上面）----------
log "外部探活..."
if ! ./scripts/healthcheck.sh "$HEALTHCHECK_URL"; then
    revert_traffic_and_exit "切流量后外部探活未通过"
fi

# ---------- 10.5 观察期 ----------
# 停旧色之前多等一会儿：此刻旧色还在台上（只是没接流量），回退是秒级；
# 一旦停掉，再回退就得 start 容器，慢十几秒。
# 用这点时间换"隐性故障"的暴露机会——连接池干涸、内存爬升、依赖超时
# 这类问题探活那一瞬间都测不出来，要跑几十秒才显形。
if [ "$OBSERVE_SECONDS" != "0" ]; then
    log "观察 ${OBSERVE_SECONDS}s：新版本已承载真实流量..."
    sleep "$OBSERVE_SECONDS"
    # 二次探活只给 3 次机会：这时候还不健康就该果断回退，不该继续慢慢等
    if ! ./scripts/healthcheck.sh "$HEALTHCHECK_URL" 3 2; then
        revert_traffic_and_exit "观察期内健康状态恶化"
    fi
    log "观察期通过，新版本站得住"
fi

# ---------- 11. 停旧色：只 stop 不 rm ----------
# 容器和镜像都留着，回滚时 start 一下就能上岗，不必重新拉镜像。
if [ -n "$ACTIVE_SLOT" ]; then
    log "停止旧色 ${ACTIVE_SLOT}（容器保留，回滚可秒级恢复）"
    docker compose -f "$COMPOSE_FILE" stop "api_${ACTIVE_SLOT}" 2>&1 | tee -a "$APP_DIR/deploy.log"
fi

# ---------- 12. 首次迁移：清理旧架构的单容器 ----------
if [ -z "$ACTIVE_SLOT" ] && docker ps -a --format '{{.Names}}' | grep -qx 'ai-agent-api'; then
    log "清理旧架构容器 ai-agent-api（已不属于当前编排，成为孤儿）"
    docker rm -f ai-agent-api 2>&1 | tee -a "$APP_DIR/deploy.log" || true
fi

# ---------- 13. 写状态 ----------
echo "$TARGET_SLOT" >"$SLOT_FILE"
echo "$IMAGE_TAG" >"$STATE_FILE"
log "部署成功: $IMAGE_TAG（${TARGET_SLOT} 色）"
log "当前活跃色: $TARGET_SLOT"
log "========== 部署结束 =========="
