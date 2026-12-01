#!/usr/bin/env bash
# 健康检查：轮询接口，直到返回 status=ok 或超时
#
# 用法: ./healthcheck.sh [URL] [最大重试次数] [间隔秒数]
set -euo pipefail

URL="${1:-http://127.0.0.1:8080/api/v1/docker-deploy/health}"
MAX_RETRIES="${2:-30}"
INTERVAL="${3:-2}"

echo "[healthcheck] 目标: $URL （最多 ${MAX_RETRIES} 次，间隔 ${INTERVAL}s）"

for i in $(seq 1 "$MAX_RETRIES"); do
    body="$(curl -fsS -m 5 "$URL" 2>/dev/null || true)"

    if printf '%s' "$body" | grep -q '"status":"ok"'; then
        echo "[healthcheck] 通过（第 ${i} 次）"
        exit 0
    fi

    echo "[healthcheck] 第 ${i}/${MAX_RETRIES} 次未通过"
    sleep "$INTERVAL"
done

echo "[healthcheck] 失败：重试 ${MAX_RETRIES} 次仍未就绪"
echo "[healthcheck] 最后一次响应: ${body:-<空>}"
exit 1
