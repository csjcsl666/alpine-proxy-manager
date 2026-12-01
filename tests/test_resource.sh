# shellcheck shell=sh
# 资源管理 (APM 自身功能 公共层与 Core 适配层): 档位 启用 关闭 持久选择 自动检测 状态等级 TUI 入口
# lowmem 的系统修改在这里用桩替代 lowmem 自己的行为由 test_lowmem.sh 覆盖 这里验证 resource 是否在正确的时机调用它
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
# memory MiB: 写 meminfo 与 cgroup 上限 (有效上限取较小者)
setmem() {
    printf 'MemTotal: %s kB\nMemFree: 1000 kB\nMemAvailable: 1000 kB\nSwapTotal: 0 kB\nSwapFree: 0 kB\n' "$(($1 * 1024))" > "$A/proc/meminfo"
    rm -f "$A/sys/fs/cgroup/memory.max"
}
setevents() { # oom_kill max
    mkdir -p "$A/sys/fs/cgroup"
    printf '0::/\n' > "$A/proc/self/cgroup"
    printf 'low 0\nhigh 0\nmax %s\noom 0\noom_kill %s\n' "$2" "$1" > "$A/sys/fs/cgroup/memory.events"
}
# lowmem 桩: 记录调用 不改系统
STUBLOG=$T_TMP/stub.log
lowmem_enable() { echo enable >> "$STUBLOG"; echo "STUB lowmem enable"; }
lowmem_disable() { echo disable >> "$STUBLOG"; echo "STUB lowmem disable"; setlm no; }
LMFILE=$T_TMP/lmfake
lm_enabled() { [ "$(cat "$LMFILE" 2>/dev/null)" = yes ]; }
setlm() { echo "$1" > "$LMFILE"; }
lowmem_summary() { printf '桩'; }
_snell_need_root() { return 0; }
stubcount() { grep -c "^$1\$" "$STUBLOG" 2>/dev/null || true; }
ready() { # 目录 是否装 snell
    new_s "$1"
    setmem 64
    setevents 0 0
    : > "$STUBLOG"
    setlm no
    "$PM" sing-box install >/dev/null 2>&1
    # 安装本身可能触发 CLI 里的首次检测 (测试默认关闭) 保证起点没有记录
    rm -f "$(CONF)" "$(LAST)"
}

# ---- 档位分类 只是把读到的上限归到常见规格 不是行为阈值 ----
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
assert_fail "1024 只监控" resource_tier_protects 1024
assert_contains "256 档策略是监控优先" "$(resource_tier_policy 256)" "监控优先"
assert_contains "256 档注明没有实测" "$(resource_tier_policy 256)" "没有实测"
assert_contains "128 档注明只有模拟" "$(resource_tier_policy 128)" "只有模拟"
assert_contains "64 档不提供未经验证的连接数" "$(resource_tier_policy 64)" "暂不提供未经验证的具体连接数上限"

# ---- 适配层发现: sing-box 有 Snell 没有 ----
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
assert_contains "说明不套用其他 Core 策略" "$OUT" "不会套用其他 Core 的策略"
assert_contains "说明后续接入" "$OUT" "后续 1.x"
assert_contains "诚实列出尚未实现的监控" "$OUT" "尚未实现的监控：CPU 使用率 文件描述符 TCP 重传率"

# ---- 只有 Snell 没有 sing-box: 不启用 不套用 ----
new_s r2; setmem 64; setevents 0 0
"$PM" snell install --port 20000 --psk-stdin >/dev/null 2>&1 <<EOF
ResourceSnellPskNotSecret0123456789
EOF
: > "$STUBLOG"
OUT=$(resource_enable 2>&1)
assert_eq "只有 Snell 时启用被拒绝" 1 $?
assert_contains "说明暂不支持" "$OUT" "暂不支持资源管理的 Core (snell)"
assert_fail "没有写记录" test -e "$(CONF)"
assert_eq "没有调用 lowmem" 0 "$(stubcount enable)"
APM_RESOURCE_AUTO=1
resource_auto_detect >/dev/null 2>&1
assert_fail "只有 Snell 时自动检测不记录也不启用" test -e "$(CONF)"
OUT=$(resource_status 2>&1)
assert_contains "只有 Snell 显示暂不支持" "$OUT" "暂不支持：Snell"
assert_contains "受支持的 Core 为没有" "$OUT" "受支持的 Core：没有"
APM_RESOURCE_AUTO=0

# ---- 启用监控: 不修改任何系统参数 不调用 lowmem ----
ready r3
OUT=$(resource_enable 2>&1)
assert_eq "启用成功" 0 $?
assert_eq "记录 mode" auto "$(kv_get "$(CONF)" mode)"
assert_eq "记录权限" 600 "$(stat -c %a "$(CONF)")"
assert_eq "启用监控没有调用 lowmem" 0 "$(stubcount enable)"
assert_contains "说明只读不常驻" "$OUT" "不修改任何系统参数 不常驻后台"
assert_contains "64 档推荐保护并给出确认方法" "$OUT" "resource protect enable"
assert_eq "保护状态仍是未决定" unset "$(resource_protection)"
ready r4; setmem 256
OUT=$(resource_enable 2>&1)
assert_not_contains "256 不推荐保护" "$OUT" "resource protect"
assert_eq "256 启用监控" auto "$(resource_mode)"

# ---- 系统级保护: 先展示变更 管理员确认 才应用 ----
lowmem_enable() {
    echo "enable $*" >> "$STUBLOG"
    case " $* " in *" --plan "*) echo "PLAN-OUTPUT tcp_rmem 将修改" ;; *) echo "STUB lowmem enable"; setlm yes ;; esac
}
stubcount() { grep -c "^$1" "$STUBLOG" 2>/dev/null || true; }
ready p1; resource_enable >/dev/null 2>&1; : > "$STUBLOG"
OUT=$(resource_protect_plan 2>&1)
assert_contains "plan 展示变更" "$OUT" "PLAN-OUTPUT"
assert_eq "plan 只调用预览" "enable --plan --light" "$(cat "$STUBLOG")"
assert_eq "plan 不改状态" unset "$(resource_protection)"
: > "$STUBLOG"
OUT=$(resource_protect_enable </dev/null 2>&1)
assert_eq "没有 --yes 时拒绝" 1 $?
assert_contains "说明需要确认" "$OUT" "需要管理员确认"
assert_not_contains "拒绝时没有真正应用" "$(cat "$STUBLOG")" "enable
"
assert_eq "拒绝时只做了预览" 1 "$(grep -c . "$STUBLOG")"
assert_eq "拒绝后保护状态不变" unset "$(resource_protection)"
: > "$STUBLOG"
OUT=$(resource_protect_enable --yes 2>&1)
assert_eq "--yes 应用成功" 0 $?
assert_eq "应用时调用了 lowmem 启用" 1 "$(grep -c "^enable --light$" "$STUBLOG")"
assert_eq "保护状态 on" on "$(resource_protection)"
assert_eq "记录 protection" on "$(kv_get "$(CONF)" protection)"
assert_eq "监控仍启用" auto "$(resource_mode)"
LOG=$(cat "$(printf '%s/var/lib/alpine-proxy-manager/resource.log' "$A")")
assert_contains "日志记录开始与修改前参数" "$LOG" "protect-enable-begin confirmed=yes before: tcp_rmem="
assert_contains "日志记录结束与修改后参数" "$LOG" "protect-enable-end rc=0 after: tcp_rmem="
assert_contains "日志记录原值文件位置" "$LOG" "orig="
assert_eq "日志权限" 600 "$(stat -c %a "$A/var/lib/alpine-proxy-manager/resource.log")"
# 256 MiB 档: 拒绝 不修改
ready p2; setmem 256; : > "$STUBLOG"
OUT=$(resource_protect_enable --yes 2>&1)
assert_eq "256 档保护被拒绝" 1 $?
assert_contains "说明默认只监控" "$OUT" "默认只监控"
assert_eq "256 没有调用 lowmem" 0 "$(grep -c . "$STUBLOG")"
OUT=$(resource_protect_plan 2>&1)
assert_contains "256 plan 说明没有变更" "$OUT" "没有需要预览的变更"
# 关闭保护: 恢复 记住 不碰 Core
ready p3; resource_enable >/dev/null 2>&1; resource_protect_enable --yes >/dev/null 2>&1
CFG0=$(cksum < "$A/etc/sing-box/config.json"); BIN0=$(cksum < "$A/usr/local/bin/sing-box"); : > "$K/calls"; : > "$STUBLOG"
setlm yes
OUT=$(resource_protect_disable 2>&1)
assert_eq "关闭保护成功" 0 $?
assert_eq "调用了 lowmem 关闭" 1 "$(stubcount disable)"
assert_eq "保护状态 off" off "$(resource_protection)"
assert_eq "监控仍启用" auto "$(resource_mode)"
assert_eq "Core 配置没变" "$CFG0" "$(cksum < "$A/etc/sing-box/config.json")"
assert_eq "Core 二进制没变" "$BIN0" "$(cksum < "$A/usr/local/bin/sing-box")"
assert_eq "没有重启 Core" 000 "$(count_calls restart)$(count_calls stop)$(count_calls start)"
assert_contains "日志记录关闭" "$(cat "$A/var/lib/alpine-proxy-manager/resource.log")" "protect-disable-begin before: tcp_rmem="
OUT=$(resource_enable 2>&1)
assert_not_contains "用户关闭保护后不再推荐" "$OUT" "resource protect enable"
assert_eq "重新启用监控不改保护选择" off "$(resource_protection)"
# 恢复失败时不记录关闭
ready p4; resource_enable >/dev/null 2>&1; resource_protect_enable --yes >/dev/null 2>&1; setlm yes
lowmem_disable() { echo disable >> "$STUBLOG"; return 1; }
OUT=$(resource_protect_disable 2>&1)
assert_eq "恢复失败返回 1" 1 $?
assert_eq "恢复失败时保护仍记为 on" on "$(resource_protection)"
lowmem_disable() { echo disable >> "$STUBLOG"; echo "STUB lowmem disable"; setlm no; }

# ---- 关闭资源管理: 恢复自己改的 持久记录 不碰 Core ----
ready r6
resource_enable >/dev/null 2>&1; resource_protect_enable --yes >/dev/null 2>&1
setlm yes
CFG0=$(cksum < "$A/etc/sing-box/config.json"); BIN0=$(cksum < "$A/usr/local/bin/sing-box"); IS0=$(cksum "$A"/etc/alpine-proxy-manager/instances/* 2>/dev/null); : > "$K/calls"; : > "$STUBLOG"
OUT=$(resource_disable 2>&1)
assert_eq "关闭成功" 0 $?
assert_contains "关闭时恢复 lowmem 的修改" "$OUT" "恢复低内存保护修改过的设置"
assert_eq "调用了 lowmem 关闭" 1 "$(stubcount disable)"
assert_eq "记录为 off" off "$(resource_mode)"
assert_eq "保护也记为 off" off "$(kv_get "$(CONF)" protection)"
assert_eq "记录是用户选择" user "$(kv_get "$(CONF)" decided_by)"
assert_eq "Core 配置没变" "$CFG0" "$(cksum < "$A/etc/sing-box/config.json")"
assert_eq "Core 二进制没变" "$BIN0" "$(cksum < "$A/usr/local/bin/sing-box")"
assert_eq "实例没变" "$IS0" "$(cksum "$A"/etc/alpine-proxy-manager/instances/* 2>/dev/null)"
assert_eq "没有重启 Core" 000 "$(count_calls restart)$(count_calls stop)$(count_calls start)"
assert_contains "输出说明不会被自动重新开启" "$OUT" "不会被自动重新开启"
# 之后任何自动检测都不会重新开启
APM_RESOURCE_AUTO=1
: > "$STUBLOG"
resource_auto_detect >/dev/null 2>&1
assert_eq "关闭后自动检测不重新开启" off "$(resource_mode)"
assert_eq "关闭后没有调用 lowmem" 0 "$(grep -c . "$STUBLOG")"
assert_contains "状态显示用户关闭" "$(resource_status 2>&1)" "已关闭 (用户选择"
APM_RESOURCE_AUTO=0
ready r7; setmem 256; resource_enable >/dev/null 2>&1; : > "$STUBLOG"
resource_disable >/dev/null 2>&1
assert_eq "lowmem 没启用时不调用关闭" 0 "$(stubcount disable)"
assert_eq "仍然记录关闭" off "$(resource_mode)"
ready r8; resource_enable >/dev/null 2>&1; resource_protect_enable --yes >/dev/null 2>&1; setlm yes
lowmem_disable() { echo disable >> "$STUBLOG"; return 1; }
OUT=$(resource_disable 2>&1)
assert_eq "恢复失败返回 1" 1 $?
assert_eq "恢复失败时监控仍是启用" auto "$(resource_mode)"
assert_contains "恢复失败的提示" "$OUT" "没有完全成功"
lowmem_disable() { echo disable >> "$STUBLOG"; echo "STUB lowmem disable"; setlm no; }
ready r9; resource_enable >/dev/null 2>&1; resource_disable >/dev/null 2>&1
resource_enable >/dev/null 2>&1
assert_eq "手动重新启用" auto "$(resource_mode)"

# ---- 首次自动检测: 只开监控 不改系统参数 不需要确认 ----
APM_RESOURCE_AUTO=1
ready a1
: > "$STUBLOG"
OUT=$(resource_auto_detect 2>&1)
assert_contains "首次检测自动开启监控" "$OUT" "检测到受支持的 Core (singbox) 已自动开启监控"
assert_eq "记录为 auto" auto "$(resource_mode)"
assert_eq "来源是自动检测" auto "$(kv_get "$(CONF)" decided_by)"
assert_eq "自动检测没有调用 lowmem" 0 "$(grep -c . "$STUBLOG")"
assert_eq "自动检测没有开启保护" unset "$(resource_protection)"
assert_contains "64 档只推荐不应用" "$OUT" "resource protect enable"
: > "$STUBLOG"
resource_auto_detect >/dev/null 2>&1
assert_eq "已有记录时不再检测" 0 "$(grep -c . "$STUBLOG")"
ready a2; APM_RESOURCE_AUTO=0
resource_auto_detect >/dev/null 2>&1
assert_eq "APM_RESOURCE_AUTO=0 时不检测" unset "$(resource_mode)"
APM_RESOURCE_AUTO=1
ready a3
env_is_root() { return 1; }
resource_auto_detect >/dev/null 2>&1
assert_eq "非 root 不写记录" unset "$(resource_mode)"
env_is_root() { [ "${APM_EUID:-}" = 0 ]; }
new_s a4; setmem 64; setevents 0 0
resource_auto_detect >/dev/null 2>&1
assert_eq "没有受支持的 Core 不记录" unset "$(resource_mode)"
APM_RESOURCE_AUTO=0

# ---- 资源状态 依据 oom_kill 与 max 事件的变化 不用 current 不用百分比 ----
ready l1
setevents 0 0
assert_eq "无 OOM 无记录: 正常" normal "$(resource_level | cut -d'|' -f1)"
setevents 2 10
assert_eq "有 OOM 无记录: 危险" danger "$(resource_level | cut -d'|' -f1)"
_res_events; _res_record
assert_eq "记录了计数" 2 "$(kv_get "$(LAST)" oom_kill)"
assert_eq "OOM 没有新增: 警告" warning "$(resource_level | cut -d'|' -f1)"
assert_contains "警告原因" "$(resource_level)" "没有新增"
setevents 3 10
assert_eq "OOM 新增: 危险" danger "$(resource_level | cut -d'|' -f1)"
rm -f "$(LAST)"; setevents 0 5
_res_events; _res_record
assert_eq "max 没增加: 正常" normal "$(resource_level | cut -d'|' -f1)"
setevents 0 9
assert_eq "max 增加: 警告" warning "$(resource_level | cut -d'|' -f1)"
assert_contains "警告原因是回收压力" "$(resource_level)" "内存回收压力增加"
rm -f "$A/sys/fs/cgroup/memory.events"
assert_eq "读不到事件: 未知" unknown "$(resource_level | cut -d'|' -f1)"
assert_not_contains "不虚构状态" "$(resource_level)" "正常"
# 状态页不用 current 判断 current 顶到限制也是正常
setevents 0 0; rm -f "$(LAST)"
printf 'MemTotal: 65536 kB\nMemFree: 1 kB\nMemAvailable: 1 kB\nSwapTotal: 0 kB\nSwapFree: 0 kB\n' > "$A/proc/meminfo"
assert_eq "内存几乎用满但没有事件: 仍是正常" normal "$(resource_level | cut -d'|' -f1)"

# ---- CLI ----
ready c1
OUT=$("$PM" resource status 2>&1)
assert_eq "resource status" 0 $?
assert_contains "CLI 状态页标题" "$OUT" "资源管理"
"$PM" resource bogus >/dev/null 2>&1
assert_eq "未知子命令返回 2" 2 $?
assert_contains "帮助里有 resource" "$("$PM" help 2>&1)" "resource status | enable | disable"
# 安装 sing-box 后的首次检测 (大内存只监控)
new_s c2; setmem 2048; setevents 0 0
OUT=$(APM_RESOURCE_AUTO=1 "$PM" sing-box install 2>&1)
assert_eq "install 成功" 0 $?
assert_contains "install 后首次检测自动开启监控" "$OUT" "已自动开启监控"
assert_eq "install 后记录 auto" auto "$(kv_get "$(CONF)" mode)"
assert_eq "自动启用记录来源" auto "$(kv_get "$(CONF)" decided_by)"
# 用户关闭后再 install 不重新开启 (sing-box update 同理不触发检测)
"$PM" resource disable >/dev/null 2>&1
"$PM" sing-box update --force >/dev/null 2>&1
assert_eq "update 不改变选择" off "$(kv_get "$(CONF)" mode)"

# ---- 边界: 公共层不引用 Core 内部 适配层不调用公共层的启用关闭 ----
assert_eq "公共层不引用 singbox 函数或常量" 0 "$(grep -v '^[[:space:]]*#' "$T_ROOT/lib/resource.sh" | grep -cE '(singbox_|sb_|_sb_|SB_|sbh)')"
assert_eq "适配层不调用公共层启用与关闭" 0 "$(grep -v '^[[:space:]]*#' "$T_ROOT/lib/resource_singbox.sh" | grep -cE 'resource_(enable|disable|auto_detect)|lowmem_')"

# ---- TUI 独立入口 ----
ready t1
OUT=$(printf '0\n' | ( tui_run ) 2>&1)
assert_contains "主菜单有资源管理" "$OUT" "7. 资源管理"
SBMENU=$(awk '/^tui_singbox_menu\(\)/ { f = 1 } f { print } f && /^}/ { exit }' "$T_ROOT/lib/tui.sh")
assert_contains "取到了 sing-box 子菜单函数" "$SBMENU" "tui_singbox_menu"
assert_not_contains "不在 sing-box 子菜单里" "$SBMENU" "资源管理"
OUT=$(printf '7\n0\n0\n' | ( tui_run ) 2>&1)
assert_contains "进入资源管理页" "$OUT" "资源管理"
assert_contains "未启用时提供启用监控" "$OUT" "启用资源监控"
assert_contains "64 档提供开启保护且说明先显示变更" "$OUT" "开启低内存保护（先显示具体变更，确认后才修改系统参数）"
resource_enable >/dev/null 2>&1
OUT=$(printf '7\n0\n0\n' | ( tui_run ) 2>&1)
assert_contains "启用时提供关闭" "$OUT" "关闭资源管理"
assert_contains "关闭项说明会记住选择" "$OUT" "不会被自动重新开启"
# 开启保护: 先看变更 输入 n 取消 (统一确认 回车即同意)
: > "$STUBLOG"
OUT=$(printf '7\n2\nn\n0\n0\n' | ( tui_run ) 2>&1)
assert_contains "TUI 显示将要修改的内容" "$OUT" "PLAN-OUTPUT"
assert_contains "取消提示" "$OUT" "已取消"
assert_eq "取消后保护没有开启" unset "$(resource_protection)"
assert_eq "取消时只做了预览" 0 "$(grep -c "^enable --light$" "$STUBLOG")"
OUT=$(printf '7\n2\n\n\n0\n0\n' | ( tui_run ) 2>&1)
assert_eq "确认后保护开启" on "$(resource_protection)"
assert_eq "确认后才应用" 1 "$(grep -c "^enable --light$" "$STUBLOG")"
OUT=$(printf '7\n0\n0\n' | ( tui_run ) 2>&1)
assert_contains "保护开启后提供关闭保护" "$OUT" "关闭系统级保护（恢复 APM 修改过的参数，不覆盖你之后改过的值）"
OUT=$(printf '7\n2\n\n0\n0\n' | ( tui_run ) 2>&1)
assert_eq "TUI 关闭保护后记为 off" off "$(resource_protection)"
assert_eq "监控仍启用" auto "$(resource_mode)"
OUT=$(printf '7\n1\n\n0\n0\n' | ( tui_run ) 2>&1)
assert_eq "TUI 关闭资源管理后记录为 off" off "$(resource_mode)"

# ---- 生命周期: 多次打开关闭 TUI 没有遗留进程 也没有任何常驻监控 ----
ready z1; resource_enable >/dev/null 2>&1
i=0
while [ "$i" -lt 5 ]; do
    printf '7\n0\n0\n' | ( tui_run ) >/dev/null 2>&1
    i=$((i + 1))
done
assert_eq "反复打开资源管理页后没有遗留子进程" 0 "$(ps -o pid= --ppid $$ 2>/dev/null | wc -l | tr -d ' ')"
# 资源管理公共层不创建任何后台进程 服务 定时任务
assert_eq "公共层没有后台进程语法" 0 "$(grep -v '^[[:space:]]*#' "$T_ROOT/lib/resource.sh" | grep -cE '&[[:space:]]*$|nohup|setsid|supervise-daemon|crontab|rc-update|rc-service|sleep ')"
assert_eq "适配层没有后台进程语法" 0 "$(grep -v '^[[:space:]]*#' "$T_ROOT/lib/resource_singbox.sh" | grep -cE '&[[:space:]]*$|nohup|setsid|supervise-daemon|crontab|rc-update|rc-service|sleep ')"
assert_eq "资源管理没有调用 ss ps netstat" 0 "$(grep -v '^[[:space:]]*#' "$T_ROOT/lib/resource.sh" "$T_ROOT/lib/resource_singbox.sh" | grep -cE '\b(ss|ps|netstat|top|dmesg)\b[[:space:]]+-?')"
# 保护用轻量模式 (没有常驻进程)
assert_contains "保护调用的是轻量模式" "$(grep 'lowmem_enable' "$T_ROOT/lib/resource.sh" | grep -v '^[[:space:]]*#')" "--light"

# ---- 产品定位: 独立一级入口 不属于任何 Core 不因 Core 类型隐藏或改变用户选择 ----
# 只有 Snell: 入口仍在主菜单 页面明确显示暂不支持 不假装支持
new_s q1; setmem 64; setevents 0 0
"$PM" snell install --port 20000 --psk-stdin >/dev/null 2>&1 <<EOF
ResourceSnellPskNotSecret0123456789
EOF
OUT=$(printf '0\n' | ( tui_run ) 2>&1)
assert_contains "只有 Snell 时主菜单仍有资源管理入口" "$OUT" "7. 资源管理"
OUT=$(printf '7\n0\n0\n' | ( tui_run ) 2>&1)
assert_contains "只有 Snell 时页面显示暂不支持" "$OUT" "暂不支持：Snell"
assert_contains "只有 Snell 时显示没有受支持的 Core" "$OUT" "受支持的 Core：没有"
assert_not_contains "不虚假宣称已启用保护" "$OUT" "系统级保护：已开启"
# 命令行入口是顶层命令 与 Core 子命令无关
assert_contains "帮助里 resource 是顶层命令" "$("$PM" help 2>&1 | grep '^  resource')" "资源管理"
assert_eq "sing-box 子命令里没有 resource" 0 "$("$PM" sing-box help 2>&1 | grep -c 'resource')"
assert_eq "snell 子命令里没有 resource" 0 "$("$PM" snell help 2>&1 | grep -c 'resource')"
# 任何 Core 安装成功后都做首次检测 Snell 安装不会启用 (没有适配层)
new_s q2; setmem 2048; setevents 0 0
APM_RESOURCE_AUTO=1 "$PM" snell install --port 20000 --psk-stdin >/dev/null 2>&1 <<EOF
ResourceSnellPskNotSecret0123456789
EOF
assert_eq "只装 Snell 不产生资源管理记录" unset "$(resource_mode)"
# 随后安装 sing-box 才启用
APM_RESOURCE_AUTO=1 "$PM" sing-box install >/dev/null 2>&1
assert_eq "再装 sing-box 后启用" auto "$(resource_mode)"
# 用户关闭后 Core 类型变化 (卸载再装 sing-box 与新增 Snell) 都不覆盖关闭选择
"$PM" resource disable >/dev/null 2>&1
assert_eq "已关闭" off "$(resource_mode)"
"$PM" sing-box uninstall >/dev/null 2>&1
APM_RESOURCE_AUTO=1 "$PM" sing-box install >/dev/null 2>&1
assert_eq "卸载再安装 sing-box 不覆盖关闭选择" off "$(resource_mode)"
"$PM" sing-box uninstall --purge >/dev/null 2>&1
APM_RESOURCE_AUTO=1 "$PM" sing-box install >/dev/null 2>&1
assert_eq "purge 后再安装也不覆盖关闭选择" off "$(resource_mode)"
t_done
