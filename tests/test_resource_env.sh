# shellcheck shell=sh
# shellcheck disable=SC2329,SC2317,SC2034  # 桩函数与变量由被测代码间接使用
# V110-001 主动控制写入的 sing-box 运行参数块: 写入 合并 不覆盖管理员设置 移除 状态 以及启用 关闭 卸载路径
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
t_load common environment state core model policy txn report client snell singbox sbhealth lowmem resource resource_singbox

A=$T_TMP/root
APM_SYSROOT=$A
export APM_SYSROOT
F=$A/etc/conf.d/sing-box
fresh() { rm -rf "$A"; mkdir -p "$A/etc/conf.d"; }

# 写入与移除
fresh
out=$(resource_adapter_singbox_env_apply)
assert_contains "写入提示需要重启且不自动重启" "$out" "APM 不会自动重启"
assert_eq "写入 disablethp" 1 "$(grep -cxF 'export GODEBUG=disablethp=1' "$F")"
assert_eq "写入 GOGC" 1 "$(grep -cxF 'export GOGC=50' "$F")"
assert_not_contains "不写 GOMEMLIMIT" "$(cat "$F")" GOMEMLIMIT
out=$(resource_adapter_singbox_env_apply)
assert_eq "重复写入没有输出" "" "$out"
assert_eq "重复写入只有一个块" 1 "$(grep -c 'apm-resource-env begin' "$F")"
resource_adapter_singbox_env_remove >/dev/null
assert_fail "原本没有文件时移除后删除文件" test -e "$F"

# 保留管理员内容
fresh
printf 'rc_ulimit="-n 4096"\n' > "$F"
cp "$F" "$A/orig"
resource_adapter_singbox_env_apply >/dev/null
resource_adapter_singbox_env_remove >/dev/null
assert_ok "移除后与原文件逐字节一致" cmp "$F" "$A/orig"

# 管理员已设置的变量不覆盖
fresh
printf 'export GOGC=200\n' > "$F"
out=$(resource_adapter_singbox_env_apply)
assert_contains "说明不覆盖 GOGC" "$out" "GOGC APM 不覆盖"
assert_not_contains "没有写 GOGC=50" "$(cat "$F")" "GOGC=50"
assert_contains "仍写 disablethp" "$(cat "$F")" "disablethp=1"
fresh
printf 'export GODEBUG=x509sha1=1\nexport GOGC=80\n' > "$F"
cp "$F" "$A/orig"
resource_adapter_singbox_env_apply >/dev/null
assert_ok "两个都已设置时不改文件" cmp "$F" "$A/orig"
fresh
printf '# GOGC 的说明\n' > "$F"
resource_adapter_singbox_env_apply >/dev/null
assert_contains "注释不算管理员设置" "$(cat "$F")" "export GOGC=50"

# 权限 属主 符号链接 与原本就空的文件
fresh
printf 'export TOKEN=x\n' > "$F"
chmod 600 "$F"
resource_adapter_singbox_env_apply >/dev/null
assert_eq "写入后保持 0600" 600 "$(stat -c %a "$F")"
resource_adapter_singbox_env_remove >/dev/null
assert_eq "移除后保持 0600" 600 "$(stat -c %a "$F")"
fresh
printf 'keep=1\n' > "$A/real"
ln -s "$A/real" "$F"
resource_adapter_singbox_env_apply >/dev/null
assert_ok "符号链接保持为链接" test -L "$F"
assert_contains "改写的是链接指向的文件" "$(cat "$A/real")" "disablethp=1"
fresh
: > "$F"
resource_adapter_singbox_env_apply >/dev/null
resource_adapter_singbox_env_remove >/dev/null
assert_ok "原本就有的空文件保留" test -f "$F"
fresh
printf '%s\nexport GOGC=50\n\n%s\nkeep=1\n' "$RSB_ENV_BEGIN" "$RSB_ENV_END" > "$F"
SYSROOT=$A
say() { :; }
err() { :; }
eval "$(sed -n '/^remove_core_env() {/,/^}/p' "$T_ROOT/install.sh")"
remove_core_env
assert_eq "卸载脚本与产品一致 空行不算改动" "keep=1" "$(cat "$F")"

# 与静态模式的块互不影响
fresh
printf '%s\nexport GOMEMLIMIT=40MiB\n%s\n' "$RSB_BEGIN" "$RSB_END" > "$F"
cp "$F" "$A/orig"
resource_adapter_singbox_env_apply >/dev/null
resource_adapter_singbox_env_remove >/dev/null
assert_ok "静态模式的块原样保留" cmp "$F" "$A/orig"

# 被管理员改过的块 与缺结束标记的块 不动
fresh
printf '%s\nexport GOGC=300\n%s\nkeep=1\n' "$RSB_ENV_BEGIN" "$RSB_ENV_END" > "$F"
cp "$F" "$A/orig"
resource_adapter_singbox_env_apply >/dev/null 2>&1
resource_adapter_singbox_env_remove >/dev/null 2>&1
assert_ok "改过的块不改写不删除" cmp "$F" "$A/orig"
fresh
printf '%s\nexport GOGC=50\nkeep=1\n' "$RSB_ENV_BEGIN" > "$F"
cp "$F" "$A/orig"
resource_adapter_singbox_env_remove >/dev/null 2>&1
assert_ok "缺结束标记时不删除后续内容" cmp "$F" "$A/orig"

# 状态
fresh
assert_eq "没有块 none" none "$(resource_adapter_singbox_env_state)"
resource_adapter_singbox_env_apply >/dev/null
core_discover() { CF_PID=4242; }
assert_eq "读不到进程环境 unknown" unknown "$(resource_adapter_singbox_env_state)"
mkdir -p "$A/proc/4242"
printf 'PATH=/bin\000' > "$A/proc/4242/environ"
assert_eq "旧进程 pending" pending "$(resource_adapter_singbox_env_state)"
printf 'GODEBUG=disablethp=1\000GOGC=50\000' > "$A/proc/4242/environ"
assert_eq "重启后 applied" applied "$(resource_adapter_singbox_env_state)"
printf 'GODEBUG=disablethp=1\000' > "$A/proc/4242/environ"
assert_eq "只带一个仍是 pending" pending "$(resource_adapter_singbox_env_state)"

# 关闭路径: 即使控制器从未装上也移除块
fresh
resource_adapter_singbox_env_apply >/dev/null
resource_adapter_singbox_dynamic_disable >/dev/null 2>&1
assert_fail "dynamic_disable 移除运行参数" test -e "$F"

# 运行参数移除失败时控制器仍要拆掉
fresh
(
    resource_adapter_singbox_env_remove() { return 1; }
    _snell_run() { printf '%s\n' "$*" >> "$T_TMP/calls"; }
    resource_adapter_singbox_dynamic_release() { return 0; }
    mkdir -p "$A/etc/init.d"
    printf '# apm-managed: apm-rlctl\n' > "$A$RSB_RL_INIT"
    ! resource_adapter_singbox_dynamic_disable >/dev/null 2>&1
)
assert_eq "移除失败返回非零" 0 $?
assert_contains "仍然停止控制器" "$(cat "$T_TMP/calls")" "rc-service apm-rlctl stop"
assert_fail "仍然删除服务文件" test -e "$A$RSB_RL_INIT"

# 启用路径: 控制器起得来才写 起不来不留
# 内存档位门槛
(
    FAKEMEM=$((64 * 1048576))
    env_probe_memory() { ENV_MEM_LIMIT=$FAKEMEM; }
    core_discover() { CF_VERSION_REPORTED=1.14.6; }
    out=$(resource_adapter_singbox_dynamic_prereq 2>&1) && exit 1
    case $out in *"96 MiB"*) exit 0 ;; esac
    exit 1
)
assert_eq "64 MiB 拒绝启用并说明" 0 $?

# Core 版本门槛 1.14.2
core_discover() { CF_VERSION_REPORTED=$FAKEVER; }
for v in 1.14.2 1.14.6 1.15.0-alpha.1 2.0.0; do
    FAKEVER=$v
    assert_ok "支持 $v" _rsb_core_backoff_ok
done
for v in 1.13.21 1.14.1 1.14.0-rc.1 "" unknown 1.14; do
    FAKEVER=$v
    assert_fail "不支持 ${v:-空版本}" _rsb_core_backoff_ok
done
FAKEVER=1.13.21
fresh
out=$(resource_adapter_singbox_dynamic_enable off "" 2>&1)
assert_contains "旧 Core 说明原因" "$out" "需要 1.14.2"
assert_fail "旧 Core 不写运行参数" test -e "$F"
_snell_run() { return 0; }
resource_adapter_singbox_dynamic_prereq() { return 0; }
resource_adapter_singbox_dynamic_kv() { printf 'control=effective\n'; }
fresh
resource_adapter_singbox_dynamic_enable off "" >/dev/null 2>&1
assert_contains "启用成功后写入" "$(cat "$F" 2>/dev/null)" "disablethp=1"
fresh
resource_adapter_singbox_dynamic_kv() { printf 'control=degraded:no-permission:x\n'; }
resource_adapter_singbox_dynamic_enable off "" >/dev/null 2>&1
assert_fail "权限不足时不写运行参数" test -e "$F"

# 卸载脚本的独立清理
fresh
printf 'keep=1\n' > "$F"
cp "$F" "$A/orig"
resource_adapter_singbox_env_apply >/dev/null
SYSROOT=$A
say() { :; }
err() { printf '%s\n' "$*"; }
eval "$(sed -n '/^remove_core_env() {/,/^}/p' "$T_ROOT/install.sh")"
remove_core_env
assert_ok "卸载移除块且保留其他内容" cmp "$F" "$A/orig"
fresh
printf '%s\nexport GOGC=300\n%s\n' "$RSB_ENV_BEGIN" "$RSB_ENV_END" > "$F"
cp "$F" "$A/orig"
remove_core_env >/dev/null
assert_ok "卸载不动改过的块" cmp "$F" "$A/orig"

t_done
