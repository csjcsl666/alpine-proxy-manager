# shellcheck shell=sh
# shellcheck disable=SC2317,SC2329  # 桩函数由被测代码间接调用 旧版 shellcheck 报 SC2317
# V110-001 主动连接准入控制: 任何自动流程都不得未经授权启动 active 三组独立测试 首次安装自动选择 用户手动选择 升级迁移 外加状态契约与关闭恢复
# lowmem 的系统修改在这里用桩替代 lowmem 自己的行为由 test_lowmem.sh 覆盖 这里验证 resource 在正确的时机以正确的参数调用它
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
t_load common environment state core model policy txn report client snell singbox sbhealth lowmem resource resource_singbox tui

PM="$T_ROOT/bin/proxy-manager"
if ! mk_elf_stub "$T_TMP/probe" "probe"; then
    t_skip "ELF 桩只支持 x86_64, test_resource.sh 全部跳过"
    t_done
    exit $?
fi
# shellcheck source=tests/sb_common.sh
. "$(dirname "$0")/sb_common.sh"
export APM_TUI_ANSI=0
MIB=1048576
CONF() { printf '%s/etc/alpine-proxy-manager/resource.conf' "$A"; }
LAST() { printf '%s/var/lib/alpine-proxy-manager/resource.last' "$A"; }
CONFD() { printf '%s/etc/conf.d/sing-box' "$A"; }
RLOG() { printf '%s/var/lib/alpine-proxy-manager/resource.log' "$A"; }
setkb() { # MemTotal kB
    printf 'MemTotal: %s kB\nMemFree: 1000 kB\nMemAvailable: 1000 kB\nSwapTotal: 0 kB\nSwapFree: 0 kB\n' "$1" > "$A/proc/meminfo"
    rm -f "$A/sys/fs/cgroup/memory.max"
}
# 内存档位也决定首次安装的默认 Core (D176 低于 120 MiB 用 v1.13.21 否则 v1.14.6) 模拟的发布包校验和跟着档位走
setmem() { setkb $(($1 * 1024)); if [ "$1" -lt 120 ]; then use_sha "$SHA_LOW"; else use_sha "$SHA_DEF"; fi; }
setevents() { # oom_kill max
    mkdir -p "$A/sys/fs/cgroup"
    printf '0::/\n' > "$A/proc/self/cgroup"
    printf 'low 0\nhigh 0\nmax %s\noom 0\noom_kill %s\n' "$2" "$1" > "$A/sys/fs/cgroup/memory.events"
}
# lowmem 桩: 记录调用 不改系统 状态放在文件里 (命令替换的子 shell 里也看得到)
STUBLOG=$T_TMP/stub.log
LMDIR=$T_TMP/lmstub
mkdir -p "$LMDIR"
lmreset() { rm -f "$LMDIR"/*; : > "$STUBLOG"; }
lm_enabled() { [ -f "$LMDIR/enabled" ]; }
_lm_cget() { [ -f "$LMDIR/$1" ] && cat "$LMDIR/$1"; }
_lm_daemon_running() { [ -f "$LMDIR/daemon" ]; }
lowmem_summary() { printf '桩'; }
_snell_need_root() { return 0; }
lowmem_enable() {
    local _plan _light _obs
    _plan=no; _light=no; _obs=no
    for _a in "$@"; do case $_a in --plan) _plan=yes ;; --light) _light=yes ;; --observe) _obs=yes ;; esac; done
    echo "enable $*" >> "$STUBLOG"
    if [ "$_plan" = yes ]; then echo "PLAN-OUTPUT tcp_rmem 将修改 $*"; return 0; fi
    [ ! -f "$LMDIR/fail_enable" ] || { echo "STUB enable failed"; return 1; }
    echo "STUB lowmem enable $*"
    : > "$LMDIR/enabled"
    if [ "$_obs" = yes ]; then echo off > "$LMDIR/tcp"; echo off > "$LMDIR/ssh"; echo daemon > "$LMDIR/mode"; : > "$LMDIR/daemon"
    elif [ "$_light" = yes ]; then echo on > "$LMDIR/tcp"; echo on > "$LMDIR/ssh"; echo light > "$LMDIR/mode"; rm -f "$LMDIR/daemon"
    else echo on > "$LMDIR/tcp"; echo on > "$LMDIR/ssh"; echo daemon > "$LMDIR/mode"; : > "$LMDIR/daemon"; fi
    return 0
}
lowmem_disable() {
    echo "disable" >> "$STUBLOG"
    [ ! -f "$LMDIR/fail_disable" ] || { echo "STUB disable failed"; return 1; }
    echo "STUB lowmem disable"
    rm -f "$LMDIR/enabled" "$LMDIR/daemon" "$LMDIR/tcp" "$LMDIR/ssh" "$LMDIR/mode"
    return 0
}
stubcount() { grep -c "^$1" "$STUBLOG" 2>/dev/null || true; }
# 起点: 装好 sing-box 没有任何资源管理记录 内存 MiB
ready() { # 目录 内存MiB
    new_s "$1"
    setmem "${2:-64}"
    setevents 0 0
    lmreset
    "$PM" sing-box install >/dev/null 2>&1
    rm -f "$(CONF)" "$(LAST)" "$(RLOG)"
}


# 适配层桩: 记录控制器的安装 卸载 运行状态 不碰真实服务
RLDIR=$T_TMP/rlstub
mkdir -p "$RLDIR"
rlreset() { rm -f "$RLDIR"/*; : > "$RLDIR/log"; }
resource_adapter_singbox_dynamic_enable() {
    echo "enable gc=$1 port=$2" >> "$RLDIR/log"
    [ ! -f "$RLDIR/noprlimit" ] || { apm_err "缺少 prlimit (util-linux-misc)"; return 1; }
    : > "$RLDIR/running"
    printf 'schema=1\ncontrol=effective\nstate=limited\ngc=off\nsoft=300\norig_soft=2097151\nfds=100\ncap_fd=500\nused_kib=50000\nlimit_kib=131072\nlast_event=none\nts_up=%s\nend=1\n' "$(_res_uptime_cs)" > "$RLDIR/state"
}
resource_adapter_singbox_dynamic_disable() { echo "disable" >> "$RLDIR/log"; rm -f "$RLDIR/running" "$RLDIR/state"; }
resource_adapter_singbox_dynamic_release() { echo "release" >> "$RLDIR/log"; }
resource_adapter_singbox_dynamic_running() { [ -f "$RLDIR/running" ]; }
resource_adapter_singbox_dynamic_kv() { [ -f "$RLDIR/state" ] && cat "$RLDIR/state"; }
resource_adapter_singbox_config_refresh() { echo "refresh" >> "$RLDIR/log"; }
rlcount() { _c=$(command grep -c "^$1" "$RLDIR/log" 2>/dev/null); printf '%s' "${_c:-0}"; }
kvs() { resource_status_kv | sed -n "s/^$1=//p"; }
APM_RESOURCE_AUTO=1
upt() { printf '%s 0.00\n' "$1" > "$A/proc/uptime"; }

# ======== 组一 首次安装自动选择 ========
for mb in 60 64 100 127; do
    ready a$mb "$mb"; rlreset
    resource_auto_detect install >/dev/null 2>&1
    assert_eq "首装 $mb MiB: 自动选 dynamic" dynamic "$(resource_mode)"
    assert_eq "首装 $mb MiB: 引擎是 observe" observe "$(resource_control_engine)"
    assert_eq "首装 $mb MiB: 没有安装控制器" 0 "$(rlcount enable)"
    assert_fail "首装 $mb MiB: 控制器没有运行" resource_adapter_singbox_dynamic_running
    assert_eq "首装 $mb MiB: 没有 control_confirmed" "" "$(kv_get "$(CONF)" control_confirmed)"
    assert_eq "首装 $mb MiB: kv control=observe" observe "$(kvs control)"
    # 重复的被动检测 重启式的调用 也不会升级
    resource_auto_detect passive >/dev/null 2>&1
    resource_auto_detect install >/dev/null 2>&1
    assert_eq "首装 $mb MiB: 再次检测仍无控制器" 0 "$(rlcount enable)"
    assert_eq "首装 $mb MiB: 再次检测仍 observe" observe "$(resource_control_engine)"
done
ready a_big 256; rlreset
resource_auto_detect install >/dev/null 2>&1
assert_eq "首装 256 MiB: 没有任何模式" unset "$(resource_mode)"
assert_eq "首装 256 MiB: 没有控制器" 0 "$(rlcount enable)"
assert_eq "首装 256 MiB: kv control=off" off "$(kvs control)"

# ======== 组二 用户手动选择 ========
ready m1 64; rlreset
resource_apply_mode dynamic --yes >/dev/null 2>&1
assert_eq "手选 dynamic: 模式" dynamic "$(resource_mode)"
assert_eq "手选 dynamic: 先是 observe" observe "$(resource_control_engine)"
assert_eq "手选 dynamic: 没有控制器" 0 "$(rlcount enable)"
OUT=$(resource_control active </dev/null 2>&1); RC=$?
assert_ne "非交互且没有 --yes 时拒绝启用" 0 "$RC"
assert_contains "拒绝时说明需要明确确认" "$OUT" "需要明确确认"
assert_eq "拒绝后仍 observe" observe "$(resource_control_engine)"
assert_eq "拒绝后没有控制器" 0 "$(rlcount enable)"
OUT=$(resource_control active --yes 2>&1)
assert_contains "确认前先告知会限制新连接" "$OUT" "新连接要等待"
assert_contains "告知已建立连接不受影响" "$OUT" "已建立的连接不受影响"
assert_contains "告知 prlimit 依赖" "$OUT" "util-linux-misc"
assert_eq "确认后引擎 active" active "$(resource_control_engine)"
assert_eq "确认后安装了控制器" 1 "$(rlcount enable)"
assert_ok "确认日期已记录" test -n "$(kv_get "$(CONF)" control_confirmed)"
assert_eq "kv control=effective" effective "$(kvs control)"
assert_eq "kv state=limited" limited "$(kvs state)"
assert_eq "kv 模式" dynamic "$(kvs mode)"
assert_eq "kv 引擎" active "$(kvs control_engine)"
# 缺 prlimit 时拒绝并保持 observe
ready m2 64; rlreset
resource_apply_mode dynamic --yes >/dev/null 2>&1
: > "$RLDIR/noprlimit"
OUT=$(resource_control active --yes 2>&1); RC=$?
assert_ne "缺 prlimit 时启用失败" 0 "$RC"
assert_contains "提示缺少 prlimit" "$OUT" "prlimit"
assert_eq "缺 prlimit 后保持 observe" observe "$(resource_control_engine)"
assert_eq "缺 prlimit 后没有确认记录" "" "$(kv_get "$(CONF)" control_confirmed)"
assert_fail "缺 prlimit 后控制器没有运行" resource_adapter_singbox_dynamic_running
# 静态与关闭模式没有控制器 控制命令被拒绝
ready m3 64; rlreset
resource_apply_mode fixed --yes >/dev/null 2>&1
assert_eq "fixed: 没有控制引擎" "" "$(kv_get "$(CONF)" control_engine)"
OUT=$(resource_control active --yes 2>&1); RC=$?
assert_ne "fixed 下不能启用主动控制" 0 "$RC"
assert_eq "fixed 下没有控制器" 0 "$(rlcount enable)"
# 模式之间切换: 离开 dynamic 就卸载 回到 dynamic 又是 observe
ready m4 64; rlreset
resource_apply_mode dynamic --yes >/dev/null 2>&1
resource_control active --yes >/dev/null 2>&1
assert_eq "切换前控制器在运行" 1 "$(rlcount enable)"
resource_apply_mode fixed --yes >/dev/null 2>&1
assert_fail "切到 fixed 后控制器已停" resource_adapter_singbox_dynamic_running
assert_eq "切到 fixed 后引擎被清除" "" "$(kv_get "$(CONF)" control_engine)"
resource_apply_mode dynamic --yes >/dev/null 2>&1
assert_eq "再回 dynamic 是 observe" observe "$(resource_control_engine)"
assert_fail "再回 dynamic 没有自动恢复控制器" resource_adapter_singbox_dynamic_running
resource_control active --yes >/dev/null 2>&1
resource_apply_mode off >/dev/null 2>&1
assert_fail "关闭后控制器已停" resource_adapter_singbox_dynamic_running
assert_eq "关闭后引擎被清除" "" "$(kv_get "$(CONF)" control_engine)"
assert_eq "kv 关闭后 control=off" off "$(kvs control)"
# 主动 -> 观察 恢复原始限制
ready m5 64; rlreset
resource_apply_mode dynamic --yes >/dev/null 2>&1
resource_control active --yes >/dev/null 2>&1
resource_control observe >/dev/null 2>&1
assert_eq "切回 observe: 引擎" observe "$(resource_control_engine)"
assert_fail "切回 observe: 控制器已停" resource_adapter_singbox_dynamic_running
assert_ok "切回 observe: 调用了卸载与恢复" test "$(rlcount disable)" -ge 1
assert_eq "切回 observe: 确认记录已清" "" "$(kv_get "$(CONF)" control_confirmed)"
# 手动 release
resource_release >/dev/null 2>&1
assert_eq "release 调用了恢复" 1 "$(rlcount release)"

# ======== 组三 升级迁移 ========
# v1.0.0 的 schema 2 配置 mode=dynamic 没有 control_engine
ready u1 64; rlreset
mkdir -p "$(dirname "$(CONF)")"
printf 'schema=2\nmode=dynamic\ndecided_by=auto\ninit_done=yes\nfirst_detect=done\nprotection=unset\n' > "$(CONF)"
chmod 600 "$(CONF)"
assert_eq "升级: 缺少 control_engine 视为 observe" observe "$(resource_control_engine)"
resource_auto_detect passive >/dev/null 2>&1
resource_auto_detect install >/dev/null 2>&1
resource_status >/dev/null 2>&1
assert_eq "升级: 运行检测与状态后仍无控制器" 0 "$(rlcount enable)"
assert_eq "升级: kv control=observe" observe "$(kvs control)"
assert_eq "升级: 用户的 mode 没被改" dynamic "$(resource_mode)"
assert_eq "升级: decided_by 没被改" auto "$(kv_get "$(CONF)" decided_by)"
# 任何写配置的操作写出 schema 3 且不凭空写入 active
_res_set init_prompted=yes
assert_eq "升级: 写入后 schema 3" 3 "$(kv_get "$(CONF)" schema)"
assert_eq "升级: 写入后不凭空出现 active" observe "$(resource_control_engine)"
# 旧配置手工写成 active 但没有确认记录 也要核对实际服务 没有服务就显示降级而不是已生效
ready u2 64; rlreset
printf 'schema=3\nmode=dynamic\ndecided_by=user\ninit_done=yes\nfirst_detect=done\ncontrol_engine=active\ncontrol_confirmed=2026-12-06\n' > "$(CONF)"
assert_eq "active 但服务没运行: 显示降级" "degraded:service-stopped" "$(kvs control)"
assert_ne "active 但服务没运行: 不是 effective" effective "$(kvs control)"
OUT=$(resource_status 2>&1)
assert_contains "状态页提示没有生效" "$OUT" "没有真正生效"
# 控制器运行但心跳陈旧: 显示 stale
upt 5000
: > "$RLDIR/running"
printf 'schema=1\ncontrol=effective\nstate=limited\nts_up=1\nend=1\n' > "$RLDIR/state"
assert_eq "心跳陈旧: stale" stale "$(kvs control)"
# 配置被改成没有主动控制 但控制器服务仍在运行 状态不一致必须如实显示
_res_set control_engine=observe
: > "$RLDIR/running"
assert_eq "配置是观察而控制器仍在运行: 显示不一致" "degraded:unexpected-controller" "$(kvs control)"
assert_contains "状态不一致时提示连接可能仍受限" "$(resource_status 2>&1)" "控制服务仍在运行，连接可能仍受限"
_res_set mode=off
OUT=$(resource_control observe 2>&1)
assert_contains "非动态模式也能停掉残留控制服务" "$OUT" "残留的控制服务已停止"
assert_fail "残留控制服务确实已停" resource_adapter_singbox_dynamic_running
_res_set mode=dynamic
: > "$RLDIR/running"
_res_set control_engine=active
# 控制器缺状态文件
rm -f "$RLDIR/state"
assert_eq "缺状态文件: degraded:no-state" "degraded:no-state" "$(kvs control)"
# 配置损坏 (无法解析的内容) 不会得到 active
ready u3 64; rlreset
printf '\001\002garbage\nmode=dynamic\ncontrol_engine=acti\n' > "$(CONF)"
assert_ne "损坏配置不会得到 active" active "$(resource_control_engine)"
assert_eq "损坏配置没有控制器" 0 "$(rlcount enable)"
# 配置缺失
ready u4 64; rlreset
assert_eq "配置缺失: observe" observe "$(resource_control_engine)"
assert_eq "配置缺失: kv control=off" off "$(kvs control)"
# 从 dynamic 的 observe 状态重新应用 (resource recover / 再次选择同一模式) 不升级
ready u5 64; rlreset
resource_apply_mode dynamic --yes >/dev/null 2>&1
resource_apply_mode dynamic --yes >/dev/null 2>&1
assert_eq "重复选择 dynamic 不升级" 0 "$(rlcount enable)"

# ======== GC 辅助与调试监听 ========
ready g1 64; rlreset
resource_apply_mode dynamic --yes >/dev/null 2>&1
assert_eq "默认 GC 关闭" off "$(resource_gc_mode)"
assert_fail "默认没有调试监听" resource_debug_listen
OUT=$(resource_gc enable 2>&1)
assert_eq "启用后 GC auto" auto "$(resource_gc_mode)"
L=$(resource_debug_listen)
case $L in 127.0.0.1:[0-9]*) t_pass "监听只绑定 127.0.0.1 ($L)" ;; *) t_fail "监听地址不是回环" "$L" ;; esac
assert_contains "提示需要重新加载或重启" "$OUT" "重新加载或重启"
assert_contains "提示无认证" "$OUT" "没有认证"
assert_eq "启用写了配置 没有重启" 1 "$(rlcount refresh)"
resource_gc disable >/dev/null 2>&1
assert_fail "关闭后没有调试监听" resource_debug_listen

# ======== 配置生成 默认输出不变 ========
ready c1 64
G0=$(sb_generate_config "$A/var/lib/alpine-proxy-manager/instances" 2>/dev/null); EX0=$(_sb_experimental "" )
assert_eq "GC 关闭时 experimental 合并输出为空" "" "$EX0"
_res_set mode=dynamic gc=auto dbg_port=23456
EX1=$(_sb_experimental "")
assert_contains "开启时含回环监听" "$EX1" '"listen": "127.0.0.1:23456"'
assert_fail "不含 0.0.0.0" sh -c "printf '%s' '$EX1' | grep -q '0.0.0.0'"
if command -v python3 >/dev/null 2>&1; then
    printf '{%s}' "${EX1#,}" | python3 -c 'import sys,json; json.load(sys.stdin)'
    assert_eq "合并输出是合法 JSON" 0 "$?"
else
    t_skip "没有 python3 跳过 JSON 语法校验"
fi
_res_set gc=off dbg_port=


# ======== 离开动态模式后 GC 设置与调试监听一并清除 ========
for to in off fixed; do
    ready g_$to 64; rlreset
    resource_apply_mode dynamic --yes >/dev/null 2>&1
    resource_gc enable >/dev/null 2>&1
    OUT=$(resource_apply_mode $to --yes 2>&1)
    assert_eq "切到 $to: GC 记录已清除" off "$(resource_gc_mode)"
    assert_eq "切到 $to: 端口记录已清除" "" "$(kv_get "$(CONF)" dbg_port)"
    assert_fail "切到 $to: 配置不再生成调试监听" resource_debug_listen
    assert_eq "切到 $to: 重新写过 Core 配置" 2 "$(rlcount refresh)"
    assert_contains "切到 $to: 说明要重启才关闭监听" "$OUT" "APM 不会自动重启"
    resource_apply_mode dynamic --yes >/dev/null 2>&1
    assert_eq "切回 dynamic: GC 默认仍关闭" off "$(resource_gc_mode)"
done
ready g_rec 64; rlreset
resource_apply_mode dynamic --yes >/dev/null 2>&1
resource_gc enable >/dev/null 2>&1
resource_recover >/dev/null 2>&1
assert_eq "recover 后 GC 记录已清除" off "$(resource_gc_mode)"
# 记录里残留 gc=auto 但模式不是动态时 (手工编辑或旧数据) 也不生成监听
_res_set mode=off gc=auto dbg_port=23456
assert_fail "非动态模式即使记录残留也不生成监听" resource_debug_listen

# ======== 卸载 sing-box 一并移除控制器 授权失效 ========
ready un1 64; rlreset
resource_apply_mode dynamic --yes >/dev/null 2>&1
resource_control active --yes >/dev/null 2>&1
"$PM" sing-box version >/dev/null 2>&1
singbox_uninstall >/dev/null 2>&1
assert_ok "卸载 sing-box: 调用了控制器移除" test "$(rlcount disable)" -ge 1
assert_fail "卸载 sing-box: 控制器不再运行" resource_adapter_singbox_dynamic_running
assert_eq "卸载 sing-box: 引擎回到 observe" observe "$(resource_control_engine)"

# ======== 切换失败不得残留授权: 之后的 GC 开关不能装上控制器 ========
ready swfail 64
rlreset
resource_apply_mode dynamic >/dev/null 2>&1
resource_control active --yes >/dev/null 2>&1
assert_eq "切换失败用例: 起点为 active" active "$(resource_control_engine)"
mkdir -p "$(dirname "$(CONFD)")"
printf 'export GOMEMLIMIT=40MiB\n' > "$(CONFD)"
assert_fail "管理员已设 GOMEMLIMIT 时切到静态失败" resource_apply_mode fixed --yes
assert_not_contains "失败后不残留主动授权" "$(cat "$(CONF)")" "control_engine=active"
: > "$RLDIR/log"
resource_gc disable >/dev/null 2>&1
assert_eq "失败后 gc disable 不启动控制器" 0 "$(rlcount enable)"
_res_set control_engine=active
resource_gc disable >/dev/null 2>&1
assert_eq "非动态模式下即使记录残留也不启动控制器" 0 "$(rlcount enable)"

# ======== 真实适配函数: 从未接管过就不动任何限制 ========
( . "$T_ROOT/lib/resource_singbox.sh"
  new_s noctl >/dev/null 2>&1
  # shellcheck disable=SC2329  # 由 disable 间接调用 (断言它没有被调用)
  resource_adapter_singbox_dynamic_release() { echo release >> "$T_TMP/noctl.log"; }
  : > "$T_TMP/noctl.log"
  resource_adapter_singbox_dynamic_disable >/dev/null 2>&1
  [ ! -s "$T_TMP/noctl.log" ] )
assert_eq "没有控制器服务与原始记录时 disable 不执行 release" 0 "$?"

# ======== 卸载 APM 时移除调试监听 (安装器函数) ========
# shellcheck disable=SC2030,SC2031,SC2329  # 子 shell 内替换 say err 并读取测试目录 函数由 eval 出来的安装器代码间接调用
( eval "$(sed -n '/^remove_debug_listen() {/,/^}/p' "$T_ROOT/install.sh")"
  say() { :; }; err() { echo err >> "$T_TMP/rdl.log"; }
  SYSROOT=$T_TMP/rdl; LIB=$T_TMP/rdl/lib
  mkdir -p "$SYSROOT/etc/alpine-proxy-manager" "$LIB/current/bin"
  printf '#!/bin/sh\necho "$*" >> "%s"\n' "$T_TMP/rdl.log" > "$LIB/current/bin/proxy-manager"; chmod +x "$LIB/current/bin/proxy-manager"
  : > "$T_TMP/rdl.log"
  echo gc=off > "$SYSROOT/etc/alpine-proxy-manager/resource.conf"; remove_debug_listen
  [ ! -s "$T_TMP/rdl.log" ] || exit 1
  echo gc=auto > "$SYSROOT/etc/alpine-proxy-manager/resource.conf"; remove_debug_listen
  [ "$(cat "$T_TMP/rdl.log")" = "resource gc disable" ] )
assert_eq "卸载 APM 时仅在 GC 开启时调用 resource gc disable" 0 "$?"

t_done
