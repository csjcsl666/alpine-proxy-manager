#!/bin/sh
# shellcheck shell=sh
# V120-002 / V120-003 / V120-004 / V120-005 独立验收整改专项回归测试
. "$(dirname "$0")/lib.sh"
t_load common environment state core model policy txn report client snell singbox sbhealth lowmem resource resource_singbox tui

PM="$T_ROOT/bin/proxy-manager"
if ! mk_elf_stub "$T_TMP/probe" "probe"; then
    t_skip "ELF 桩只支持 x86_64, test_v120_batch1.sh 全部跳过"
    t_done
    exit $?
fi
# shellcheck source=tests/sb_common.sh
. "$(dirname "$0")/sb_common.sh"
export APM_TUI_ANSI=0
T() { printf '%b' "$1" | ( tui_run ) 2>&1; }

# ---- V120-003: Snell 服务端配置与客户端分享配置职责分离 + 独立 host/port 覆盖 ----
new_s v120_003
"$PM" snell install --port 20000 --psk-stdin >/dev/null 2>&1 <<EOF
TuiSnellPskNotSecret0123456789ab
EOF
SC0=$(cksum < "$A/etc/snell/snell-server.conf")

# 1. set-host 仅设置地址，不写 port，不改服务端配置，不重启
"$PM" snell endpoint set-host edge.example.com >/dev/null 2>&1
assert_eq "set-host 成功" 0 $?
assert_eq "set-host 不写 public.port" "" "$(sed -n 's/^public.port=//p' "$A/etc/alpine-proxy-manager/snell-endpoint.conf")"
assert_eq "set-host 写入 public.host" "edge.example.com" "$(sed -n 's/^public.host=//p' "$A/etc/alpine-proxy-manager/snell-endpoint.conf")"
out=$("$PM" snell endpoint show 2>&1)
assert_contains "show 显示手动地址" "$out" "edge.example.com（手动覆盖）"
assert_contains "show 显示端口自动继承" "$out" "自动继承实际入口"
assert_eq "set-host 不改服务端配置" "$SC0" "$(cksum < "$A/etc/snell/snell-server.conf")"
assert_eq "set-host 不重启 Snell" 0 "$(grep -c '^snell restart$' "$K/calls" 2>/dev/null || true)"

# 2. set-port 保留现有 host
"$PM" snell endpoint set-port 34567 >/dev/null 2>&1
assert_eq "set-port 成功" 0 $?
assert_eq "set-port 保留 public.host" "edge.example.com" "$(sed -n 's/^public.host=//p' "$A/etc/alpine-proxy-manager/snell-endpoint.conf")"
assert_eq "set-port 写入 public.port" "34567" "$(sed -n 's/^public.port=//p' "$A/etc/alpine-proxy-manager/snell-endpoint.conf")"
out=$("$PM" snell endpoint show 2>&1)
assert_contains "show 显示完整手动覆盖" "$out" "edge.example.com:34567"
assert_contains "show 显示双方来源" "$out" "地址来源：手动覆盖 | 端口来源：手动覆盖"

# 3. clear-host 仅清除地址，保留手动端口
"$PM" snell endpoint clear-host >/dev/null 2>&1
assert_eq "clear-host 成功" 0 $?
assert_eq "clear-host 清除 public.host" "" "$(sed -n 's/^public.host=//p' "$A/etc/alpine-proxy-manager/snell-endpoint.conf")"
assert_eq "clear-host 保留 public.port" "34567" "$(sed -n 's/^public.port=//p' "$A/etc/alpine-proxy-manager/snell-endpoint.conf")"
out=$("$PM" snell endpoint show 2>&1)
assert_contains "show 显示地址自动查询" "$out" "自动（按需查询）"
assert_contains "show 显示手动端口" "$out" "34567（手动覆盖）"

# 4. clear-port 后两者皆空，文件自动删除
"$PM" snell endpoint clear-port >/dev/null 2>&1
assert_eq "clear-port 成功" 0 $?
assert_fail "clear-port 删除空端点文件" test -e "$A/etc/alpine-proxy-manager/snell-endpoint.conf"

# 5. 非法参数拒绝
"$PM" snell endpoint set-host 0.0.0.0 >/dev/null 2>&1
assert_eq "set-host 拒绝 0.0.0.0" 2 $?
"$PM" snell endpoint set-port 70000 >/dev/null 2>&1
assert_eq "set-port 拒绝越界端口" 2 $?

# 6. TUI 菜单检查：服务端配置去重且改名，分享配置具备独立选项
out=$(T '1\n3\n0\n0\n0\n')
assert_contains "服务端配置标题" "$out" "Snell 服务端配置"
assert_not_contains "服务端配置不包含重复的修改实例名称" "$out" "修改实例名称"
out=$(T '1\n4\n0\n0\n0\n')
assert_contains "分享配置含设置地址" "$out" "设置客户端连接地址（手动覆盖）"
assert_contains "分享配置含设置端口" "$out" "设置客户端连接端口（手动覆盖）"
assert_contains "分享配置含恢复地址" "$out" "恢复地址为自动配置"
assert_contains "分享配置含恢复端口" "$out" "恢复端口为自动继承"

# ---- V120-005: 缺少 prlimit 时 blocker 不再硬阻断，notice 说明自动安装 ----
EMPTY_BIN="$T_TMP/empty_bin"
mkdir -p "$EMPTY_BIN"
out=$(
    # shellcheck disable=SC2317,SC2329
    env_probe_memory() { ENV_MEM_LIMIT=$((128 * 1048576)); }
    # shellcheck disable=SC2317,SC2329
    _rsb_core_backoff_ok() { return 0; }
    b=$(PATH="$EMPTY_BIN" resource_adapter_singbox_dynamic_blocker)
    printf 'BLOCKER=[%s]\n' "$b"
    PATH="$EMPTY_BIN" resource_control_notice
)
assert_contains "V120-005 缺少 prlimit 不再硬阻断" "$out" "BLOCKER=[]"
assert_contains "V120-005 notice 说明确认后自动安装" "$out" "确认启用后将自动尝试安装"

t_done
