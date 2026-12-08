# shellcheck shell=sh
# V110-004: 资源管理与 ECN 页面按同一规范在真实终端里核对 行数 列宽 分页 Esc 返回与终端恢复
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
t_load common environment state core model policy txn report client snell singbox sbhealth manager lowmem ecn resource resource_singbox tui

PM="$T_ROOT/bin/proxy-manager"
if ! command -v tmux >/dev/null 2>&1; then
    t_skip "缺少 tmux 无法做 PTY 核对"
    t_done
    exit $?
fi
A=$T_TMP/sys
mk_sysroot "$A" alpine
mkdir -p "$A/proc/sys/net/ipv4" "$A/run" "$A/usr/bin"
ln -sf "$(command -v stty)" "$A/usr/bin/stty"
printf '2\n' > "$A/proc/sys/net/ipv4/tcp_ecn"
printf '1\n' > "$A/proc/sys/net/ipv4/tcp_ecn_fallback"
cat > "$T_TMP/ss" <<'EOS'
#!/bin/sh
printf '0 0 10.0.0.2:40000 203.0.113.5:443\n\t cubic ecn\n'
EOS
chmod +x "$T_TMP/ss"
export APM_SYSROOT="$A" APM_SS="$T_TMP/ss" APM_EUID=0 LC_ALL=C.UTF-8 TERM=xterm APM_TUI_REFRESH=0

# 显示列宽: 非 ASCII 字符按 2 列
widest() {
    LC_ALL=C awk '{ s = $0; n = gsub(/[^\001-\177]/, "", s); w = length(s) + int(n * 2 / 3 + 0.5); if (w > m) m = w } END { print m + 0 }'
}
for f in "ecn_status" "ecn_help" "resource_status" "resource_help"; do
    W=$($f 2>&1 | widest)
    assert_ok "$f 每行不超过 80 列 (实际 $W)" test "$W" -le 80
done

TS=apm110$$
DRV=$T_TMP/drv.sh
cat > "$DRV" <<EOF_DRIVER
stty -g > "$T_TMP/stty-before"
sh "$PM" tui
stty -g > "$T_TMP/stty-after"
printf 'PTY-DONE\\n'
sleep 60
EOF_DRIVER
cap() { tmux capture-pane -p -t "$TS" 2>/dev/null; }
seen() {
    local _i
    _i=0
    while [ "$_i" -lt 150 ]; do
        cap | grep -Fq -- "$1" && return 0
        sleep 0.1
        _i=$((_i + 1))
    done
    return 1
}
send() { tmux send-keys -t "$TS" -- "$@"; }
step() { # 名称 期望文本 按键...
    assert_ok "$1" seen "$2"
    shift 2
    send "$@"
}

for dim in 80x24 60x20; do
    X=${dim%x*}
    Y=${dim#*x}
    tmux new-session -d -s "$TS" -x "$X" -y "$Y" "sh $DRV"
    t_own_tmux "$TS"
    step "$dim 主菜单" "请选择：" 8 Enter
    assert_ok "$dim ECN 页与菜单同屏" seen "6. 帮助说明"
    assert_ok "$dim ECN 页标题仍可见" seen "当前模式：被动接受"
    send 6 Enter
    assert_ok "$dim ECN 帮助分页或阅读暂停" seen "回车"
    send Escape
    step "$dim Esc 返回 ECN 页" "6. 帮助说明" 0 Enter
    step "$dim 回到主菜单" "0. 退出" 7 Enter
    assert_ok "$dim 资源页与菜单同屏" seen "关闭资源管理"
    assert_ok "$dim 资源页状态仍可见" seen "当前模式："
    NUM=$(cap | sed -n 's/^\([0-9]*\)\. 详细诊断.*/\1/p' | head -n 1)
    send "${NUM:-4}" Enter
    assert_ok "$dim 诊断分页" seen "下一页"
    send Escape
    step "$dim Esc 返回资源页" "关闭资源管理" 0 Enter
    step "$dim 退出" "0. 退出" 0 Enter
    assert_ok "$dim 正常退出" seen PTY-DONE
    assert_ok "$dim 终端状态恢复" cmp "$T_TMP/stty-before" "$T_TMP/stty-after"
    tmux kill-session -t "$TS" 2>/dev/null
done
assert_eq "浏览页面不改 ECN" 2 "$(cat "$A/proc/sys/net/ipv4/tcp_ecn")"
t_done
