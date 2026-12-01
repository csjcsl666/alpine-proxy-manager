#!/bin/sh
# shellcheck shell=sh
# D176 Core 默认版本分档: 首次安装按实际有效内存字节数 低于 120 MiB 默认 v1.13.21 达到 120 MiB 及以上默认 v1.14.6
# 与资源管理自动启用策略 (60 MiB 以上 128 MiB 以下首次自动开启动态) 是两个独立的阈值 不共用
# sing-box update 不指定版本: 按内存档位给出推荐版本 有升级变化需要确认 当前高于推荐不降级 相同时明确提示 指定版本按指定执行
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
t_load common environment state core model policy txn report client snell singbox sbhealth resource resource_singbox

PM="$T_ROOT/bin/proxy-manager"
if ! mk_elf_stub "$T_TMP/probe" "probe"; then
    t_skip "ELF 桩只支持 x86_64, test_singbox_default_release.sh 全部跳过"
    t_done
    exit $?
fi
# shellcheck source=tests/sb_common.sh
. "$(dirname "$0")/sb_common.sh"

APM_RESOURCE_AUTO=1
export APM_RESOURCE_AUTO
setb() { # 有效内存字节数 (必须是 1024 的倍数, 写入 meminfo 的 kB)
    printf 'MemTotal: %s kB\nMemFree: 1000 kB\nMemAvailable: 1000 kB\nSwapTotal: 0 kB\nSwapFree: 0 kB\n' "$(($1 / 1024))" > "$A/proc/meminfo"
    rm -f "$A/sys/fs/cgroup/memory.max"
    # 动态资源管理的观察守护需要 cgroup v2 的 memory.events
    mkdir -p "$A/sys/fs/cgroup"
    printf '0::/\n' > "$A/proc/self/cgroup"
    printf 'low 0\nhigh 0\nmax 0\noom 0\noom_kill 0\n' > "$A/sys/fs/cgroup/memory.events"
    # 模拟的发布包校验和跟着默认版本走 (低于 120 MiB 用 v1.13.21)
    if [ "$1" -lt 125829120 ]; then use_sha "$SHA_LOW"; else use_sha "$SHA_DEF"; fi
}
installed() { core_discover singbox; printf '%s' "$CF_VERSION_EXACT"; }
fresh() { # 名称 字节数
    new_s "$1"
    setb "$2"
    OUT=$("$PM" sing-box install 2>&1)
}
MIB=1048576
THR=$((120 * MIB))

# ---- 纯函数: 阈值与独立性 ----
assert_eq "Core 默认版本阈值是 120 MiB 的字节数" 125829120 "$SINGBOX_DEFAULT_TIER_BYTES"
assert_eq "低档默认" v1.13.21 "$SINGBOX_DEFAULT_RELEASE_LOW"
assert_eq "高档默认" v1.14.6 "$SINGBOX_DEFAULT_RELEASE_HIGH"
if grep -q 'SINGBOX_DEFAULT_TIER_BYTES' "$T_ROOT/lib/resource.sh" "$T_ROOT/lib/resource_singbox.sh"; then t_fail "Core 默认版本阈值没有被资源管理引用"; else t_pass "Core 默认版本阈值没有被资源管理引用 (两个阈值独立)"; fi

# ---- 首次安装边界 (按字节) ----
for case in "64 MiB:$((64 * MIB)):v1.13.21" "59 MiB:$((59 * MIB)):v1.13.21" "低 1 KiB 于阈值:$((THR - 1024)):v1.13.21" "恰好 120 MiB:$THR:v1.14.6" "高 1 KiB 于阈值:$((THR + 1024)):v1.14.6" "标称 128 MB 实际约 122 MiB:$((122 * MIB)):v1.14.6" "128 MiB:$((128 * MIB)):v1.14.6" "256 MiB:$((256 * MIB)):v1.14.6" "1024 MiB:$((1024 * MIB)):v1.14.6"; do
    name=${case%%:*}
    rest=${case#*:}
    bytes=${rest%%:*}
    want=${rest#*:}
    fresh d1 "$bytes"
    assert_eq "首次安装默认版本 [$name]" "$want" "$(installed)"
done
fresh d2 $((THR - 1024))
assert_contains "输出默认版本依据 (低档)" "$OUT" "默认版本：首次安装按有效内存选择"
assert_contains "依据写出低于 120 MiB" "$OUT" "低于 120 MiB"
fresh d3 $((THR + 1024))
assert_contains "依据写出达到 120 MiB 及以上" "$OUT" "达到 120 MiB 及以上"
# 显示值四舍五入不参与判断: 119.99 MiB 显示成 120 MiB 但字节数低于阈值 用低档
fresh d4 $((THR - 1024))
assert_eq "119.99 MiB 即使显示为 120 MiB 也按字节判断为低档" v1.13.21 "$(installed)"
# 无法确定内存: 按低档
new_s d5
printf 'MemFree: 1000 kB\n' > "$A/proc/meminfo"
rm -f "$A/sys/fs/cgroup/memory.max"
use_sha "$SHA_LOW"
OUT=$("$PM" sing-box install 2>&1)
assert_eq "无法确定有效内存时按低档" v1.13.21 "$(installed)"
assert_contains "说明无法确定" "$OUT" "无法确定有效内存"

# ---- 所有档位都可以手动选择其他版本 ----
new_s m1
setb $((64 * MIB))
use_sha "$SHA_DEF"
"$PM" sing-box install --release v1.14.6 >/dev/null 2>&1
assert_eq "低内存机器手动选择 v1.14.6" v1.14.6 "$(installed)"
new_s m2
setb $((256 * MIB))
use_sha "$SHA_LOW"
"$PM" sing-box install --release v1.13.21 >/dev/null 2>&1
assert_eq "高内存机器手动选择 v1.13.21" v1.13.21 "$(installed)"
OUT=$("$PM" sing-box info 2>&1)
assert_not_contains "手动选择没有默认版本说明" "$OUT" "默认版本：首次安装"

# ---- 资源管理自动启用策略独立 (60 MiB 到不足 128 MiB 首次自动开启动态) 与 Core 默认版本阈值是两个定义 ----
# 同一批字节数 分别问两个独立的判断 (动态守护的启动在 test_resource.sh 里有完整覆盖)
pick() { _sb_pick_default_release_bytes "$1"; }
for case in "59 MiB:$((59 * MIB)):unsupported:v1.13.21" "60 MiB:$((60 * MIB)):dynamic:v1.13.21" "低于 Core 阈值 1 字节:$((THR - 1)):dynamic:v1.13.21" "恰好 Core 阈值 120 MiB:$THR:dynamic:v1.14.6" "标称 128 MB 实际 122 MiB:$((122 * MIB)):dynamic:v1.14.6" "低于资源阈值 1 字节:$((128 * MIB - 1)):dynamic:v1.14.6" "恰好 128 MiB:$((128 * MIB)):none:v1.14.6" "256 MiB:$((256 * MIB)):none:v1.14.6"; do
    name=${case%%:*}; rest=${case#*:}; bytes=${rest%%:*}; rest=${rest#*:}; pol=${rest%%:*}; core=${rest#*:}
    assert_eq "资源自动策略 [$name]" "$pol" "$(resource_first_policy "$bytes")"
    assert_eq "Core 默认版本 [$name]" "$core" "$(pick "$bytes")"
done
# 手动切换资源模式不改变已安装的 Core 版本 (两者相互独立)
fresh r5 $((256 * MIB))
V0=$(installed)
"$PM" resource mode off >/dev/null 2>&1
assert_eq "切换资源管理模式不改变 Core 版本" "$V0" "$(installed)"

# ---- sing-box update 不指定版本 ----
META_SUM() { cksum < "$(META)"; }
BIN_SUM() { cksum < "$A/usr/local/bin/sing-box"; }
# 256 MiB 机器上现有 v1.13.21 (用户手动选择): 推荐 v1.14.6 是升级 需要确认
new_s u1
setb $((256 * MIB))
use_sha "$SHA_LOW"
"$PM" sing-box install --release v1.13.21 >/dev/null 2>&1
B0=$(BIN_SUM); M0=$(META_SUM)
use_sha "$SHA_DEF"
OUT=$("$PM" sing-box update --plan 2>&1)
RC=$?
assert_eq "--plan 有升级变化时返回 10" 10 "$RC"
assert_contains "--plan 显示推荐版本" "$OUT" "按有效内存推荐的 release：v1.14.6"
assert_eq "--plan 不改动二进制" "$B0" "$(BIN_SUM)"
OUT=$("$PM" sing-box update 2>&1)
RC=$?
assert_eq "没有 --yes 时升级被拒绝" 4 "$RC"
assert_contains "说明需要确认" "$OUT" "需要确认才会更换版本"
assert_eq "拒绝后二进制不变" "$B0" "$(BIN_SUM)"
assert_eq "拒绝后元数据不变" "$M0" "$(META_SUM)"
OUT=$("$PM" sing-box update --yes 2>&1)
RC=$?
assert_eq "--yes 确认后升级成功" 0 "$RC"
assert_eq "升级到推荐版本" v1.14.6 "$(installed)"
# 已经是推荐版本
OUT=$("$PM" sing-box update 2>&1)
assert_eq "已是推荐版本返回 0" 0 $?
assert_contains "明确提示已经是当前推荐版本" "$OUT" "已经是当前推荐版本"
"$PM" sing-box update --plan >/dev/null 2>&1
assert_eq "已是推荐版本时 --plan 返回 0" 0 $?
# 64 MiB 机器上现有 v1.14.6 (用户手动选择): 高于推荐 v1.13.21 不静默降级
new_s u2
setb $((64 * MIB))
use_sha "$SHA_DEF"
"$PM" sing-box install --release v1.14.6 >/dev/null 2>&1
B0=$(BIN_SUM); M0=$(META_SUM)
use_sha "$SHA_LOW"
OUT=$("$PM" sing-box update --yes 2>&1)
RC=$?
assert_eq "当前高于推荐时返回 0 且不降级" 0 "$RC"
assert_contains "说明不会自动降级" "$OUT" "不会自动降级"
assert_eq "不降级: 版本不变" v1.14.6 "$(installed)"
assert_eq "不降级: 二进制不变" "$B0" "$(BIN_SUM)"
assert_eq "不降级: 元数据不变" "$M0" "$(META_SUM)"
# 指定版本按用户指定执行 (降级由用户明确要求)
OUT=$("$PM" sing-box update v1.13.21 2>&1)
RC=$?
assert_eq "指定版本按指定执行" 0 "$RC"
assert_eq "指定的降级生效" v1.13.21 "$(installed)"
assert_contains "指定降级有降级提示" "$OUT" "这是降级"
# 指定一个与推荐不同的版本 在高内存机器上
new_s u3
setb $((256 * MIB))
use_sha "$SHA_DEF"
"$PM" sing-box install >/dev/null 2>&1
use_sha "$SHA_LOW"
"$PM" sing-box update v1.13.21 >/dev/null 2>&1
assert_eq "高内存机器上用户指定 v1.13.21 生效" v1.13.21 "$(installed)"
# 当前版本未知 (没有元数据的损坏状态) 时 按推荐
# APM 自身的更新不更换 Core: 由 test_manager_update.sh 覆盖 (升级 Manager 不重启 Core 不改配置与元数据)

t_done
