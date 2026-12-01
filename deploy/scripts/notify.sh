#!/usr/bin/env bash
# 部署结果通知：钉钉 / 飞书（都未配置时静默跳过，不影响流水线）
#
# 用法: ./notify.sh <success|failure> "<消息内容>"
#   DINGTALK_WEBHOOK / FEISHU_WEBHOOK 从环境变量读取
set -euo pipefail

STATUS="${1:-failure}"
MESSAGE="${2:-部署流程结束}"

DINGTALK_WEBHOOK="${DINGTALK_WEBHOOK:-}"
FEISHU_WEBHOOK="${FEISHU_WEBHOOK:-}"

if [ "$STATUS" = "success" ]; then
    TITLE="部署成功"
else
    TITLE="部署失败"
fi

TEXT="$TITLE
$MESSAGE
时间: $(date '+%Y-%m-%d %H:%M:%S')
主机: $(hostname)"

sent=0

# ---- 钉钉 ----
if [ -n "$DINGTALK_WEBHOOK" ]; then
    payload="$(printf '{"msgtype":"text","text":{"content":"%s"}}' \
        "$(printf '%s' "$TEXT" | sed ':a;N;$!ba;s/\n/\\n/g')")"

    if curl -fsS -m 8 -X POST "$DINGTALK_WEBHOOK" \
        -H 'Content-Type: application/json' -d "$payload" >/dev/null 2>&1; then
        echo "[notify] 钉钉已发送"
        sent=$((sent + 1))
    else
        echo "[notify] 钉钉发送失败（不影响部署结果）"
    fi
fi

# ---- 飞书 ----
if [ -n "$FEISHU_WEBHOOK" ]; then
    payload="$(printf '{"msg_type":"text","content":{"text":"%s"}}' \
        "$(printf '%s' "$TEXT" | sed ':a;N;$!ba;s/\n/\\n/g')")"

    if curl -fsS -m 8 -X POST "$FEISHU_WEBHOOK" \
        -H 'Content-Type: application/json' -d "$payload" >/dev/null 2>&1; then
        echo "[notify] 飞书已发送"
        sent=$((sent + 1))
    else
        echo "[notify] 飞书发送失败（不影响部署结果）"
    fi
fi

if [ "$sent" -eq 0 ]; then
    echo "[notify] 未配置任何 webhook，跳过通知"
fi

# 通知失败不阻断流水线
exit 0
