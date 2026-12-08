# shellcheck shell=sh
# Shadowsocks 选择器经实际 PTY 驱动 并核对选中项到配置事务及导出的结果
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
t_load common environment state core model policy txn report client snell singbox sbhealth manager tui

PM="$T_ROOT/bin/proxy-manager"
if ! mk_elf_stub "$T_TMP/probe" "probe"; then
    t_skip "ELF 桩只支持 x86_64"
    t_done
    exit $?
fi
# shellcheck source=tests/sb_common.sh
. "$(dirname "$0")/sb_common.sh"
new_s ss-tui
assert_ok "装入隔离 Core" "$PM" sing-box install
export LC_ALL=C.UTF-8 TERM=xterm
APM_TUI_REFRESH=0
export APM_TUI_REFRESH

INST="$(state_instances_dir)/Shadowsocks-01.conf"
CFG="$A/etc/sing-box/config.json"
K16=AAAAAAAAAAAAAAAAAAAAAA==
K32=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
snapshot() { sha256sum "$CFG" "$INST" 2>/dev/null; }
assert_methods() {
    for method in $SB_SS_METHODS; do
        assert_contains "$1 可选 $method" "$2" "$method"
    done
}
assert_config() {
    assert_eq "$1 实例 method" "$2" "$(kv_get "$INST" credential.method)"
    assert_ok "$1 密钥符合所选方式" _sb_valid_secret "$(_sb_secret_kind shadowsocks "$2")" "$(kv_get "$INST" credential.password)"
    assert_contains "$1 服务端配置" "$(cat "$CFG")" "\"method\": \"$2\""
    assert_eq "$1 客户端导出的 method 与密钥匹配"         "$(sed -n '/"method":\|"password":/p' "$CFG" | sed 's/^ *//; s/,$//')"         "$("$PM" sing-box export Shadowsocks-01 sing-box 2>/dev/null | sed -n '/"method":\|"password":/p' | sed 's/^ *//; s/,$//')"
}

# 与真实业务入口相同的无 ANSI 编号回退 可重复注入异常而无需等待终端
pipe_run() { printf '%b' "$1" | ( TERM=dumb; export TERM; tui_run ) 2>&1; }
B=$(snapshot)
OUT=$(pipe_run '2\n1\n4\n21600\nunknown\n0\n0\n0\n')
assert_methods "安装编号覆盖白名单" "$OUT"
assert_contains "编号回退标记默认项" "$OUT" "1. $SB_SS_DEFAULT_METHOD（默认）"
assert_contains "无效编号重新选择" "$OUT" "输入无效"
assert_eq "安装取消不写配置" "$B" "$(snapshot)"
OUT=$(pipe_run '2\n1\n4\n21600\n2\n')
assert_contains "输入断开前进入对应密钥提示" "$OUT" "32 字节密钥"
assert_eq "密钥输入 EOF 不等同确认生成" "$B" "$(snapshot)"
OUT=$(pipe_run "2\n1\n4\n21600\n2\n$K16\n0\n0\n")
assert_contains "安装拒绝与方式不匹配的密钥" "$OUT" "32 字节密钥"
assert_not_contains "安装拒绝时不回显密钥" "$OUT" "$K16"
assert_eq "安装验证失败不写配置" "$B" "$(snapshot)"

if command -v tmux >/dev/null 2>&1; then
    mkdir -p "$A/usr/bin"
    ln -sf "$(command -v stty)" "$A/usr/bin/stty"
    TS=apmss$$
    DRV=$T_TMP/tui-ss.sh
    cat > "$DRV" <<EOF_DRIVER
stty -g > "$T_TMP/stty-before"
sh "$PM" tui
stty -g > "$T_TMP/stty-after"
printf 'PTY-DONE\\n'
sleep 30
EOF_DRIVER
    cap() { tmux capture-pane -p -t "$TS" 2>/dev/null; }
    seen() {
        local _i
        _i=0
        while [ "$_i" -lt 100 ]; do
            cap | grep -Fq -- "$1" && return 0
            sleep 0.1
            _i=$((_i + 1))
        done
        return 1
    }
    send() { tmux send-keys -t "$TS" -- "$@"; }
    step() {
        assert_ok "$1" seen "$2"
        shift 2
        send "$@"
    }
    V6=$A/proc/net/if_inet6
    HAD6=0
    if [ -e "$V6" ]; then HAD6=1; mv "$V6" "$V6.off"; fi
    tmux new-session -d -s "$TS" -x 100 -y 28 "sh $DRV"
    t_own_tmux "$TS"
    step "PTY 进入主页" "请选择：" 2 Enter
    step "PTY 进入 sing-box" "1. 添加实例" 1 Enter
    step "PTY 显示协议列表" "4. Shadowsocks" 4 Enter
    step "PTY 等待安装端口" "监听端口（留空随机选择）" 2 1 6 0 0 Enter
    assert_ok "PTY 安装默认焦点" seen "> 1. $SB_SS_DEFAULT_METHOD（默认）"
    assert_methods "PTY 安装列表" "$(cap)"
    assert_ok "PTY 无 IPv6 提示在选择页仍可见" seen "内核没有启用 IPv6，实例只监听 IPv4"
    [ "$HAD6" != 1 ] || mv "$V6.off" "$V6"
    send Escape
    step "PTY 安装 Esc 回到管理页" "1. 添加实例" 1 Enter
    assert_eq "PTY 安装 Esc 不写入" "$B" "$(snapshot)"
    step "PTY 重新进入 Shadowsocks 添加" "4. Shadowsocks" 4 Enter
    step "PTY 重新输入安装端口" "监听端口（留空随机选择）" 2 1 6 0 0 Enter
    step "PTY 数字键移动焦点" "Esc 返回" 3
    step "PTY 数字 3 选中第三项" "> 3. 2022-blake3-chacha20-poly1305" 1
    step "PTY Down 选中第二项" "Esc 返回" Down
    step "PTY 当前焦点为第二项" "> 2. 2022-blake3-aes-256-gcm" Up
    step "PTY Up 回到默认项" "> 1. $SB_SS_DEFAULT_METHOD（默认）" Down Enter
    step "PTY Enter 接续 32 字节密钥" "32 字节密钥" "$K32" Enter
    assert_ok "PTY 安装成功" seen "已添加实例 Shadowsocks-01"
    step "PTY 安装结果可阅读" "按回车返回" Enter
    assert_ok "设置隔离客户端导出地址" "$PM" sing-box endpoint Shadowsocks-01 set 127.0.0.1 21600
    assert_config "安装选择" 2022-blake3-aes-256-gcm
    B=$(snapshot)
    R=$(count_calls restart)
    step "PTY 回到 sing-box 管理" "1. 管理 Shadowsocks-01" 1 Enter
    step "PTY 进入已有实例" "3. 修改 method 与密钥" 3 Enter
    assert_ok "PTY 修改默认焦点为当前方式" seen "> 2. 2022-blake3-aes-256-gcm（当前配置）"
    assert_methods "PTY 修改列表" "$(cap)"
    send Escape
    assert_ok "PTY Esc 回到实例页" seen "3. 修改 method 与密钥"
    assert_eq "Esc 取消没有写入" "$B" "$(snapshot)"
    send 3 Enter
    step "PTY 回车确认原方式" "> 2. 2022-blake3-aes-256-gcm（当前配置）" Enter
    step "PTY 提供保留现有密钥" "0. 保留现有密钥并返回" 0 Enter
    step "PTY 保留后回到实例页" "3. 修改 method 与密钥" 3 Enter
    assert_eq "保留原方式和密钥没有写入" "$B" "$(snapshot)"
    assert_eq "取消与保留均未触发重启" "$R" "$(count_calls restart)"
    step "PTY 从当前方式上移" "> 2. 2022-blake3-aes-256-gcm（当前配置）" Up
    step "PTY 改选 16 字节方式" "> 1. $SB_SS_DEFAULT_METHOD" Enter
    step "PTY 使用与原方式不同长度的新密钥" "16 字节密钥" "$K16" Enter
    assert_ok "PTY 修改完成" seen "method 已更新为"
    step "PTY 修改结果可阅读" "按回车返回" Enter
    assert_config "修改切换" "$SB_SS_DEFAULT_METHOD"
    step "PTY 返回 sing-box" "3. 修改 method 与密钥" 0 Enter
    step "PTY 返回主页" "1. 管理 Shadowsocks-01" 0 Enter
    step "PTY 退出管理器" "Alpine Proxy Manager" 0 Enter
    assert_ok "PTY 管理器正常退出" seen PTY-DONE
    assert_ok "PTY 恢复终端状态" cmp "$T_TMP/stty-before" "$T_TMP/stty-after"
    tmux kill-session -t "$TS" 2>/dev/null
else
    t_skip "缺少 tmux PTY 仅运行编号与事务用例"
    pipe_run "2\n1\n4\n21600\n1\n$K16\n0\n0\n" >/dev/null
    assert_ok "设置编号安装实例导出地址" "$PM" sing-box endpoint Shadowsocks-01 set 127.0.0.1 21600
fi

B=$(snapshot)
OUT=$(pipe_run '2\n1\n3\n0\n0\n0\n0\n')
assert_methods "修改编号覆盖白名单" "$OUT"
assert_contains "编号回退标记当前项" "$OUT" "1. $SB_SS_DEFAULT_METHOD（当前配置）"
assert_eq "编号取消修改未写入" "$B" "$(snapshot)"
OUT=$(pipe_run "2\n1\n3\n2\n$K16\n0\n0\n0\n")
assert_contains "修改拒绝不匹配密钥" "$OUT" "从标准输入读取的密钥不符合"
assert_eq "修改密钥校验失败时保留原状" "$B" "$(snapshot)"
printf '%s\n' aes-128-gcm > "$K/check_reject_text"
OUT=$(pipe_run '2\n1\n3\n4\n\n0\n0\n0\n')
assert_contains "编号修改保留 Core check" "$OUT" "未通过 sing-box check"
assert_eq "Core 校验失败保留旧配置和凭据" "$B" "$(snapshot)"
rm -f "$K/check_reject_text"
R=$(count_calls restart)
printf '%s\n' aes-128-gcm > "$K/fail_method-sing-box"
OUT=$(pipe_run '2\n1\n3\n4\n\n0\n0\n0\n')
rm -f "$K/fail_method-sing-box"
assert_contains "重启失败后提示恢复" "$OUT" "已恢复旧配置并验证 sing-box 正常运行"
assert_eq "重启失败恢复旧实例和配置" "$B" "$(snapshot)"
assert_eq "重启失败确实尝试应用和恢复" "$((R + 2))" "$(count_calls restart)"
assert_eq "重启失败后原服务仍在运行" started "$(cat "$K/state-sing-box")"
OUT=$(pipe_run '2\n1\n3\n4\n\n0\n0\n0\n')
assert_config "编号切换传统方法及自动生成密钥" aes-128-gcm
B=$(snapshot)
OUT=$(pipe_run '2\n1\n3\n4\n1\n\n0\n0\n0\n')
assert_config "保留方式时仍可显式轮换" aes-128-gcm
assert_fail "显式轮换后配置与旧密钥不同" test "$B" = "$(snapshot)"
assert_eq "修改后服务保持运行" started "$(cat "$K/state-sing-box")"
t_done
