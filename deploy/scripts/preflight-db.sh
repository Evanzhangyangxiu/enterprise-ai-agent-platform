#!/usr/bin/env bash
# 部署前的数据库安全边界检查（只警告，从不阻断部署）
#
# 蓝绿把"新旧两版代码同时连一个库"变成了常态，于是有两条硬约束：
#
#   1. 迁移必须向后兼容
#      加列、加表、加索引都安全；删列、改名、收紧类型都不安全——
#      新版本已经接流量了，旧版本还在服务，它读不到自己需要的列就是 500。
#      正确姿势是拆两次发布：
#        第一次：只加不删（旧版仍能跑）
#        第二次：确认旧版全部下线后，再执行删除
#
#   2. init.sql 不是迁移工具
#      它挂在 postgres 的 /docker-entrypoint-initdb.d/ 下，只在数据卷
#      【首次初始化】时执行一次。之后无论怎么改都不会生效——改了等于写注释。
#      这里用指纹对比，把这种"以为改了就生效"的错觉当场点出来。
set -euo pipefail

APP_DIR="${APP_DIR:-/opt/enterprise-ai-agent}"
INIT_SQL="$APP_DIR/postgres/init.sql"
CHECKSUM_FILE="$APP_DIR/.db_schema_checksum"
MIGRATIONS_DIR="$APP_DIR/migrations"

warnings=0

log() { echo "[preflight-db] $*"; }
warn() {
    echo "[preflight-db] 警告: $*"
    warnings=$((warnings + 1))
}

log "检查数据库安全边界..."

# ---------- 1. init.sql 指纹 ----------
if [ -f "$INIT_SQL" ]; then
    current_sum="$(sha256sum "$INIT_SQL" | cut -d' ' -f1)"
    if [ ! -f "$CHECKSUM_FILE" ]; then
        echo "$current_sum" >"$CHECKSUM_FILE"
        log "已记录 init.sql 指纹（后续改动会被检测到）"
    else
        previous_sum="$(cat "$CHECKSUM_FILE" 2>/dev/null | tr -d '[:space:]' || true)"
        if [ "$current_sum" != "$previous_sum" ]; then
            warn "init.sql 内容变了，但它只在 postgres 数据卷首次初始化时执行一次"
            warn "  对已经在跑的库来说，这次改动【不会生效】"
            warn "  要改现有库请用迁移脚本（alembic）或手工 SQL，别指望 init.sql"
            echo "$current_sum" >"$CHECKSUM_FILE"
        else
            log "init.sql 无变化"
        fi
    fi
else
    log "未找到 init.sql，跳过指纹检查"
fi

# ---------- 2. 破坏性迁移 ----------
if [ -d "$MIGRATIONS_DIR" ]; then
    destructive="$(grep -rEl \
        'op\.(drop_column|drop_table|rename_table|alter_column)|DROP[[:space:]]+(COLUMN|TABLE)' \
        "$MIGRATIONS_DIR" 2>/dev/null || true)"

    if [ -n "$destructive" ]; then
        warn "检测到破坏性迁移（删列 / 删表 / 改名 / 改类型）:"
        printf '%s\n' "$destructive" | sed 's/^/      /'
        warn "  蓝绿发布下新旧版本同时连库，这类操作必须拆成两次发布："
        warn "  第一次只加不删（旧版能继续跑），旧版全部下线后再执行删除"
    else
        log "未发现破坏性迁移操作"
    fi

    # ---------- 3. 迁移分支（多 head 会让 upgrade 直接失败）----------
    if [ -d "$MIGRATIONS_DIR/versions" ]; then
        roots="$(grep -rlE 'down_revision[^=]*= *None' "$MIGRATIONS_DIR/versions" 2>/dev/null | wc -l | tr -d ' ')"
        if [ "$roots" -gt 1 ]; then
            warn "迁移有 ${roots} 个根节点，说明存在多个 head（alembic 分支冲突）"
            warn "  alembic upgrade head 会因此报错，先用 alembic merge 合并分支"
        elif [ "$roots" -eq 1 ]; then
            log "迁移链只有一个根节点，正常"
        fi
    fi
else
    log "未找到 migrations/ 目录（项目尚未接入 alembic）"
fi

if [ "$warnings" -eq 0 ]; then
    log "检查通过，没有发现数据库层面的风险"
else
    log "共 ${warnings} 项警告，请人工确认（不阻断本次部署）"
fi

# 永远 exit 0：这是提示，不是闸门。
# 真要自动阻断，领域里得先有一套可靠的"兼容性判定"标准，目前没有。
exit 0
