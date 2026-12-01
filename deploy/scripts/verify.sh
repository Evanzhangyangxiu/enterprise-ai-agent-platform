#!/usr/bin/env bash
# 容器级验活：判定"服务本身是否真的可用"，全程不依赖任何外部 HTTP 地址
#
# 与 healthcheck.sh 的分工（这是两把不同的尺子，不能混用）：
#
#   healthcheck.sh  外部探活：经 nginx + 宿主端口映射访问，用于判断
#                   "新版本能否对外提供服务"。它是体检仪，而体检仪本身也可能坏
#                   （URL 写错、端口不通、网关配置错）。
#
#   verify.sh       内部验活：只问 Docker 事实 + 容器内自检，用于判断
#                   "服务本身是否健康"。回滚后必须用它。
#
# 为什么回滚后不能再用 healthcheck.sh：
#   触发回滚的原因很可能就发生在"探针/网关"这一层。如果拿同一个坏探针去验回滚，
#   结果永远是"回滚也失败"，从而把一次成功的回滚误判成需要人工介入。
#
# 判据（全部满足才算通过）：
#   1. api / postgres / redis / nginx 四个容器都存在且处于 running
#   2. api 容器的 Docker 健康状态为 healthy（镜像内置自检脚本）
#   3. api 容器实际运行的镜像标签 == 期望标签（证明"真的换回去了"，而不是原地打转）
#   4. 容器内执行 docker-healthcheck.py 成功（绕开 nginx 与端口映射，直接问应用自己）
#
# 用法: ./verify.sh [期望版本标签] [最大重试次数] [间隔秒数]
#   例: ./verify.sh 82148bb548da
#       ./verify.sh 82148bb548da 30 2
set -euo pipefail

APP_DIR="${APP_DIR:-/opt/enterprise-ai-agent}"
COMPOSE_FILE="${COMPOSE_FILE:-production/docker-compose.yml}"
EXPECTED_TAG="${1:-}"
MAX_RETRIES="${2:-20}"
INTERVAL="${3:-2}"
SERVICES="api postgres redis nginx"

log() { echo "[verify] $*"; }

cd "$APP_DIR" || { echo "[verify] 目录不存在: $APP_DIR"; exit 1; }

if [ ! -f "$COMPOSE_FILE" ]; then
    echo "[verify] 编排文件不存在: $APP_DIR/$COMPOSE_FILE"
    exit 1
fi

container_id() { docker compose -f "$COMPOSE_FILE" ps -a -q "$1" 2>/dev/null || true; }
state_of()     { docker inspect --format '{{.State.Status}}' "$1" 2>/dev/null || echo "missing"; }
health_of()    { docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$1" 2>/dev/null || echo "missing"; }

log "目标版本: ${EXPECTED_TAG:-<不校验>}（最多 ${MAX_RETRIES} 次，间隔 ${INTERVAL}s）"

# ---------- 阶段 1：等容器就绪 ----------
# api 有 start_period=20s，冷启动 + 依赖数据库就绪，给足时间
ok=0
for i in $(seq 1 "$MAX_RETRIES"); do
    pending=""
    for svc in $SERVICES; do
        cid="$(container_id "$svc")"
        if [ -z "$cid" ]; then
            pending="$pending ${svc}:未创建"
            continue
        fi
        st="$(state_of "$cid")"
        if [ "$st" != "running" ]; then
            pending="$pending ${svc}:${st}"
            continue
        fi
        # 只有 api 定义了 healthcheck，其余服务 running 即可
        if [ "$svc" = "api" ]; then
            h="$(health_of "$cid")"
            if [ "$h" != "healthy" ] && [ "$h" != "none" ]; then
                pending="$pending api:health=${h}"
            fi
        fi
    done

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
    exit 1
fi
log "容器就绪：${SERVICES} 全部 running，api 已 healthy"

# ---------- 阶段 2：版本核对 ----------
api_cid="$(container_id api)"
running_image="$(docker inspect --format '{{.Config.Image}}' "$api_cid" 2>/dev/null || echo unknown)"
log "api 实际镜像: $running_image"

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
# 直接跑镜像里自带的健康检查脚本：走容器内 127.0.0.1:8000，
# 与宿主端口、nginx、对外 URL 完全无关，因此不受"探针写错"影响。
if docker exec "$api_cid" python /app/deploy/scripts/docker-healthcheck.py; then
    log "容器内自检通过（应用自身接口正常）"
else
    log "失败：容器内自检未通过，说明应用自身不健康"
    log "---- api 最近 30 行日志 ----"
    docker logs --tail 30 "$api_cid" 2>&1 || true
    exit 1
fi

# ---------- 参考信息：外部探活（不参与判定）----------
EXT_URL="${HEALTHCHECK_URL:-http://127.0.0.1:8080/api/v1/docker-deploy/health}"
ext_code="$(curl -sS -m 3 -o /dev/null -w '%{http_code}' "$EXT_URL" 2>/dev/null || true)"
if [ -z "$ext_code" ]; then
    ext_code="000"
fi
if [ "$ext_code" = "200" ]; then
    log "（参考，不影响判定）外部探活 ${EXT_URL} → HTTP 200"
else
    log "（参考，不影响判定）外部探活 ${EXT_URL} → HTTP ${ext_code}"
    log "  若这里异常而上面三项都通过，说明问题在探针地址/端口/网关层，应用本身是好的"
fi

log "验活通过：容器就绪 + 版本正确 + 应用自检正常"
exit 0
