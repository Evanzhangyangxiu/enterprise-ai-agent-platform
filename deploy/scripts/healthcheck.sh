#!/usr/bin/env bash
# 健康检查：轮询接口，直到返回 status=ok 或超时
#
# 用法: ./healthcheck.sh [URL] [最大重试次数] [间隔秒数]
#
# 超时预算说明：
#   api 的 healthcheck start_period 是 20s，加上容器创建和 nginx 依赖等待，
#   一次冷启动约需 25-30s 才能对外提供服务。
#   默认 20 次 × 2s = 40s，留了约 10s 余量。
set -euo pipefail

URL="${1:-http://127.0.0.1:8080/api/v1/docker-deploy/health}"
MAX_RETRIES="${2:-20}"
INTERVAL="${3:-2}"

echo "[healthcheck] 目标: $URL （最多 ${MAX_RETRIES} 次，间隔 ${INTERVAL}s）"

body=""
code="000"

for i in $(seq 1 "$MAX_RETRIES"); do
    # 同时取回响应体与 HTTP 状态码；连不上时 code 为 000
    response="$(curl -sS -m 5 -w '\n%{http_code}' "$URL" 2>/dev/null || true)"
    body="${response%$'\n'*}"
    code="${response##*$'\n'}"
    if [ -z "$code" ]; then code="000"; fi

    if printf '%s' "$body" | grep -q '"status":"ok"'; then
        echo "[healthcheck] 通过（第 ${i} 次，HTTP ${code}）"
        exit 0
    fi

    echo "[healthcheck] 第 ${i}/${MAX_RETRIES} 次未通过（HTTP ${code}）"
    sleep "$INTERVAL"
done

echo "[healthcheck] 失败：${MAX_RETRIES} 次均未通过（最后 HTTP ${code}）"
echo "[healthcheck] 最后一次响应: ${body:-<空>}"
echo "[healthcheck] 排查提示: 000=端口不通, 500=服务内部错误, 200=已启动但业务状态异常"
exit 1
