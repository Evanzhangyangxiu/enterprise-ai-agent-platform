#!/usr/bin/env bash
# 验活：判定"服务是否真的可用"，默认不依赖任何外部 HTTP 地址
#
# 用法: ./verify.sh [版本标签] [blue|green] [最大重试] [间隔秒]
#
#   ./verify.sh 187b96802457            → 验 .active_slot 指向的那一色 + nginx
#                                          （发布完成 / 回滚完成后用）
#   ./verify.sh 187b96802457 green      → 只验 green 这一色的 api 容器
#                                          （发布流程第 4 步用：新容器还没接流量，
#                                            这时验的是"它有没有资格接"）
#
# 与 healthcheck.sh 的分工（两把不同的尺子，不能混用）：
#
#   healthcheck.sh  外部探活：经 nginx + 宿主端口访问，判断"对外是否可用"。
#                   它是体检仪，而体检仪本身也可能坏（URL 写错、端口不通、网关配置错）。
#
#   verify.sh       内部验活：只问 Docker 事实 + 容器内自检，判断"服务本身是否健康"。
#
# 为什么回滚后不能再用 healthcheck.sh：
#   触发回滚的原因很可能就在探针/网关这一层。拿同一个坏探针去验回滚，
#   结果永远是"回滚也失败"，会把一次成功的回滚误判成需要人工介入。
#
# 判据（全部满足才算通过）：
#   1. postgres / redis 容器 running
#   2. 目标色 api 容器存在、running、Docker 健康状态 healthy
#   3. api 容器实际镜像标签 == 期望标签（证明"真的是这个版本"，而不是原地打转）
#   4. 容器内执行 docker-healthcheck.py 成功（绕开 nginx 与端口映射，直接问应用）
#   5. 未指定颜色时额外要求 nginx 容器 running
set -euo pipefail

APP_DIR="${APP_DIR:-/opt/enterprise-ai-agent}"
COMPOSE_FILE="${COMPOSE_FILE:-production/docker-compose.yml}"
EXPECTED_TAG="${1:-}"
SLOT="${2:-}"
MAX_RETRIES="${3:-20}"
INTERVAL="${4:-2}"

log() { echo "[verify] $*"; }

cd "$APP_DIR" || { echo "[verify] 目录不存在: $APP_DIR"; exit 1; }

if [ ! -f "$COMPOSE_FILE" ]; then
    echo "[verify] 编排文件不存在: $APP_DIR/$COMPOSE_FILE"
    exit 1
fi

# 不指定颜色时，验当前活跃色，并额外检查网关
if [ -z "$SLOT" ]; then
    # || true 见 deploy.sh 里的说明：pipefail + cat 失败会静默终止脚本
    SLOT="$(cat "$APP_DIR/.active_slot" 2>/dev/null | tr -d '[:space:]' || true)"
    if [ -z "$SLOT" ]; then
        log "失败：没有指定颜色，且读不到 .active_slot"
        exit 1
    fi
    CHECK_NGINX=1
else
    CHECK_NGINX=0
fi

case "$SLOT" in
    blue | green) ;;
    *)
        log "失败：颜色必须是 blue 或 green，实际是 '${SLOT}'"
        exit 1
        ;;
esac

API_SERVICE="api_${SLOT}"
API_CONTAINER="ai-agent-api-${SLOT}"

container_id() { docker compose -f "$COMPOSE_FILE" ps -a -q "$1" 2>/dev/null || true; }
state_of() { docker inspect --format '{{.State.Status}}' "$1" 2>/dev/null || echo "missing"; }
health_of() {
    docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$1" 2>/dev/null || echo "missing"
}

log "目标: ${SLOT} 色 / 版本 ${EXPECTED_TAG:-<不校验>}（最多 ${MAX_RETRIES} 次，间隔 ${INTERVAL}s）"

# ---------- 阶段 1：等目标色容器就绪 ----------
# api 有 start_period=20s，冷启动 + 等数据库就绪，给足时间
ok=0
for i in $(seq 1 "$MAX_RETRIES"); do
    pending=""

    for svc in postgres redis; do
        cid="$(container_id "$svc")"
        if [ -z "$cid" ]; then
            pending="$pending ${svc}:未创建"
            continue
        fi
        st="$(state_of "$cid")"
        if [ "$st" != "running" ]; then
            pending="$pending ${svc}:${st}"
        fi
    done

    api_cid="$(container_id "$API_SERVICE")"
    if [ -z "$api_cid" ]; then
        pending="$pending ${API_SERVICE}:未创建"
    else
        st="$(state_of "$api_cid")"
        if [ "$st" != "running" ]; then
            pending="$pending ${API_SERVICE}:${st}"
        else
            h="$(health_of "$api_cid")"
            if [ "$h" != "healthy" ] && [ "$h" != "none" ]; then
                pending="$pending ${API_SERVICE}:health=${h}"
            fi
        fi
    fi

    if [ -z "$pending" ]; then
        ok=1
        break
    fi
    log "第 ${i}/${MAX_RETRIES} 次未就绪:${pending}"
    sleep "$INTERVAL"
done

if [ "$ok" -ne 1 ]; then
    log "失败：容器未在预期时间内就绪"
    log "---- 现场（docker compose ps -a）----"
    docker compose -f "$COMPOSE_FILE" ps -a || true
    log "---- ${API_CONTAINER} 最近 30 行日志 ----"
    docker logs --tail 30 "$API_CONTAINER" 2>&1 || true
    exit 1
fi
log "${SLOT} 色容器就绪：${API_CONTAINER} 已 healthy"

# ---------- 阶段 2：版本核对 ----------
running_image="$(docker inspect --format '{{.Config.Image}}' "$api_cid" 2>/dev/null || echo unknown)"
log "实际镜像: $running_image"

if [ -n "$EXPECTED_TAG" ]; then
    case "$running_image" in
        *":$EXPECTED_TAG")
            log "版本核对通过：$EXPECTED_TAG"
            ;;
        *)
            log "失败：版本不符，期望 ${EXPECTED_TAG}，实际 ${running_image}"
            exit 1
            ;;
    esac
fi

# ---------- 阶段 3：容器内自检 ----------
# 走容器内 127.0.0.1:8000，与宿主端口、nginx、对外 URL 完全无关，
# 因此不受"探针写错"影响。
if docker exec "$api_cid" python /app/deploy/scripts/docker-healthcheck.py; then
    log "容器内自检通过（应用自身接口正常）"
else
    log "失败：容器内自检未通过，说明应用自身不健康"
    log "---- ${API_CONTAINER} 最近 30 行日志 ----"
    docker logs --tail 30 "$api_cid" 2>&1 || true
    exit 1
fi

# ---------- 阶段 4：网关（仅在验活跃色时检查）----------
if [ "$CHECK_NGINX" = "1" ]; then
    nginx_cid="$(container_id nginx)"
    if [ -z "$nginx_cid" ] || [ "$(state_of "$nginx_cid")" != "running" ]; then
        log "失败：nginx 容器未运行"
        exit 1
    fi
    log "nginx 运行中"

    # 参考信息，不参与判定：用于区分"应用坏了"还是"网关/探针坏了"
    EXT_URL="${HEALTHCHECK_URL:-http://127.0.0.1:8080/api/v1/docker-deploy/health}"
    ext_code="$(curl -sS -m 3 -o /dev/null -w '%{http_code}' "$EXT_URL" 2>/dev/null || true)"
    if [ -z "$ext_code" ]; then
        ext_code="000"
    fi
    if [ "$ext_code" = "200" ]; then
        log "（参考，不影响判定）外部探活 → HTTP 200"
    else
        log "（参考，不影响判定）外部探活 → HTTP ${ext_code}"
        log "  若这里异常而以上各项都通过，问题在探针地址/端口/网关层，应用本身是好的"
    fi
fi

log "验活通过：容器就绪 + 版本正确 + 应用自检正常"
exit 0
