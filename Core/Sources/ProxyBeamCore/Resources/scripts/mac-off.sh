#!/bin/sh
# {{PRODUCT_NAME}}：取消代理，恢复设置之前的状态。
set -u


if [ "$(uname -s)" != "Darwin" ]; then
  echo "这条命令只适用于 macOS。"
  exit 1
fi

PB_HOME=""
if [ -n "${SUDO_USER:-}" ]; then
  PB_HOME=$(dscl . -read "/Users/$SUDO_USER" NFSHomeDirectory 2>/dev/null | awk '{print $2}')
fi
PB_HOME=${PB_HOME:-$HOME}
PB_RESTORE="$PB_HOME/.proxy-beam/restore.sh"

if [ -f "$PB_RESTORE" ]; then
  if sh "$PB_RESTORE" >/dev/null 2>&1; then
    rm -f "$PB_RESTORE"
    echo "已恢复到设置代理之前的状态。"
    exit 0
  fi
  echo "恢复没有完全成功，可能需要管理员权限。请改用："
  echo "  curl -fsSL {{SELF_URL}} | sudo sh"
  exit 1
fi

# 没有备份：关掉手动代理；自动代理只在指向 {{PRODUCT_NAME}} 时才关
networksetup -listallnetworkservices | tail -n +2 | grep -v '^\*' | while IFS= read -r svc; do
  networksetup -setwebproxystate "$svc" off >/dev/null 2>&1
  networksetup -setsecurewebproxystate "$svc" off >/dev/null 2>&1
  networksetup -setsocksfirewallproxystate "$svc" off >/dev/null 2>&1
  url=$(networksetup -getautoproxyurl "$svc" 2>/dev/null | awk -F': ' '$1 == "URL" { print $2; exit }')
  case "$url" in
    *{{PAC_MARK}}*) networksetup -setautoproxystate "$svc" off >/dev/null 2>&1 ;;
  esac
  echo "✓ $svc"
done
echo
echo "没有找到备份，已关闭 HTTP / HTTPS / SOCKS 代理。"
