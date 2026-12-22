#!/bin/sh
# {{PRODUCT_NAME}}：把这台 Mac 的系统代理指向 {{HOST}}。
# 取消代理：{{OFF_COMMAND}}
set -u

PB_HOST={{HOST}}
PB_HTTP_PORT={{HTTP_PORT}}
PB_SOCKS_PORT={{SOCKS_PORT}}
PB_PAC_URL={{PAC_URL}}
PB_MODE={{MODE}}
PB_SELF_URL={{SELF_URL}}
PB_OFF_COMMAND={{OFF_COMMAND}}

if [ "$(uname -s)" != "Darwin" ]; then
  echo "这条命令只适用于 macOS。"
  exit 1
fi

# 用 sudo 运行时，备份仍放在原用户的主目录里
PB_HOME=""
if [ -n "${SUDO_USER:-}" ]; then
  PB_HOME=$(dscl . -read "/Users/$SUDO_USER" NFSHomeDirectory 2>/dev/null | awk '{print $2}')
fi
PB_HOME=${PB_HOME:-$HOME}
PB_DIR="$PB_HOME/.proxy-beam"
PB_RESTORE="$PB_DIR/restore.sh"

# 给 shell 参数加单引号
q() {
  printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

field() {
  printf '%s\n' "$1" | awk -F': ' -v key="$2" '$1 == key { print $2; exit }'
}

list_services() {
  networksetup -listallnetworkservices | tail -n +2 | grep -v '^\*'
}

# 输出恢复某一种代理的命令：$1 服务名，$2 get 子命令，$3 set 子命令，$4 state 子命令
backup_proxy() {
  out=$(networksetup "$2" "$1" 2>/dev/null) || return 0
  enabled=$(field "$out" Enabled)
  server=$(field "$out" Server)
  port=$(field "$out" Port)
  if [ -n "$server" ] && [ -n "$port" ] && [ "$port" != "0" ]; then
    printf 'networksetup %s %s %s %s\n' "$3" "$(q "$1")" "$(q "$server")" "$(q "$port")"
  fi
  if [ "$enabled" = "Yes" ]; then
    printf 'networksetup %s %s on\n' "$4" "$(q "$1")"
  else
    printf 'networksetup %s %s off\n' "$4" "$(q "$1")"
  fi
}

backup_bypass() {
  out=$(networksetup -getproxybypassdomains "$1" 2>/dev/null) || return 0
  case "$out" in
    ""|*"aren't any"*)
      printf 'networksetup -setproxybypassdomains %s Empty\n' "$(q "$1")"
      ;;
    *)
      printf 'networksetup -setproxybypassdomains %s' "$(q "$1")"
      printf '%s\n' "$out" | while IFS= read -r domain; do
        [ -n "$domain" ] && printf ' %s' "$(q "$domain")"
      done
      printf '\n'
      ;;
  esac
}

backup_autoproxy() {
  out=$(networksetup -getautoproxyurl "$1" 2>/dev/null) || return 0
  url=$(field "$out" URL)
  enabled=$(field "$out" Enabled)
  if [ -n "$url" ] && [ "$url" != "(null)" ]; then
    printf 'networksetup -setautoproxyurl %s %s\n' "$(q "$1")" "$(q "$url")"
  fi
  if [ "$enabled" = "Yes" ]; then
    printf 'networksetup -setautoproxystate %s on\n' "$(q "$1")"
  else
    printf 'networksetup -setautoproxystate %s off\n' "$(q "$1")"
  fi
}

# 第一次运行时备份原有设置；已有备份就保留（那才是最初的设置）
if [ ! -f "$PB_RESTORE" ]; then
  mkdir -p "$PB_DIR"
  tmp="$PB_RESTORE.tmp"
  {
    echo '#!/bin/sh'
    echo '# {{PRODUCT_NAME}} 备份：运行它可恢复设置代理之前的状态'
    list_services | while IFS= read -r svc; do
      backup_proxy "$svc" -getwebproxy -setwebproxy -setwebproxystate
      backup_proxy "$svc" -getsecurewebproxy -setsecurewebproxy -setsecurewebproxystate
      backup_proxy "$svc" -getsocksfirewallproxy -setsocksfirewallproxy -setsocksfirewallproxystate
      backup_bypass "$svc"
      backup_autoproxy "$svc"
    done
  } > "$tmp" && mv "$tmp" "$PB_RESTORE"
  if [ -n "${SUDO_USER:-}" ]; then
    chown -R "$SUDO_USER" "$PB_DIR" 2>/dev/null
  fi
fi

apply() {
  svc=$1
  if [ "$PB_MODE" = "pac" ]; then
    networksetup -setwebproxystate "$svc" off
    networksetup -setsecurewebproxystate "$svc" off
    networksetup -setsocksfirewallproxystate "$svc" off
    networksetup -setautoproxyurl "$svc" "$PB_PAC_URL"
    networksetup -setautoproxystate "$svc" on
    return
  fi
  networksetup -setautoproxystate "$svc" off
  if [ -n "$PB_HTTP_PORT" ]; then
    networksetup -setwebproxy "$svc" "$PB_HOST" "$PB_HTTP_PORT"
    networksetup -setsecurewebproxy "$svc" "$PB_HOST" "$PB_HTTP_PORT"
  else
    networksetup -setwebproxystate "$svc" off
    networksetup -setsecurewebproxystate "$svc" off
  fi
  if [ -n "$PB_SOCKS_PORT" ]; then
    networksetup -setsocksfirewallproxy "$svc" "$PB_HOST" "$PB_SOCKS_PORT"
  else
    networksetup -setsocksfirewallproxystate "$svc" off
  fi
  networksetup -setproxybypassdomains "$svc" {{BYPASS}}
}

# 检查设置是否真的写进去了（没有管理员权限时 networksetup 可能只打印提示）
verify() {
  svc=$1
  if [ "$PB_MODE" = "pac" ]; then
    [ "$(field "$(networksetup -getautoproxyurl "$svc")" URL)" = "$PB_PAC_URL" ]
  elif [ -n "$PB_HTTP_PORT" ]; then
    out=$(networksetup -getwebproxy "$svc")
    [ "$(field "$out" Enabled)" = "Yes" ] && [ "$(field "$out" Server)" = "$PB_HOST" ]
  else
    out=$(networksetup -getsocksfirewallproxy "$svc")
    [ "$(field "$out" Enabled)" = "Yes" ] && [ "$(field "$out" Server)" = "$PB_HOST" ]
  fi
}

ok=0
failed=0
services=$(list_services)
if [ -z "$services" ]; then
  echo "没有找到可用的网络服务。"
  exit 1
fi
set -f
IFS='
'
for svc in $services; do
  apply "$svc" >/dev/null 2>&1
  if verify "$svc"; then
    echo "✓ $svc"
    ok=$((ok + 1))
  else
    echo "✗ $svc"
    failed=$((failed + 1))
  fi
done
unset IFS
set +f

echo
if [ "$ok" -eq 0 ]; then
  echo "代理没有设置成功，可能需要管理员权限。请改用："
  echo "  curl -fsSL $PB_SELF_URL | sudo sh"
  exit 1
fi

if [ "$PB_MODE" = "pac" ]; then
  echo "已设置自动代理（PAC）：$PB_PAC_URL"
else
  [ -n "$PB_HTTP_PORT" ] && echo "已设置 HTTP / HTTPS 代理：$PB_HOST:$PB_HTTP_PORT"
  [ -n "$PB_SOCKS_PORT" ] && echo "已设置 SOCKS5 代理：$PB_HOST:$PB_SOCKS_PORT"
fi
[ "$failed" -gt 0 ] && echo "有 $failed 个网络服务没有设置成功，可以用 sudo 重新运行。"

echo
echo "终端里的命令行工具不读系统代理，需要的话执行："
if [ -n "$PB_HTTP_PORT" ]; then
  echo "  export http_proxy=http://$PB_HOST:$PB_HTTP_PORT https_proxy=http://$PB_HOST:$PB_HTTP_PORT"
fi
if [ -n "$PB_SOCKS_PORT" ]; then
  echo "  export all_proxy=socks5h://$PB_HOST:$PB_SOCKS_PORT"
fi
echo
echo "取消代理：$PB_OFF_COMMAND"
