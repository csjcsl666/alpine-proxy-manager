# shellcheck shell=sh
# 资源管理 (APM 自身功能 公共层与 Core 适配层): 首次安装按内存决定 一次性初始选择 动态与静态模式 安全切换 持久选择 TUI 入口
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

# ---- 档位分类与首次安装策略 (按字节 不是档位标签) ----
tier_case() { assert_eq "$1 MiB -> $2" "$2" "$(resource_tier $(($1 * MIB)))"; }
tier_case 62 64; tier_case 64 64; tier_case 72 64
tier_case 73 128; tier_case 128 128; tier_case 160 128
tier_case 161 256; tier_case 256 256; tier_case 320 256
tier_case 321 512; tier_case 512 512; tier_case 640 512
tier_case 641 1024; tier_case 1024 1024; tier_case 8192 1024
assert_eq "空值" unknown "$(resource_tier "")"
assert_eq "零" unknown "$(resource_tier 0)"
assert_eq "非数字" unknown "$(resource_tier abc)"
assert_ok "64 需要保护" resource_tier_protects 64
assert_ok "128 需要保护" resource_tier_protects 128
assert_fail "256 只监控" resource_tier_protects 256
assert_not_contains "V110-002: 默认页不含研究与模拟备注" "$(resource_status 2>&1)" "模拟"
pol_case() { assert_eq "$2" "$3" "$(resource_first_policy "$1")"; }
pol_case $((60 * MIB - 1)) "59.999 MiB 小于 60 MiB 不启用" unsupported
pol_case $((59 * MIB)) "59 MiB 不启用" unsupported
pol_case $((32 * MIB)) "32 MiB 不启用" unsupported
pol_case $((60 * MIB)) "恰好 60 MiB 自动动态" dynamic
pol_case $((61 * MIB)) "61 MiB 自动动态" dynamic
pol_case $((62 * MIB)) "62 MiB 自动动态" dynamic
pol_case $((64 * MIB)) "64 MiB 自动动态" dynamic
pol_case $((100 * MIB)) "100 MiB 自动动态" dynamic
pol_case $((122 * MIB)) "122 MiB (标称 128 MB 常见值) 自动动态" dynamic
pol_case $((127 * MIB + 1023 * 1024)) "127.999 MiB 自动动态" dynamic
pol_case $((128 * MIB - 1)) "128 MiB 少 1 字节 自动动态" dynamic
pol_case $((128 * MIB)) "恰好 128 MiB 不自动" none
pol_case $((256 * MIB)) "256 MiB 不自动" none
pol_case $((4096 * MIB)) "4 GiB 不自动" none
pol_case "" "空值未知" unknown
pol_case 0 "零未知" unknown
pol_case abc "非数字未知" unknown
assert_eq "64 MiB 静态上限 40" 40 "$(resource_adapter_singbox_fixed_mib 64 $((64 * MIB)))"
assert_eq "62 MiB (64 档) 静态上限 38" 38 "$(resource_adapter_singbox_fixed_mib 64 $((62 * MIB)))"
assert_eq "128 MiB 静态上限 89" 89 "$(resource_adapter_singbox_fixed_mib 128 $((128 * MIB)))"
assert_eq "256 MiB 不设比例" "" "$(resource_adapter_singbox_fixed_mib 256 $((256 * MIB)))"
assert_eq "1 GiB 不设比例" "" "$(resource_adapter_singbox_fixed_mib 1024 $((1024 * MIB)))"

# ---- 适配层发现 ----
ready r1
resource_scan_cores
assert_eq "受支持的 Core" singbox "$RES_PRESENT"
assert_eq "没有不支持的 Core" "" "$RES_UNSUPPORTED"
"$PM" snell install --port 20000 --psk-stdin >/dev/null 2>&1 <<EOF
ResourceSnellPskNotSecret0123456789
EOF
resource_scan_cores
assert_eq "Snell 暂不支持" snell "$RES_UNSUPPORTED"
assert_eq "sing-box 仍受支持" singbox "$RES_PRESENT"
OUT=$(resource_status 2>&1)
assert_contains "状态明确说 Snell 暂不支持" "$OUT" "暂不支持：Snell"
assert_contains "说明只适配 sing-box" "$OUT" "资源管理只适配 sing-box"
assert_not_contains "默认页不含开发计划" "$OUT" "后续"
assert_contains "帮助里列出不监控的项目" "$(resource_help)" "不监控 CPU、重传率和连接数趋势"

# ---- 首次安装 (Core 安装后的首次检测 只执行一次) ----
APM_RESOURCE_AUTO=1
# 64 到 128 MiB: 自动开启动态
for mb in 60 61 62 64 100 122 127; do
    ready f$mb "$mb"
    OUT=$(resource_auto_detect install 2>&1)
    assert_contains "$mb MiB: 提示已自动开启动态" "$OUT" "已自动开启动态资源管理"
    assert_contains "$mb MiB: 提示可切换或关闭" "$OUT" "切换为静态或关闭"
    assert_eq "$mb MiB: 模式是 dynamic" dynamic "$(resource_mode)"
    assert_eq "$mb MiB: 来源是自动" auto "$(kv_get "$(CONF)" decided_by)"
    assert_eq "$mb MiB: 首次选择已完成" yes "$(kv_get "$(CONF)" init_done)"
    assert_eq "$mb MiB: 只调用了观察模式" "enable --observe" "$(cat "$STUBLOG")"
    assert_eq "$mb MiB: 没有开启保护" unset "$(resource_protection)"
    assert_fail "$mb MiB: 没有写内存封顶" test -e "$(CONFD)"
    assert_fail "$mb MiB: 不是待选择" resource_pending_choice
done
# 恰好 128 MiB 与更大: 不自动开启任何模式
for mb in 128 256 2048; do
    ready g$mb "$mb"
    OUT=$(resource_auto_detect install 2>&1)
    assert_contains "$mb MiB: 提示尚未选择" "$OUT" "尚未选择"
    assert_eq "$mb MiB: 模式 unset" unset "$(resource_mode)"
    assert_eq "$mb MiB: 没有调用 lowmem" 0 "$(grep -c . "$STUBLOG")"
    assert_fail "$mb MiB: 没有写内存封顶" test -e "$(CONFD)"
    assert_ok "$mb MiB: 待初始选择" resource_pending_choice
    assert_eq "$mb MiB: 首次检测已记录" "done" "$(kv_get "$(CONF)" first_detect)"
done
# 小于 64 MiB: 不启用 提示低于支持档位
ready h59 59
OUT=$(resource_auto_detect install 2>&1)
assert_contains "59 MiB: 提示低于支持档位" "$OUT" "低于当前支持档位 (60 MiB)"
assert_eq "59 MiB: 模式 unset" unset "$(resource_mode)"
assert_eq "59 MiB: 没有调用 lowmem" 0 "$(grep -c . "$STUBLOG")"
assert_fail "59 MiB: 不进入待选择" resource_pending_choice
# 手动覆盖: 低于 60 MiB 也能手动开启 但必须看到风险警告并确认
OUT=$(resource_apply_mode dynamic 2>&1)
assert_eq "59 MiB: 手动选择动态没有确认时被拒绝" 1 $?
assert_contains "59 MiB: 显示风险警告" "$OUT" "风险警告"
assert_contains "59 MiB: 要求确认" "$OUT" "需要确认风险"
assert_eq "59 MiB: 拒绝时没有改动" 0 "$(grep -c . "$STUBLOG")"
assert_eq "59 MiB: 拒绝时模式不变" unset "$(resource_mode)"
OUT=$(resource_apply_mode dynamic --yes 2>&1)
assert_eq "59 MiB: 确认后手动开启动态成功" 0 $?
assert_eq "59 MiB: 模式 dynamic" dynamic "$(resource_mode)"
assert_eq "59 MiB: 来源是用户" user "$(kv_get "$(CONF)" decided_by)"
assert_ok "59 MiB: 守护在运行" _lm_daemon_running
# 自动检测与更新都不能覆盖手动选择
resource_auto_detect install >/dev/null 2>&1; resource_auto_detect passive >/dev/null 2>&1
assert_eq "59 MiB: 自动检测不覆盖手动选择" dynamic "$(resource_mode)"
# 手动静态 在低于验证范围时不自行推算 不写 GOMEMLIMIT
OUT=$(resource_apply_mode fixed --yes 2>&1)
assert_eq "59 MiB: 手动静态成功" 0 $?
assert_contains "59 MiB: 说明没有已验证的固定比例" "$OUT" "没有已验证的固定比例"
assert_fail "59 MiB: 没有写 GOMEMLIMIT" test -e "$(CONFD)"
assert_eq "59 MiB: 模式 fixed" fixed "$(resource_mode)"
# 手动关闭
resource_apply_mode off >/dev/null 2>&1
assert_eq "59 MiB: 手动关闭" off "$(resource_mode)"
# 命令行三选一在低于支持档位时多一次风险确认
ready h40 40
OUT=$(printf '1
0
' | resource_choose 2>&1)
assert_eq "40 MiB: 风险确认取消返回 1" 1 $?
assert_contains "40 MiB: 选择界面显示风险警告" "$OUT" "风险警告"
assert_eq "40 MiB: 取消后没有改动" unset "$(resource_mode)"
OUT=$(printf '1
1
' | resource_choose 2>&1)
assert_eq "40 MiB: 确认后成功" 0 $?
assert_eq "40 MiB: 手动开启动态" dynamic "$(resource_mode)"
# 精确到字节的下界: 60 MiB 少 1 字节 不启用 (用 cgroup 上限表达)
ready h60b 100
setmem 4096
printf '%s\n' $((60 * MIB - 1)) > "$A/sys/fs/cgroup/memory.max"
env_probe_memory
assert_eq "cgroup 上限 60 MiB 少 1 字节" unsupported "$(resource_first_policy "$ENV_MEM_LIMIT")"
printf '%s\n' $((60 * MIB)) > "$A/sys/fs/cgroup/memory.max"
env_probe_memory
assert_eq "cgroup 上限恰好 60 MiB" dynamic "$(resource_first_policy "$ENV_MEM_LIMIT")"
printf '%s\n' $((128 * MIB)) > "$A/sys/fs/cgroup/memory.max"
env_probe_memory
assert_eq "cgroup 上限恰好 128 MiB" none "$(resource_first_policy "$ENV_MEM_LIMIT")"
rm -f "$A/sys/fs/cgroup/memory.max"
# 只执行一次
ready o1 100
resource_auto_detect install >/dev/null 2>&1
: > "$STUBLOG"
resource_auto_detect install >/dev/null 2>&1
resource_auto_detect passive >/dev/null 2>&1
assert_eq "再次检测不重复启动守护" 0 "$(grep -c . "$STUBLOG")"
# 用户关闭后 再次安装或检测都不重新开启
resource_apply_mode off >/dev/null 2>&1
assert_eq "已关闭" off "$(resource_mode)"
: > "$STUBLOG"
resource_auto_detect install >/dev/null 2>&1
assert_eq "关闭后首次检测不重新开启" off "$(resource_mode)"
assert_eq "关闭后没有调用 lowmem" 0 "$(stubcount enable)"
# 守护没能启动: 状态回到尚未选择 并如实说明
ready o2 100
: > "$LMDIR/fail_enable"
OUT=$(resource_auto_detect install 2>&1)
assert_contains "守护启动失败的说明" "$OUT" "自动开启没有成功"
assert_eq "守护启动失败后模式 unset" unset "$(resource_mode)"
assert_ok "守护启动失败后进入待选择" resource_pending_choice
# 旧版 APM 升级上来 (已装 Core 没有记录): 被动检测只记录 不替用户选择
ready p1 100
OUT=$(resource_auto_detect passive 2>&1)
assert_contains "被动检测提示需要选择" "$OUT" "需要选择资源管理模式"
assert_eq "被动检测不选模式" unset "$(resource_mode)"
assert_eq "被动检测不调用 lowmem" 0 "$(grep -c . "$STUBLOG")"
assert_ok "被动检测后待初始选择" resource_pending_choice
# 非 root 不写记录
ready p2 100
# shellcheck disable=SC2329,SC2317 # 被被测代码间接调用 (覆盖库函数)
env_is_root() { return 1; }
resource_auto_detect install >/dev/null 2>&1
assert_fail "非 root 不写记录" test -e "$(CONF)"
env_is_root() { [ "${APM_EUID:-}" = 0 ]; }
# 没有受支持的 Core
new_s p3; setmem 100; setevents 0 0; lmreset
resource_auto_detect install >/dev/null 2>&1
assert_fail "没有 Core 不写记录" test -e "$(CONF)"
# 只有 Snell: 不启用 也不留记录
"$PM" snell install --port 20000 --psk-stdin >/dev/null 2>&1 <<EOF
ResourceSnellPskNotSecret0123456789
EOF
resource_auto_detect install >/dev/null 2>&1
assert_fail "只有 Snell 不写记录" test -e "$(CONF)"
OUT=$(resource_apply_mode dynamic 2>&1)
assert_eq "只有 Snell 时选择模式被拒绝" 1 $?
assert_contains "说明暂不支持" "$OUT" "暂不支持资源管理的 Core (snell)"
APM_RESOURCE_AUTO=0

# ---- 一次性初始选择 之后 APM 更新不再询问 ----
APM_RESOURCE_AUTO=1
ready c1 128
resource_auto_detect install >/dev/null 2>&1
assert_ok "初始待选择" resource_pending_choice
assert_ok "还没有提示过 应当提示" resource_should_prompt
# 非交互: 不替用户选择 不标记已提示
OUT=$(resource_cli choose --if-pending </dev/null 2>&1)
assert_contains "非交互说明不替用户选择" "$OUT" "非交互环境不替用户选择"
assert_eq "非交互后仍未选择" unset "$(resource_mode)"
assert_ok "非交互后仍应提示" resource_should_prompt
# 交互但没有给出选择 (EOF): 这次提示算作已提示 不会反复弹窗 仍待选择
OUT=$(resource_choose </dev/null 2>&1)
assert_eq "EOF 不是选择" 1 $?
assert_contains "EOF 的说明" "$OUT" "没有做出选择"
assert_eq "EOF 后仍未选择" unset "$(resource_mode)"
assert_eq "已提示一次" yes "$(kv_get "$(CONF)" init_prompted)"
assert_fail "已提示过 不再主动提示" resource_should_prompt
assert_ok "仍然待选择 (页面里显示)" resource_pending_choice
assert_contains "状态页显示尚未完成首次选择" "$(resource_status 2>&1)" "尚未完成首次选择"
# 无效输入重新询问 选择动态
OUT=$(printf 'x\n9\n1\n' | resource_choose 2>&1)
assert_eq "无效输入后选择动态成功" 0 $?
assert_contains "无效输入有提示" "$OUT" "无效输入"
assert_eq "选择后模式 dynamic" dynamic "$(resource_mode)"
assert_eq "来源是用户" user "$(kv_get "$(CONF)" decided_by)"
assert_eq "首次选择已完成" yes "$(kv_get "$(CONF)" init_done)"
assert_fail "完成后不再待选择" resource_pending_choice
# 完成后连续升级多个版本 不再询问 不改模式 不重复启动守护 不重复应用
: > "$STUBLOG"
LOG0=$(cat "$(RLOG)")
apm_version_real=$(apm_version)
for v in 1.0.1 1.1.0 2.0.0 2.0.1 3.0.0; do
    # shellcheck disable=SC2329,SC2317 # 被被测代码间接调用 (覆盖库函数)
    apm_version() { printf '%s' "$v"; }
    assert_fail "升级到 $v 不再待选择" resource_pending_choice
    assert_fail "升级到 $v 不再提示" resource_should_prompt
    OUT=$(resource_cli choose --if-pending 2>&1)
    assert_eq "升级到 $v 的更新流程没有输出" "" "$OUT"
    resource_auto_detect install >/dev/null 2>&1
    resource_auto_detect passive >/dev/null 2>&1
    assert_eq "升级到 $v 后仍是动态" dynamic "$(resource_mode)"
done
# shellcheck disable=SC2329,SC2317 # 被被测代码间接调用 (覆盖库函数)
apm_version() { printf '%s' "$apm_version_real"; }
assert_eq "多次升级没有调用 lowmem" 0 "$(grep -c . "$STUBLOG")"
assert_eq "多次升级没有新增日志" "$LOG0" "$(cat "$(RLOG)")"
# 静态模式升级后仍是静态 关闭升级后仍是关闭
ready c2 64
printf '2\n1\n' | resource_choose >/dev/null 2>&1
assert_eq "选择静态" fixed "$(resource_mode)"
# shellcheck disable=SC2329,SC2317 # 被被测代码间接调用 (覆盖库函数)
apm_version() { printf '9.9.9'; }
resource_cli choose --if-pending >/dev/null 2>&1; resource_auto_detect passive >/dev/null 2>&1
assert_eq "升级后仍是静态" fixed "$(resource_mode)"
assert_ok "升级后封顶仍在" test -f "$(CONFD)"
# shellcheck disable=SC2329,SC2317 # 被被测代码间接调用 (覆盖库函数)
apm_version() { printf '%s' "$apm_version_real"; }
ready c3 64
printf '3\n' | resource_choose >/dev/null 2>&1
assert_eq "选择关闭" off "$(resource_mode)"
# shellcheck disable=SC2329,SC2317 # 被被测代码间接调用 (覆盖库函数)
apm_version() { printf '9.9.9'; }
resource_cli choose --if-pending >/dev/null 2>&1; resource_auto_detect passive >/dev/null 2>&1; resource_auto_detect install >/dev/null 2>&1
assert_eq "升级后仍是关闭" off "$(resource_mode)"
apm_version() { printf '%s' "$apm_version_real"; }
APM_RESOURCE_AUTO=0
# 取消静态的确认: 不修改任何东西 仍待选择
ready c4 64
OUT=$(printf '2\n0\n' | resource_choose 2>&1)
assert_eq "取消静态确认返回 1" 1 $?
assert_contains "取消提示" "$OUT" "已取消"
assert_fail "取消后没有写封顶" test -e "$(CONFD)"
assert_eq "取消后模式未变" unset "$(resource_mode)"

# ---- 模式应用与安全切换 ----
fixed_value() { sed -n 's/^export GOMEMLIMIT=//p' "$(CONFD)"; }
ready s1 64
resource_apply_mode fixed </dev/null >/dev/null 2>&1
assert_eq "静态没有 --yes 时拒绝" 1 $?
assert_fail "拒绝时没有写封顶" test -e "$(CONFD)"
assert_eq "拒绝时没有改模式" unset "$(resource_mode)"
OUT=$(resource_apply_mode fixed --yes 2>&1)
assert_eq "64 MiB 静态成功" 0 $?
assert_eq "64 MiB 封顶 40MiB" 40MiB "$(fixed_value)"
assert_contains "说明下次启动生效且不重启" "$OUT" "下次启动时生效，APM 不重启它"
assert_eq "静态没有调用 lowmem 保护" 0 "$(stubcount enable)"
assert_eq "模式 fixed" fixed "$(resource_mode)"
assert_eq "静态下没有后台守护" 0 "$(ls "$LMDIR" | grep -c daemon)"
assert_contains "帮助说明静态没有常驻进程" "$(resource_help)" "没有常驻进程"
assert_contains "静态状态页显示封顶数值与生效时机" "$(resource_status 2>&1)" "内存封顶：40 MiB"
assert_contains "诊断页保留原始参数" "$(resource_detail 2>&1)" "GOMEMLIMIT=40MiB"
# 静态 到 动态: 先移除封顶 再启动守护
: > "$STUBLOG"
OUT=$(resource_apply_mode dynamic 2>&1)
assert_eq "静态到动态成功" 0 $?
assert_fail "封顶已移除 (文件由 APM 创建 整个删除)" test -e "$(CONFD)"
assert_eq "动态模式调用观察模式" "enable --observe" "$(cat "$STUBLOG")"
assert_eq "模式 dynamic" dynamic "$(resource_mode)"
assert_ok "守护在运行" _lm_daemon_running
assert_eq "没有残留 switching" "" "$(kv_get "$(CONF)" switching)"
# 动态 到 静态: 先停守护并恢复 再写封顶
: > "$STUBLOG"
resource_apply_mode fixed --yes >/dev/null 2>&1
assert_eq "动态到静态先调用 disable" "disable" "$(head -n 1 "$STUBLOG")"
assert_eq "不会再启动守护" 0 "$(stubcount enable)"
assert_fail "守护已停止" _lm_daemon_running
assert_eq "写入封顶" 40MiB "$(fixed_value)"
# 静态 到 关闭
resource_apply_mode off >/dev/null 2>&1
assert_fail "关闭后封顶移除" test -e "$(CONFD)"
assert_eq "关闭后模式 off" off "$(resource_mode)"
assert_fail "关闭后没有守护" _lm_daemon_running
# 动态 到 关闭 停守护
resource_apply_mode dynamic >/dev/null 2>&1
: > "$STUBLOG"
resource_apply_mode off >/dev/null 2>&1
assert_eq "动态到关闭调用 disable" "disable" "$(cat "$STUBLOG")"
assert_fail "关闭后没有守护" _lm_daemon_running
# 关闭后重新开启 (用户主动)
resource_apply_mode dynamic >/dev/null 2>&1
assert_eq "关闭后手动重新选择" dynamic "$(resource_mode)"
# 选择当前模式: 只确认 不重复启动 不重复应用
: > "$STUBLOG"
OUT=$(resource_apply_mode dynamic 2>&1)
assert_contains "保持当前模式的提示" "$OUT" "资源管理保持"
assert_eq "保持当前模式不调用 lowmem" 0 "$(grep -c . "$STUBLOG")"
# 128 MiB 封顶 89MiB 与保留管理员其他内容
ready s2 128
mkdir -p "$A/etc/conf.d"
printf '# admin\nrc_ulimit="-n 65535"\n' > "$(CONFD)"
resource_apply_mode fixed --yes >/dev/null 2>&1
assert_eq "128 MiB 封顶 89MiB" 89MiB "$(fixed_value)"
assert_contains "保留管理员原有内容" "$(cat "$(CONFD)")" 'rc_ulimit="-n 65535"'
resource_apply_mode off >/dev/null 2>&1
assert_eq "移除后管理员内容保持原样" '# admin
rc_ulimit="-n 65535"' "$(cat "$(CONFD)")"
# 256 MiB 静态没有已验证比例: 不写
ready s3 256
OUT=$(resource_apply_mode fixed --yes 2>&1)
assert_eq "256 MiB 静态可选" 0 $?
assert_contains "说明没有已验证比例" "$OUT" "没有已验证的固定比例"
assert_fail "256 MiB 不写封顶" test -e "$(CONFD)"
# 管理员已设置 GOMEMLIMIT: 不覆盖 状态回到未选择并说明
ready s4 64
mkdir -p "$A/etc/conf.d"
printf 'export GOMEMLIMIT=30MiB\n' > "$(CONFD)"
SUM0=$(cksum < "$(CONFD)")
OUT=$(resource_apply_mode fixed --yes 2>&1)
assert_eq "管理员已设置时静态失败" 1 $?
assert_contains "说明不覆盖" "$OUT" "APM 不覆盖"
assert_eq "管理员文件原样" "$SUM0" "$(cksum < "$(CONFD)")"
assert_eq "失败后没有运行任何模式" unset "$(resource_mode)"
assert_eq "失败后没有残留 switching" "" "$(kv_get "$(CONF)" switching)"
assert_contains "失败说明旧模式已停止需重新选择" "$OUT" "请重新选择"
# 管理员改过 APM 的块: 不移除 切换被拒绝 保持旧模式
ready s5 64
resource_apply_mode fixed --yes >/dev/null 2>&1
sed -i 's/40MiB/55MiB/' "$(CONFD)"
OUT=$(resource_apply_mode off 2>&1)
assert_eq "块被改过时关闭失败" 1 $?
assert_contains "说明不能安全停止" "$OUT" "无法安全停止并恢复旧模式"
assert_eq "旧模式保持" fixed "$(resource_mode)"
assert_eq "管理员改过的值保留" 55MiB "$(fixed_value)"
# 拆除失败 (lowmem 恢复失败): 保持旧模式 不进入新模式
ready s6 100
resource_apply_mode dynamic >/dev/null 2>&1
: > "$LMDIR/fail_disable"
OUT=$(resource_apply_mode fixed --yes 2>&1)
assert_eq "旧模式恢复失败时切换被拒绝" 1 $?
assert_eq "旧模式保持 dynamic" dynamic "$(resource_mode)"
assert_fail "没有写入新模式的封顶" test -e "$(CONFD)"
assert_eq "没有残留 switching" "" "$(kv_get "$(CONF)" switching)"
rm -f "$LMDIR/fail_disable"
# 被打断的切换: 状态页提示 recover 清理两种模式的专属改动
ready s7 64
resource_apply_mode fixed --yes >/dev/null 2>&1
: > "$LMDIR/enabled"
_res_set "switching=fixed>dynamic"
OUT=$(resource_status 2>&1)
assert_contains "状态页提示切换被中断" "$OUT" "上次模式切换被中断"
: > "$STUBLOG"
OUT=$(resource_recover 2>&1)
assert_eq "recover 成功" 0 $?
assert_fail "recover 移除封顶" test -e "$(CONFD)"
assert_eq "recover 停止守护与保护" 1 "$(stubcount disable)"
assert_eq "recover 后模式 unset" unset "$(resource_mode)"
assert_eq "recover 清除 switching" "" "$(kv_get "$(CONF)" switching)"
# 切换日志
assert_contains "日志记录切换开始" "$(cat "$(RLOG)")" "switch-begin"
assert_eq "日志权限" 600 "$(stat -c %a "$(RLOG)")"
assert_eq "配置权限" 600 "$(stat -c %a "$(CONF)")"
# 任何时刻不会同时存在两种模式的专属项
ready s8 64
both() { lm_enabled && [ -f "$(CONFD)" ] && grep -q apm-resource "$(CONFD)"; }
for step in dynamic fixed dynamic off fixed off dynamic; do
    resource_apply_mode "$step" --yes >/dev/null 2>&1
    assert_fail "切换到 $step 后不同时存在两种专属项" both
    case $step in
        dynamic) assert_ok "dynamic: 守护在运行" _lm_daemon_running; assert_fail "dynamic: 没有封顶" test -e "$(CONFD)" ;;
        fixed) assert_fail "fixed: 没有守护" _lm_daemon_running; assert_ok "fixed: 有封顶" test -f "$(CONFD)" ;;
        off) assert_fail "off: 没有守护" _lm_daemon_running; assert_fail "off: 没有封顶" test -e "$(CONFD)" ;;
    esac
done

# ---- 系统级保护 (与模式分离 需要管理员确认) ----
ready p3 64
OUT=$(resource_protect_enable --yes 2>&1)
assert_eq "没选模式时保护被拒绝" 1 $?
assert_contains "要求先选模式" "$OUT" "请先选择动态或静态"
resource_apply_mode dynamic >/dev/null 2>&1
: > "$STUBLOG"
OUT=$(resource_protect_plan 2>&1)
assert_contains "动态 plan 展示变更" "$OUT" "PLAN-OUTPUT"
assert_eq "动态 plan 只调用预览" "enable --plan" "$(cat "$STUBLOG")"
assert_eq "plan 不改状态" unset "$(resource_protection)"
: > "$STUBLOG"
OUT=$(resource_protect_enable </dev/null 2>&1)
assert_eq "没有 --yes 时拒绝" 1 $?
assert_contains "说明需要确认" "$OUT" "需要管理员确认"
assert_eq "拒绝时只做了预览" "enable --plan" "$(cat "$STUBLOG")"
: > "$STUBLOG"
resource_protect_enable --yes >/dev/null 2>&1
assert_eq "动态保护用常驻完整模式" "enable --plan
enable " "$(cat "$STUBLOG")"
assert_eq "保护状态 on" on "$(resource_protection)"
assert_eq "模式仍是动态" dynamic "$(resource_mode)"
assert_contains "日志记录保护修改前参数" "$(cat "$(RLOG)")" "protect-enable-begin mode=dynamic confirmed=yes before: tcp_rmem="
# 关闭保护: 动态模式的观察守护继续
: > "$STUBLOG"
resource_protect_disable >/dev/null 2>&1
assert_eq "关闭保护后恢复观察模式" "disable
enable --observe" "$(cat "$STUBLOG")"
assert_eq "保护状态 off" off "$(resource_protection)"
assert_ok "守护仍在运行" _lm_daemon_running
# 静态模式的保护用轻量模式
ready p4 64
resource_apply_mode fixed --yes >/dev/null 2>&1
: > "$STUBLOG"
resource_protect_enable --yes >/dev/null 2>&1
assert_eq "静态保护用轻量模式" "enable --plan --light
enable --light" "$(cat "$STUBLOG")"
assert_fail "轻量模式没有常驻守护" _lm_daemon_running
assert_eq "静态下保护 on" on "$(resource_protection)"
# 切换模式后保护需要重新授权
resource_apply_mode dynamic >/dev/null 2>&1
assert_eq "切换后保护需重新授权" unset "$(resource_protection)"
# 256 MiB 档: 默认只监控 但管理员仍可手动开启保护 (看计划 确认)
ready p5 256
resource_apply_mode dynamic >/dev/null 2>&1
OUT=$(resource_protect_plan 2>&1)
assert_contains "256 档 plan 提示默认只监控" "$OUT" "默认只监控"
assert_contains "256 档 plan 仍展示 lowmem 的变更" "$OUT" "PLAN-OUTPUT"
resource_protect_enable --yes >/dev/null 2>&1
assert_eq "256 档手动开启保护成功" on "$(resource_protection)"
resource_protect_disable >/dev/null 2>&1
assert_eq "256 档手动关闭保护" off "$(resource_protection)"
# 所有内存档位都能手动开启和关闭
for mb in 40 59 60 100 128 256 512 4096; do
    ready m$mb "$mb"
    resource_apply_mode dynamic --yes >/dev/null 2>&1
    assert_eq "$mb MiB: 手动开启动态" dynamic "$(resource_mode)"
    resource_apply_mode fixed --yes >/dev/null 2>&1
    assert_eq "$mb MiB: 手动切到静态" fixed "$(resource_mode)"
    resource_apply_mode off >/dev/null 2>&1
    assert_eq "$mb MiB: 手动关闭" off "$(resource_mode)"
    assert_fail "$mb MiB: 关闭后没有残留封顶" test -e "$(CONFD)"
    assert_fail "$mb MiB: 关闭后没有守护" _lm_daemon_running
done

# ---- 状态页内容 ----
ready v1 100
resource_apply_mode dynamic >/dev/null 2>&1
mkdir -p "$A/var/log"
printf '2026-12-01T01:00:00 START cur=10\n2026-12-01T01:05:00 BEAT cur=11\n2026-12-01T02:00:00 OOM cur=60 新增_oom_kill=1\n' > "$A/var/log/apm-lowmem.log"
OUT=$(resource_status 2>&1)
assert_contains "状态页: 模式" "$OUT" "当前模式：动态资源管理"
assert_contains "诊断页: 有效上限与归类" "$(resource_detail 2>&1)" "有效上限：100 MiB"
assert_not_contains "状态页: 默认页不显示档位归类" "$OUT" "归类"
assert_contains "状态页: 守护运行" "$OUT" "后台守护：运行中"
assert_contains "状态页: 独立于本界面" "$OUT" "退出本界面后继续运行"
assert_contains "状态页: 保护状态" "$OUT" "内存保护：未开启"
assert_contains "状态页: 适用对象" "$OUT" "适用对象：sing-box"
assert_not_contains "状态页: 默认页不堆原始记录" "$OUT" "新增_oom_kill"
assert_contains "诊断页: 最近事件" "$(resource_detail 2>&1)" "新增_oom_kill=1"
assert_not_contains "状态页: 没有 OOM 不写成正常" "$OUT" "正常"
assert_not_contains "状态页: 心跳不当作事件" "$OUT" "BEAT"
rm -f "$LMDIR/daemon"
assert_contains "守护不在时如实显示" "$(resource_status 2>&1)" "后台守护：没有运行"

# ---- 资源状态 依据 oom_kill 与 max 事件的变化 不用 current 不用百分比 ----
ready l1 64
setevents 0 0
assert_eq "无 OOM 无记录: 正常" normal "$(resource_level | cut -d'|' -f1)"
setevents 2 10
assert_eq "有 OOM 无记录: 危险" danger "$(resource_level | cut -d'|' -f1)"
_res_events; _res_record
assert_eq "记录了计数" 2 "$(kv_get "$(LAST)" oom_kill)"
assert_eq "OOM 没有新增: 警告" warning "$(resource_level | cut -d'|' -f1)"
setevents 3 10
assert_eq "OOM 新增: 危险" danger "$(resource_level | cut -d'|' -f1)"
rm -f "$(LAST)"; setevents 0 5
_res_events; _res_record
assert_eq "max 没增加: 正常" normal "$(resource_level | cut -d'|' -f1)"
setevents 0 9
assert_eq "max 增加: 警告" warning "$(resource_level | cut -d'|' -f1)"
rm -f "$A/sys/fs/cgroup/memory.events"
assert_eq "读不到事件: 未知" unknown "$(resource_level | cut -d'|' -f1)"
setevents 0 0; rm -f "$(LAST)"
setkb 65536
printf 'MemTotal: 65536 kB\nMemFree: 1 kB\nMemAvailable: 1 kB\nSwapTotal: 0 kB\nSwapFree: 0 kB\n' > "$A/proc/meminfo"
assert_eq "内存几乎用满但没有事件: 仍是正常" normal "$(resource_level | cut -d'|' -f1)"

# ---- CLI 与 Core 安装流程 (真实命令行 不用桩的部分) ----
new_s c5; setmem 2048; setevents 0 0
OUT=$(APM_RESOURCE_AUTO=1 "$PM" sing-box install 2>&1)
assert_eq "install 成功" 0 $?
assert_contains "2 GiB 安装后提示尚未选择" "$OUT" "尚未选择"
assert_eq "不自动开启" unset "$(kv_get "$(CONF)" mode)"
assert_eq "首次检测完成" "done" "$(kv_get "$(CONF)" first_detect)"
OUT=$("$PM" resource status 2>&1)
assert_eq "resource status" 0 $?
assert_contains "状态页提示待初始选择" "$OUT" "尚未完成首次选择"
"$PM" resource bogus >/dev/null 2>&1
assert_eq "未知子命令返回 2" 2 $?
"$PM" resource mode bogus >/dev/null 2>&1
assert_eq "未知模式返回 2" 2 $?
assert_contains "帮助里 resource 是顶层命令" "$("$PM" help 2>&1 | grep '^  resource')" "资源管理"
assert_eq "sing-box 子命令里没有 resource" 0 "$("$PM" sing-box help 2>&1 | grep -c 'resource')"
assert_eq "snell 子命令里没有 resource" 0 "$("$PM" snell help 2>&1 | grep -c 'resource')"
# 用户关闭 (真实命令行) 卸载 purge 重装 Core 都不覆盖
"$PM" resource mode off >/dev/null 2>&1
assert_eq "已关闭" off "$(kv_get "$(CONF)" mode)"
"$PM" sing-box uninstall >/dev/null 2>&1
APM_RESOURCE_AUTO=1 "$PM" sing-box install >/dev/null 2>&1
assert_eq "卸载再安装不覆盖关闭选择" off "$(kv_get "$(CONF)" mode)"
"$PM" sing-box uninstall --purge >/dev/null 2>&1
APM_RESOURCE_AUTO=1 "$PM" sing-box install >/dev/null 2>&1
assert_eq "purge 后再安装也不覆盖关闭选择" off "$(kv_get "$(CONF)" mode)"
"$PM" sing-box update --force >/dev/null 2>&1
assert_eq "Core 更新不改变选择" off "$(kv_get "$(CONF)" mode)"
APM_RESOURCE_AUTO=1 "$PM" snell install --port 20000 --psk-stdin >/dev/null 2>&1 <<EOF
ResourceSnellPskNotSecret0123456789
EOF
assert_eq "新增 Snell 不改变选择" off "$(kv_get "$(CONF)" mode)"

# ---- 边界: 公共层不引用 Core 内部 适配层不调用公共层的启用关闭与 lowmem ----
assert_eq "公共层不引用 singbox 函数或常量" 0 "$(grep -v '^[[:space:]]*#' "$T_ROOT/lib/resource.sh" | grep -cE '(singbox_|sb_|_sb_|SB_|sbh|_rsb_)')"
assert_eq "适配层不调用公共层与 lowmem" 0 "$(grep -v '^[[:space:]]*#' "$T_ROOT/lib/resource_singbox.sh" | grep -cE 'resource_(apply_mode|auto_detect|choose|recover|protect)|lowmem_')"
assert_eq "公共层没有后台进程语法" 0 "$(grep -v '^[[:space:]]*#' "$T_ROOT/lib/resource.sh" | grep -cE '&[[:space:]]*$|nohup|setsid|supervise-daemon|crontab|rc-update|rc-service|sleep ')"
assert_eq "资源管理没有调用 ss ps netstat" 0 "$(grep -v '^[[:space:]]*#' "$T_ROOT/lib/resource.sh" "$T_ROOT/lib/resource_singbox.sh" | grep -cE '\b(ss|ps|netstat|top|dmesg)\b[[:space:]]+-?')"
assert_eq "manager update 成功后只在待初始选择时询问 (命令行 resource choose --if-pending)" 1 "$(grep -c 'resource choose --if-pending' "$T_ROOT/lib/manager.sh")"
SBMENU=$(awk '/^tui_singbox_menu\(\)/ { f = 1 } f { print } f && /^}/ { exit }' "$T_ROOT/lib/tui.sh")
assert_contains "取到了 sing-box 子菜单函数" "$SBMENU" "tui_singbox_menu"
assert_not_contains "不在 sing-box 子菜单里" "$SBMENU" "资源管理"

# ---- TUI ----
ready t1 100
OUT=$(printf '0\n' | ( tui_run ) 2>&1)
assert_contains "主菜单有资源管理" "$OUT" "7. 资源管理"
OUT=$(printf '7\n0\n0\n' | ( tui_run ) 2>&1)
assert_contains "页面提供动态" "$OUT" "动态资源管理：后台观察守护"
assert_contains "页面提供静态" "$OUT" "静态资源管理：固定比例"
assert_contains "页面提供关闭" "$OUT" "关闭资源管理"
assert_contains "页面提供诊断与帮助入口" "$OUT" "详细诊断"
assert_contains "页面提供帮助入口" "$OUT" "帮助说明"
# 选择动态 (确认后应用)
OUT=$(printf '7\n1\n\n\n0\n0\n' | ( tui_run ) 2>&1)
assert_eq "TUI 选择动态" dynamic "$(resource_mode)"
assert_contains "动态确认页说明" "$OUT" "常驻约 1 MB 内存，不依赖本界面"
assert_ok "TUI 选择后守护在运行" _lm_daemon_running
OUT=$(printf '7\n0\n0\n' | ( tui_run ) 2>&1)
assert_contains "当前模式有标记" "$OUT" "后台观察守护，可选限制连接 [当前]"
# 切到静态 先看计划 取消则不改
OUT=$(printf '7\n2\nn\n0\n0\n' | ( tui_run ) 2>&1)
assert_contains "静态确认页显示计划" "$OUT" "export GOMEMLIMIT="
assert_eq "取消后仍是动态" dynamic "$(resource_mode)"
printf '7\n2\n\n\n0\n0\n' | ( tui_run ) >/dev/null 2>&1
assert_eq "TUI 切到静态" fixed "$(resource_mode)"
assert_ok "封顶已写入" test -f "$(CONFD)"
assert_fail "守护已停止" _lm_daemon_running
printf '7\n3\n\n\n0\n0\n' | ( tui_run ) >/dev/null 2>&1
assert_eq "TUI 关闭" off "$(resource_mode)"
assert_fail "封顶已移除" test -e "$(CONFD)"
# 一次性初始选择 只主动提示一次
APM_RESOURCE_AUTO=1
ready t2 256
resource_auto_detect install >/dev/null 2>&1
OUT=$(printf '0\n0\n' | ( tui_run ) 2>&1)
assert_contains "首次进入 TUI 提示一次性选择" "$OUT" "只询问这一次"
assert_eq "暂不选择后仍未选择" unset "$(resource_mode)"
OUT=$(printf '0\n' | ( tui_run ) 2>&1)
assert_not_contains "第二次进入不再弹出选择界面" "$OUT" "只询问这一次"
assert_contains "第二次进入只在主菜单提示一行" "$OUT" "尚未完成首次选择"
OUT=$(printf '7\n0\n0\n' | ( tui_run ) 2>&1)
assert_contains "页面里显示待选择" "$OUT" "尚未完成首次选择"
# 在一次性选择界面选择动态
ready t3 256
resource_auto_detect install >/dev/null 2>&1
printf '1\n\n\n0\n' | ( tui_run ) >/dev/null 2>&1
assert_eq "初始选择界面选择动态" dynamic "$(resource_mode)"
assert_eq "初始选择完成" yes "$(kv_get "$(CONF)" init_done)"
OUT=$(printf '0\n' | ( tui_run ) 2>&1)
assert_not_contains "完成后再进入 TUI 不再询问" "$OUT" "只询问这一次"
APM_RESOURCE_AUTO=0
# 低于 60 MiB: 手动选择显示风险警告 取消则不改
ready t4 40
OUT=$(printf '7\n1\nn\n0\n0\n' | ( tui_run ) 2>&1)
assert_contains "TUI 低内存手动选择显示风险警告" "$OUT" "风险警告"
assert_eq "TUI 取消后没有改动" unset "$(resource_mode)"
printf '7\n1\n\n\n0\n0\n' | ( tui_run ) >/dev/null 2>&1
assert_eq "TUI 确认后手动开启" dynamic "$(resource_mode)"
# 只有 Snell: 入口仍在 页面明确显示暂不支持
new_s q1; setmem 64; setevents 0 0; lmreset
"$PM" snell install --port 20000 --psk-stdin >/dev/null 2>&1 <<EOF
ResourceSnellPskNotSecret0123456789
EOF
OUT=$(printf '0\n' | ( tui_run ) 2>&1)
assert_contains "只有 Snell 时主菜单仍有资源管理入口" "$OUT" "7. 资源管理"
OUT=$(printf '7\n0\n0\n' | ( tui_run ) 2>&1)
assert_contains "只有 Snell 时页面显示暂不支持" "$OUT" "暂不支持：Snell"
assert_contains "只有 Snell 时显示没有受支持的 Core" "$OUT" "适用对象：没有受支持的 Core"

# ---- 生命周期: 多次打开关闭 TUI 没有遗留进程 ----
ready z1 100
resource_apply_mode dynamic >/dev/null 2>&1
i=0
while [ "$i" -lt 5 ]; do
    printf '7\n0\n0\n' | ( tui_run ) >/dev/null 2>&1
    i=$((i + 1))
done
# 统计本测试 shell 的直接子进程 (不依赖 ps 的 --ppid: Alpine 的 busybox ps 不支持它 之前的写法在 CI 上永远数到 0 是空转断言)
# 直接读 /proc/*/stat 的父进程号 排除读取用的子 shell 自己 (它在遍历列表确定之后才创建)
# 结果写入变量 KIDS_N 不能用 $(kids) 调用 否则替换子 shell 会成为被统计的对象
kids() {
    local _s _pp
    KIDS_N=0
    for _s in /proc/[0-9]*/stat; do
        _pp=$(sed -n 's/^[0-9]* (.*) [A-Za-z] \([0-9]*\) .*/\1/p' "$_s" 2>/dev/null)
        [ "$_pp" = "$$" ] && KIDS_N=$((KIDS_N + 1))
    done
}
kids
assert_eq "反复打开资源管理页后没有遗留子进程" 0 "$KIDS_N"
# 反向对照: 真有遗留的子进程时这个检查必须能检出, 否则它什么都证明不了
sleep 30 &
SLP=$!
kids
assert_eq "对照: 遗留一个 sleep 时能检出" 1 "$KIDS_N"
kill "$SLP" 2>/dev/null
wait "$SLP" 2>/dev/null
# ---- V110-002: 三层信息与状态准确性 ----
ready v1 122
resource_apply_mode dynamic --yes >/dev/null 2>&1
setevents 0 0
resource_status >/dev/null 2>&1
setevents 2 0
OUT=$(resource_status 2>&1)
assert_contains "累计次数写明起点" "$OUT" "OOM 累计 2 次（系统或容器启动以来）"
assert_contains "新增与累计分开" "$OUT" "新增 2 次 OOM 终止"
assert_contains "默认页再看一次提示仍在" "$(resource_status 2>&1)" "新增 2 次 OOM 终止"
assert_contains "诊断页能看到新增" "$(resource_detail 2>&1)" "有新增或未读过的 OOM 终止"
assert_not_contains "看过诊断后清除提示" "$(resource_status 2>&1)" "次 OOM 终止，查看"
assert_contains "读不到压力时不当作零" "$OUT" "当前压力：无法读取"
D=$(dirname "$(_lm_cg_dir)/memory.events")
printf 'some avg10=3.50 avg60=1.00 avg300=0.20 total=1\nfull avg10=9.00 avg60=0.00 avg300=0.00 total=0\n' > "$D/memory.pressure"
assert_contains "读到压力时给出数值" "$(resource_status 2>&1)" "近 10 秒有 3.50% 的时间在等待内存"
assert_contains "诊断页给出三个窗口" "$(resource_detail 2>&1)" "60 秒 1.00%"
OUT=$(resource_status 2>&1)
assert_ok "默认页不超过 14 行" test "$(printf '%s\n' "$OUT" | wc -l)" -le 14
for w in cgroup oom_kill GOMEMLIMIT 归类 schema; do
    assert_not_contains "默认页不出现 $w" "$OUT" "$w"
done
assert_contains "命令行默认页指向诊断与帮助" "$("$PM" resource status 2>&1)" "apm resource detail"
assert_contains "命令行 detail 可用" "$("$PM" resource detail 2>&1)" "[控制器状态]"
assert_contains "命令行 help 可用" "$("$PM" resource help 2>&1)" "任何模式都不能保证不发生 OOM"
assert_contains "稳定契约不变: kv 仍可用" "$("$PM" resource status --kv 2>&1)" "schema=1"
OUT=$(printf '7\n' | ( tui_run ) 2>&1)
N=$(printf '%s\n' "$OUT" | awk '/^ 资源管理$/ { f = 1 } f' | awk '/^请选择/ { print NR; exit }')
assert_ok "TUI 资源页含菜单不超过 25 行" test "${N:-99}" -le 24
N=0
for item in detail help; do
    NUM=$(printf '%s\n' "$OUT" | awk '/^ 资源管理$/ { f = 1 } f' | sed -n "s/^\([0-9]*\)\. $([ $item = detail ] && printf 详细诊断 || printf 帮助说明)\$/\1/p" | head -n 1)
    R=$(printf '7\n%s\n\n0\n0\n' "$NUM" | ( tui_run ) 2>&1)
    assert_contains "TUI $item 入口可进入" "$R" "$([ $item = detail ] && printf '[控制器状态]' || printf '三种模式')"
done
resource_apply_mode off >/dev/null 2>&1
# ---- 独立验收发现的回归 ----
ready w1 256
OUT=$(resource_apply_mode fixed --yes 2>&1)
assert_contains "没有可用比例: 结果如实" "$OUT" "没有写入内存封顶"
assert_not_contains "没有可用比例: 不说下次启动生效" "$OUT" "下次启动时生效"
resource_apply_mode off >/dev/null 2>&1
# 宿主机根没有 memory.events: 范围如实标注
ready w2 122
resource_apply_mode dynamic --yes >/dev/null 2>&1
mkdir -p "$A/sys/fs/cgroup/openrc.sshd" "$A/proc/self"
mv "$A/sys/fs/cgroup/memory.events" "$A/sys/fs/cgroup/openrc.sshd/memory.events"
printf '0::/openrc.sshd\n' > "$A/proc/self/cgroup"
assert_contains "只读到当前资源组时如实标注范围" "$(resource_status 2>&1)" "可能不含 sing-box"
# 数据源随 sing-box 组出现与消失时 基线不串用
mv "$A/sys/fs/cgroup/openrc.sshd/memory.events" "$T_TMP/self.events"
printf 'oom_kill 0\nmax 0\n' > "$A/sys/fs/cgroup/openrc.sshd/memory.events"
mkdir -p "$A/sys/fs/cgroup/openrc.sing-box"
printf 'oom_kill 4\nmax 0\n' > "$A/sys/fs/cgroup/openrc.sing-box/memory.events"
rm -f "$(LAST)"
resource_status >/dev/null 2>&1
printf 'oom_kill 5\nmax 0\n' > "$A/sys/fs/cgroup/openrc.sing-box/memory.events"
assert_contains "sing-box 组新增被提示" "$(resource_status 2>&1)" "新增 1 次 OOM"
mv "$A/sys/fs/cgroup/openrc.sing-box" "$T_TMP/sbgroup"
OUT=$(resource_status 2>&1)
assert_not_contains "退回其他组时不比较" "$OUT" "次 OOM 终止，查看"
resource_detail >/dev/null 2>&1
mv "$T_TMP/sbgroup" "$A/sys/fs/cgroup/openrc.sing-box"
OUT=$(resource_status 2>&1)
assert_contains "回到原组后新增数仍准确" "$OUT" "新增 1 次 OOM"
rm -rf "$A/sys/fs/cgroup/openrc.sing-box" "$A/sys/fs/cgroup/openrc.sshd"
mv "$T_TMP/self.events" "$A/sys/fs/cgroup/memory.events"
if [ "$(id -u)" != 0 ]; then
    chmod 000 "$A/etc/alpine-proxy-manager"
    OUT=$(APM_EUID=1000 resource_status 2>&1)
    assert_contains "非 root: 模式需要 root" "$OUT" "当前模式：需要 root 才能判断"
    assert_not_contains "非 root: 不显示尚未选择" "$OUT" "尚未选择"
    assert_not_contains "非 root: 不报状态不一致" "$OUT" "状态不一致"
    assert_not_contains "非 root: 没有读取报错" "$OUT" "Permission denied"
    assert_contains "非 root: kv mode=denied" "$(APM_EUID=1000 resource_status_kv 2>&1)" "mode=denied"
    OUT=$(APM_EUID=1000 resource_detail 2>&1)
    assert_contains "非 root: 诊断说明读不到" "$OUT" "读不到设置文件"
    assert_not_contains "非 root: 诊断不编造配置" "$OUT" "决定方式"
    chmod 700 "$A/etc/alpine-proxy-manager"
else
    t_skip "以 root 运行时无法构造非 root 读取失败 (跳过)"
fi
resource_apply_mode off >/dev/null 2>&1
t_done
