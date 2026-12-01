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

    # 判定条件：顶层 data.status 为 ok。
    # 注意不能只 grep '"status":"ok"'：健康报告里 database / cache 各自也有 status 字段，
    # 整体为 error 时子项仍是 ok，只查"存在 ok"会漏判（假通过）。
    # 所以要求"有 ok"且"没有任何 error"。
    if printf '%s' "$body" | grep -Eq '"status": *"ok"' \
        && ! printf '%s' "$body" | grep -Eq '"status": *"error"'; then
        echo "[healthcheck] 通过（第 ${i} 次，HTTP ${code}）"
        exit 0
    fi

    echo "[healthcheck] 第 ${i}/${MAX_RETRIES} 次未通过（HTTP ${code}）"
    sleep "$INTERVAL"
done

echo "[healthcheck] 失败：${MAX_RETRIES} 次均未通过（最后 HTTP ${code}）"
echo "[healthcheck] 最后一次响应: ${body:-<空>}"
echo "[healthcheck] 排查提示: 000=端口不通, 500=服务内部错误, 200=已启动但业务状态异常"
echo "[healthcheck] 若怀疑是本探针地址/网关配置写错，可用容器级复核确认真伪:"
echo "[healthcheck]   ./scripts/verify.sh          # 只看服务本身是否健康，不依赖外部 URL"
exit 1
