#!/usr/bin/env bash
# 部署主流程：记录版本 → 拉镜像 → 启动 → 健康检查 → 失败自动回滚
#
# 用法: ./deploy.sh <镜像标签>
#   例: ./deploy.sh 20261201-001
#
# 两道关卡的顺序是有讲究的：
#   拉起容器后先用 healthcheck.sh 做外部探活（能证明"对外真的可用"）；
#   一旦失败就回滚，而回滚后的验活改用 verify.sh（容器级，不受坏探针影响）。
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

# 统一失败出口：回滚并如实汇报回滚结果
# 注意：即使回滚成功，部署本身仍是失败（脚本 exit 1），流水线标红是期望行为——
# "回滚成功"只代表服务已恢复，不代表这次发布是好的。
abort_with_rollback() {
    local reason="$1"
    log "错误: $reason"
    log "触发自动回滚..."
    if ./scripts/rollback.sh "$IMAGE_TAG"; then
        log "回滚结果: 成功，服务已恢复到上一可用版本"
    else
        log "回滚结果: 失败，需要人工介入（详见 $APP_DIR/deploy.log）"
    fi
    log "========== 部署结束（失败，已回滚 $IMAGE_TAG）=========="
    exit 1
}

cd "$APP_DIR" || { echo "目录不存在: $APP_DIR"; exit 1; }

log "========== 开始部署 =========="
log "镜像地址: $API_IMAGE"
log "目标版本: $IMAGE_TAG"

# 1. 把当前版本保存为"上一版本"，供回滚使用
if [ -f "$STATE_FILE" ]; then
    current="$(cat "$STATE_FILE" | tr -d '[:space:]')"
    if [ -n "$current" ]; then
        echo "$current" > "$PREV_FILE"
        log "上一版本已记录: $current"
    else
        log "当前版本记录为空，跳过上一版本记录"
    fi
else
    log "首次部署，无历史版本"
fi

export IMAGE_TAG API_IMAGE

# 2. 拉取新镜像（把 pull 的原始输出也写进日志，便于排查认证/网络问题）
#    这一步失败时容器还没被动过，运行态完全没受影响，因此不回滚——
#    回滚反而会用同一个版本重建一次，制造"回滚成功"的错觉。
log "拉取镜像: $API_IMAGE:$IMAGE_TAG"
if ! docker compose -f "$COMPOSE_FILE" pull api 2>&1 | tee -a "$APP_DIR/deploy.log"; then
    log "错误: 镜像拉取失败"
    log "旧版本容器未受影响，无需回滚"
    log "========== 部署结束（失败，未改动运行态）=========="
    exit 1
fi

# 3. 启动/更新容器
#    up -d 会同步等待 depends_on 的 service_healthy：新版本 api 若通不过健康检查，
#    nginx 就一直等不到依赖，compose 会在等待超时后整条命令失败。
#    这里把输出 tee 进日志，否则这段"为什么启动失败"的关键信息只留在 CI 控制台。
log "启动容器..."
if ! docker compose -f "$COMPOSE_FILE" up -d 2>&1 | tee -a "$APP_DIR/deploy.log"; then
    abort_with_rollback "容器启动失败（常见原因：新版本 api 未通过健康检查，nginx 依赖因此等不到）"
fi

# 4. 健康检查（外部探活，不通过就回滚）
log "执行健康检查..."
if ! ./scripts/healthcheck.sh; then
    abort_with_rollback "健康检查未通过"
fi

# 5. 只在成功后才更新"当前版本"
echo "$IMAGE_TAG" > "$STATE_FILE"
log "部署成功: $IMAGE_TAG"
log "========== 部署结束 =========="
