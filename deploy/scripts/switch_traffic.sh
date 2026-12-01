#!/usr/bin/env bash
# 蓝绿切流量：把 nginx 的 upstream 指向指定颜色，然后平滑重载
#
# 用法: ./switch_traffic.sh <blue|green>
#
# 只做两件事：改写 active_upstream.conf、让 nginx 重载配置。
# 不重建任何容器，所以连接不会被掐断——nginx reload 是平滑的，
# 老 worker 把手上的存量请求处理完才退出。
set -euo pipefail

APP_DIR="${APP_DIR:-/opt/enterprise-ai-agent}"
COMPOSE_FILE="${COMPOSE_FILE:-production/docker-compose.yml}"
UPSTREAM_FILE="$APP_DIR/production/active_upstream.conf"
SLOT="${1:-}"

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] [switch] $*" | tee -a "$APP_DIR/deploy.log"; }

case "$SLOT" in
    blue | green) ;;
    *)
        echo "[switch] 用法: $0 <blue|green>"
        exit 1
        ;;
esac

cd "$APP_DIR" || { echo "[switch] 目录不存在: $APP_DIR"; exit 1; }

# 关键细节：必须原地覆盖内容，不能用 mv 换文件。
# Docker 的单文件 bind mount 绑定的是 inode，mv 之后容器里看到的还是旧 inode，
# 改动对 nginx 完全不可见——这个坑排查起来极费时间。
cat >"$UPSTREAM_FILE" <<EOF
# 由 switch_traffic.sh 生成，请勿手工编辑（下一次切流量会被覆盖）
# 当前流量指向: ${SLOT}
upstream active_api {
    server ai-agent-api-${SLOT}:8000;
}
EOF

log "upstream 已指向: ai-agent-api-${SLOT}"

# 先校验语法再重载：配置不合法就不动 nginx，流量继续走原来的目标。
# 这一步是切流量的安全闸，别省。
if ! docker compose -f "$COMPOSE_FILE" exec -T nginx nginx -t; then
    log "错误: nginx 配置校验失败，未执行 reload（流量仍走原目标）"
    exit 1
fi

docker compose -f "$COMPOSE_FILE" exec -T nginx nginx -s reload
log "nginx 已 reload，流量切到 ${SLOT}"
