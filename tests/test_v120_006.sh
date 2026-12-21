#!/bin/sh
# shellcheck shell=sh
# V120-006 内存资源统计口径与 TUI 展示优化专项测试
. "$(dirname "$0")/lib.sh"
t_load common environment state core model policy txn report client snell singbox sbhealth lowmem resource resource_singbox tui

export APM_TUI_ANSI=0

# 1. cgroup v2 现场真实数值用例 (64 MiB 容器卸载 Core 后文件缓存主导)
A="$T_TMP/v120_006_v2"
export APM_SYSROOT="$A"
mkdir -p "$A/proc/self" "$A/sys/fs/cgroup" "$A/etc/alpine-proxy-manager" "$A/var/lib/alpine-proxy-manager"
printf 'MemTotal: 1048576 kB\nMemFree: 500000 kB\nMemAvailable: 800000 kB\nSwapTotal: 65536 kB\nSwapFree: 62388 kB\n' > "$A/proc/meminfo"
printf '0::/\n' > "$A/proc/self/cgroup"
printf '%s\n' $((64 * 1048576)) > "$A/sys/fs/cgroup/memory.max"
printf '37580800\n' > "$A/sys/fs/cgroup/memory.current"
printf '%s\n' $((64 * 1048576)) > "$A/sys/fs/cgroup/memory.swap.max"
printf '3223552\n' > "$A/sys/fs/cgroup/memory.swap.current"
cat > "$A/sys/fs/cgroup/memory.stat" <<'EOF'
anon 408944
file 32442941
kernel 4634705
shmem 10485
file_dirty 10485
file_writeback 0
inactive_file 32432128
active_file 0
slab_reclaimable 1205862
slab_unreclaimable 555745
EOF

env_probe_memory
assert_eq "有效上限 64 MiB" "$((64 * 1048576))" "$ENV_MEM_LIMIT"
assert_eq "当前总占用不变" "37580800" "$ENV_MEM_CUR"
assert_eq "估算工作集 = current - inactive_file" "5148672" "$ENV_MEM_WORKSET"
assert_eq "文件页缓存 file" "32442941" "$ENV_MEM_FILE"
assert_eq "非活跃文件缓存 inactive_file" "32432128" "$ENV_MEM_INACTIVE_FILE"
assert_eq "内核内存 kernel" "4634705" "$ENV_MEM_KERNEL"
assert_eq "可回收 slab" "1205862" "$ENV_MEM_SLAB_RECLAIM"
assert_eq "不可回收 slab" "555745" "$ENV_MEM_SLAB_UNRECLAIM"
assert_eq "cgroup Swap 当前" "3223552" "$ENV_SWAP_CUR"

mt=$(_tui_mem_text)
assert_contains "主菜单含总占用" "$mt" "内存：35 / 64 MiB"
assert_contains "主菜单标注含缓存与估算工作集" "$mt" "含缓存，估算工作集 4 MiB"

rd=$(resource_detail 2>&1)
assert_contains "详情含估算工作集" "$rd" "估算工作集：4 MiB"
assert_contains "详情说明卸载后缓存可回收" "$rd" "不代表进程泄漏"
assert_contains "详情含文件页缓存" "$rd" "文件页缓存：30 MiB"
assert_contains "详情含内核与 Slab" "$rd" "内核与 Slab：4 MiB"
assert_contains "详情含 cgroup Swap" "$rd" "cgroup Swap：3 MiB / 64 MiB"

doc=$(report_doctor 2>&1 || true)
assert_contains "doctor 含估算工作集" "$doc" "估算工作集：4 MiB"
assert_contains "doctor 含 cgroup Swap" "$doc" "cgroup Swap：3 MiB / 64 MiB"

# 2. 缺 inactive_file 时工作集留空，不冒充总量或 0
sed -i '/^inactive_file /d' "$A/sys/fs/cgroup/memory.stat"
env_probe_memory
assert_eq "缺 inactive_file 时 workset 为空" "" "$ENV_MEM_WORKSET"
mt=$(_tui_mem_text)
assert_eq "缺 inactive_file 时主菜单降级为简洁总量" "内存：35 / 64 MiB" "$mt"

# 3. 异常下溢 (inactive_file > memory.current) 时工作集留空
printf 'inactive_file 99999999\n' >> "$A/sys/fs/cgroup/memory.stat"
env_probe_memory
assert_eq "inactive_file > current 时 workset 为空" "" "$ENV_MEM_WORKSET"
assert_not_contains "下溢时不显示估算工作集" "$(_tui_mem_text)" "估算工作集"

# 4. 裸机 meminfo 回退不计算 cgroup 工作集
A="$T_TMP/v120_006_bare"
export APM_SYSROOT="$A"
mkdir -p "$A/proc"
printf 'MemTotal: 131072 kB\nMemFree: 65536 kB\nMemAvailable: 98304 kB\nSwapTotal: 0 kB\nSwapFree: 0 kB\n' > "$A/proc/meminfo"
env_probe_memory
assert_eq "裸机回退 workset 为空" "" "$ENV_MEM_WORKSET"
assert_eq "裸机主菜单不显示含缓存估算" "内存：32 / 128 MiB" "$(_tui_mem_text)"

t_done
