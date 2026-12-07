#!/bin/bash
# launchd 调用的自动同步脚本：从 600 权限文件读取 Gitee 令牌，把今夜星完整 Git 历史推送到 Gitee 私有备份仓。
# 不会把任何令牌写入仓库或 git 配置；临时凭据文件在退出时自动清除。
set -uo pipefail

TOKEN_FILE="$HOME/.config/skyinstrument/gitee.token"
LAST_FILE="$HOME/.config/skyinstrument/gitee-nightwindow-last-commit"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
GITEE_REPO="${GITEE_REPO:-https://gitee.com/yang-jiexuan000/nightwindow.git}"
LOG="$HOME/Library/Logs/nightwindow-gitee-mirror.log"

mkdir -p "$(dirname "$LOG")" "$(dirname "$LAST_FILE")"
log() { echo "[$(date '+%F %T')] $*" >> "$LOG"; }

if [ ! -f "$TOKEN_FILE" ]; then
    log "缺少令牌文件 $TOKEN_FILE，跳过"
    exit 1
fi

TOKEN=$(sed -n 's/^gitee-token=//p' "$TOKEN_FILE" | head -1)
if [ -z "$TOKEN" ]; then
    log "令牌文件里没有 gitee-token=，跳过"
    exit 1
fi

HEAD=$(git -C "$REPO" rev-parse HEAD 2>/dev/null || echo "")
if [ -z "$HEAD" ]; then
    log "无法解析仓库 HEAD：$REPO"
    exit 1
fi

LAST=$(cat "$LAST_FILE" 2>/dev/null || echo "")
if [ "${FORCE_PUSH:-0}" != "1" ] && [ -n "$LAST" ] && [ "$LAST" = "$HEAD" ]; then
    log "无新提交（$HEAD），跳过"
    exit 0
fi

CRED_TMP=$(mktemp)
trap 'rm -f "$CRED_TMP"' EXIT
chmod 600 "$CRED_TMP"
printf 'https://yang-jiexuan000:%s@gitee.com\n' "$TOKEN" > "$CRED_TMP"

log "开始同步 $HEAD -> $GITEE_REPO"
if git -C "$REPO" -c credential.helper="store --file=$CRED_TMP" \
    push "$GITEE_REPO" refs/heads/main:refs/heads/main --tags >> "$LOG" 2>&1; then
    echo "$HEAD" > "$LAST_FILE"
    log "同步成功（$HEAD）"
else
    log "同步失败，详见上方输出"
    exit 1
fi
