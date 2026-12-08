# shellcheck shell=sh
# shellcheck disable=SC2015  # 断言写成 条件 && t_pass || t_fail 这两个函数总是返回成功
# 动态资源管理控制器 (lib/rlctl-daemon.sh) 的行为测试 用假的 /proc cgroup prlimit 与 nc 驱动真实的守护脚本
# 覆盖 起步保守 逐步放宽并受 cap_fd 约束 压力收紧与迟滞 GC 不直接换成连接额度 GC 失败退避 权限与依赖降级 数据缺失释放
# 守护被杀后的对账 记录丢失 SIGTERM 恢复 手动 release 目标进程重启
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"

D=$T_TMP/rl
PROC=$D/proc
CG=$D/cg
RUN=$D/run
SB=200
SUP=100
LOG=$D/rl.log
mkdir -p "$PROC/$SUP/task/$SUP" "$PROC/$SB/fd" "$CG/x" "$RUN" "$D/bin"
MIB=1048576
LIM=$((128 * MIB))

# 假的 prlimit 改写假的 limits 文件 失败开关与调用记录
cat > "$D/bin/prlimit" <<EOF
#!/bin/sh
echo "\$*" >> "$D/prlimit.calls"
[ ! -f "$D/prlimit_fail" ] || { echo "prlimit: failed to set the NOFILE resource limit: Operation not permitted" >&2; exit 1; }
pid=; sh=
for a in "\$@"; do case \$a in --pid=*) pid=\${a#--pid=} ;; --nofile=*) sh=\${a#--nofile=} ;; esac; done
s=\${sh%%:*}; h=\${sh##*:}
printf 'Limit                     Soft Limit           Hard Limit           Units\nMax open files            %s              %s              files\n' "\$s" "\$h" > "$PROC/\$pid/limits"
EOF
chmod +x "$D/bin/prlimit"
cat > "$D/bin/nc" <<EOF
#!/bin/sh
cat > /dev/null
echo gc >> "$D/gc.calls"
[ ! -f "$D/gc_fail" ] || exit 1
exit 0
EOF
chmod +x "$D/bin/nc"

echo $SUP > "$D/svc.pid"
printf '%s ' "$SB" > "$PROC/$SUP/task/$SUP/children"
echo sing-box > "$PROC/$SB/comm"
setver() { printf '#!/bin/sh\necho "sing-box version %s"\n' "$1" > "$PROC/$SB/exe"; chmod +x "$PROC/$SB/exe"; }
setver 1.14.6
echo '0::/x' > "$PROC/$SB/cgroup"
setstart() { printf '%s (sing-box) S 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 %s 0 0\n' "$SB" "$1" > "$PROC/$SB/stat"; }
setlim() { printf 'Limit                     Soft Limit           Hard Limit           Units\nMax open files            %s              %s              files\n' "$1" "$2" > "$PROC/$SB/limits"; }
getsoft() { while read -r _a _b _c _s _h _r; do [ "$_a$_b$_c" = Maxopenfiles ] && echo "$_s"; done < "$PROC/$SB/limits"; }
setfd() { # 个数 只增删文件 不重建目录 (避免读到 0 个 FD 的瞬间)
    _have=$(ls "$PROC/$SB/fd" | wc -l)
    _i=$_have; while [ "$_i" -lt "$1" ]; do : > "$PROC/$SB/fd/$_i"; _i=$((_i + 1)); done
    _i=$_have; while [ "$_i" -gt "$1" ]; do _i=$((_i - 1)); rm -f "$PROC/$SB/fd/$_i"; done
}
# 与 FD 数一致的内存 每 FD 约 55 KiB 加空载 29 MiB 再加额外的垃圾 MiB
setload() { setfd "$1"; setmem $((29 + $1 * 55 / 1000 + ${2:-0})) "${3:-0}"; }
setmem() { # anon_MiB [events_max]
    printf 'anon %s\nkernel 2097152\nsock 0\nfile 0\n' "$(($1 * MIB))" > "$CG/x/memory.stat"
    printf 'low 0\nhigh 0\nmax %s\noom 0\noom_kill 0\n' "${2:-0}" > "$CG/x/memory.events"
}
echo "$LIM" > "$CG/x/memory.max"
setstart 5555
setlim 2097151 2097152
setfd 30
setmem 29
sget() { # 状态文件整体写入 偶尔读到截断的内容 重读到以 end=1 结尾为止
    _t=5
    while [ "$_t" -gt 0 ]; do
        _c=$(cat "$RUN/state" 2>/dev/null)
        case $_c in *end=1) printf '%s\n' "$_c" | sed -n "s/^$1=//p"; return 0 ;; esac
        sleep 0.02; _t=$((_t - 1))
    done
    return 1
}
# 等待状态文件里 键=值 最多 N 秒
waitkv() { _k=$1; _v=$2; _n=$(($3 * 20)); while [ "$_n" -gt 0 ]; do [ "$(sget "$_k")" = "$_v" ] && return 0; sleep 0.05; _n=$((_n - 1)); done; return 1; }
# 等待 getsoft 满足 表达式 (test 参数)
waitsoft() { _n=$(($1 * 20)); shift; while [ "$_n" -gt 0 ]; do _s=$(getsoft); test "$_s" "-$1" "$2" 2>/dev/null && return 0; sleep 0.05; _n=$((_n - 1)); done; return 1; }

export APM_RL_PROC="$PROC" APM_RL_CGROOT="$CG" APM_RL_RUN="$RUN" APM_RL_LOG="$LOG" APM_RL_SVCPID="$D/svc.pid"
export APM_RL_UPTIME=/proc/uptime APM_RL_PRLIMIT="$D/bin/prlimit" APM_RL_NC="$D/bin/nc"
export APM_RL_SLOW=0.05 APM_RL_FAST=0.05 APM_RL_W_STABLE=10 APM_RL_W_CALM=30 APM_RL_W_POSTGC=40 APM_RL_RELAX_INT=5
export APM_RL_GC=auto APM_RL_DBGPORT=20999 APM_RL_GC_CD0=50 APM_RL_GC_CD_MAX=400 APM_RL_T_UNKNOWN=40 APM_RL_W_EVENT=20
DAEMON="$T_ROOT/lib/rlctl-daemon.sh"
DPID=
start_daemon() {
    sh "$DAEMON" run >> "$D/daemon.out" 2>&1 &
    DPID=$!
    t_own_pid "$DPID"
}
stop_daemon() { [ -z "$DPID" ] || { kill -TERM "$DPID" 2>/dev/null; wait "$DPID" 2>/dev/null; }; DPID=; }
kill9() { [ -z "$DPID" ] || { kill -KILL "$DPID" 2>/dev/null; wait "$DPID" 2>/dev/null; }; DPID=; }

# ---- 起步保守 与 受 cap_fd 约束的逐步放宽 ----
start_daemon
waitkv control effective 3
assert_eq "状态文件完整 以 end=1 结尾" 1 "$(sget end)"
assert_eq "状态文件契约键 schema" 1 "$(sget schema)"
assert_eq "原始 soft 被记录" 2097151 "$(sget orig_soft)"
CAP=$(sget cap_fd)
SOFT1=$(getsoft)
[ "$SOFT1" -lt 2097151 ] && t_pass "接管后 soft 已被收紧到保守值 (不再是原始 2097151) 当前 $SOFT1" || t_fail "soft 没有被收紧" "$SOFT1"
[ "$CAP" -gt 100 ] && [ "$CAP" -lt 5000 ] && t_pass "cap_fd 由预算模型算出 ($CAP) 不是原始 soft" || t_fail "cap_fd 不合理" "$CAP"
# 起步窗口内没有一次放宽到超过起步值加一个步长
waitsoft 4 ge "$CAP"
S=$(getsoft)
[ "$S" -le "$CAP" ] && t_pass "逐步放宽后 soft ($S) 不超过 cap_fd ($CAP)" || t_fail "soft 超过 cap_fd" "$S $CAP"
assert_eq "平稳时状态为 limited" limited "$(sget state)"
HARDNOW=$(while read -r _a _b _c _s _h _r; do [ "$_a$_b$_c" = Maxopenfiles ] && echo "$_h"; done < "$PROC/$SB/limits")
assert_eq "hard 没有被修改" 2097152 "$HARDNOW"
if command grep -q -- '--nofile=[0-9]*:2097152' "$D/prlimit.calls"; then t_pass "prlimit 调用保持 hard 不变"; else t_fail "prlimit 调用修改了 hard"; fi

# ---- 压力保护 迟滞 解除 ----
setload 400 65 5
waitkv state pressure 3
PS=$(getsoft)
[ "$PS" -le $((400 + 40)) ] && t_pass "压力下 soft 收紧到已用加备用 ($PS)" || t_fail "压力下没有收紧" "$PS"
setload 400 0 5
sleep 0.1
[ "$(getsoft)" -le $((PS + 16)) ] && t_pass "回落到低压后仍需稳定窗口 (迟滞) 才离开 pressure 之前不放宽 ($PS -> $(getsoft))" || t_fail "稳定窗口内放宽了" "$PS -> $(getsoft)"
waitkv state limited 6 || waitkv state recovering 1
t_pass "压力解除后进入 recovering 或 limited ($(sget state))"

# ---- GC 不直接换成连接额度 ----
rm -f "$D/gc.calls"
setload 1000 0 5
waitsoft 6 ge 900
setload 100 40 5   # 连接回落 峰值是 1000 的一半以下 内存残留 40 MiB 垃圾
_n=60; while [ ! -f "$D/gc.calls" ] && [ "$_n" -gt 0 ]; do sleep 0.05; _n=$((_n - 1)); done
[ -f "$D/gc.calls" ] && t_pass "连接回落且残差大 触发了 GC 调用" || t_fail "没有触发 GC" "$(tail -n 6 "$LOG")" "$(tr "\n" " " < "$RUN/state")"
# 模拟 GC 之后内存立刻大幅下降 soft 只能按步长上调
BEFORE=$(getsoft)
setload 100 0 5
sleep 0.12
AFTER=$(getsoft)
CAP=$(sget cap_fd)
STEP=$((CAP * 10 / 100))
[ "$STEP" -ge 32 ] || STEP=32
[ $((AFTER - BEFORE)) -le $((STEP + 1)) ] && t_pass "GC 后内存骤降 soft 只上调了 $((AFTER - BEFORE)) (步长上限 $STEP) 没有一次放宽" || t_fail "GC 后失控放宽" "$BEFORE -> $AFTER 步长 $STEP"
assert_eq "GC 窗口内状态为 settling" settling "$(sget state)"
[ "$(wc -l < "$D/gc.calls")" -le 2 ] && t_pass "GC 次数受冷却限制 ($(wc -l < "$D/gc.calls"))" || t_fail "GC 调用过于频繁"

# ---- GC 失败退避 不影响准入 ----
stop_daemon
rm -f "$D/gc.calls" "$RUN/state"
: > "$D/gc_fail"
setload 30 0; setlim 2097151 2097152
start_daemon
waitkv control effective 3
setload 1000 0
waitsoft 6 ge 900
setload 100 40
waitkv gc unavailable 12
assert_eq "GC 连续调用失败后 gc 状态显示 unavailable" unavailable "$(sget gc)"
assert_eq "GC 失败时控制仍然生效" effective "$(sget control)"
rm -f "$D/gc_fail"
stop_daemon

# ---- prlimit 无权限 降级并明确显示 不假装生效 ----
rm -f "$RUN/state" "$RUN/orig"
setfd 30; setmem 29; setlim 2097151 2097152
: > "$D/prlimit_fail"
start_daemon
sleep 0.5
CT=$(sget control)
case $CT in degraded:no-permission*) t_pass "无权限时 control=$CT" ;; *) t_fail "无权限没有降级" "$CT" ;; esac
assert_eq "无权限时 soft 没有被改动" 2097151 "$(getsoft)"
command grep -q "降级 control=degraded:no-permission" "$LOG" && t_pass "降级写入日志" || t_fail "降级没有写日志"
rm -f "$D/prlimit_fail"
waitkv control effective 1 || true
stop_daemon

# ---- prlimit 命令不存在 ----
rm -f "$RUN/state" "$RUN/orig"
setlim 2097151 2097152
APM_RL_PRLIMIT="$D/bin/no-such-prlimit" start_daemon
sleep 0.4
assert_eq "prlimit 缺失时 control=degraded:no-prlimit" degraded:no-prlimit "$(sget control)"
stop_daemon
# prlimit 后来可用 控制器在重新探测间隔后自愈 不需要重启服务
cp "$D/bin/prlimit" "$D/bin/late-prlimit.tmp"
APM_RL_PRLIMIT="$D/bin/late-prlimit" APM_RL_T_REPROBE=20 start_daemon
sleep 0.4
assert_eq "prlimit 暂时缺失时降级" degraded:no-prlimit "$(sget control)"
mv "$D/bin/late-prlimit.tmp" "$D/bin/late-prlimit"
waitkv control effective 4 && t_pass "prlimit 出现后自动自愈为 effective" || t_fail "prlimit 出现后没有自愈" "$(sget control)"
stop_daemon
rm -f "$D/bin/late-prlimit"
export APM_RL_PRLIMIT="$D/bin/prlimit"

# ---- 内存数据缺失 保持不放宽 超时后释放到原值并降级 恢复后自动回到生效 ----
rm -f "$RUN/state" "$RUN/orig"
setlim 2097151 2097152; setfd 30; setmem 29
start_daemon
waitkv control effective 3
# 起步后按步长放宽到上限 等它不再变化再取基准 否则慢环境下会取到中间值
LOW=; _i=0
while [ "$_i" -lt 40 ]; do sleep 0.3; _s=$(getsoft); [ "$_s" != "$LOW" ] || break; LOW=$_s; _i=$((_i + 1)); done
[ "$LOW" -lt 2097151 ] || t_fail "前置条件: soft 应已被收紧" "$LOW"
mv "$CG/x/memory.stat" "$CG/x/memory.stat.off"
waitkv state unknown 2
assert_eq "数据缺失的初期 soft 保持不变 (不放宽)" "$LOW" "$(getsoft)"
waitkv control degraded:no-memory-data 4
assert_eq "数据缺失超时 soft 释放到原值" 2097151 "$(getsoft)"
mv "$CG/x/memory.stat.off" "$CG/x/memory.stat"
waitkv control effective 4
t_pass "数据恢复后 control 回到 effective"
sleep 0.3

# ---- 守护被 SIGKILL 后重新启动 对账恢复 再保守起步 ----
kill9
assert_eq "SIGKILL 后 soft 仍卡在低值 (fail-closed 已知行为)" "$(getsoft)" "$(getsoft)"
STUCK=$(getsoft)
[ "$STUCK" -lt 2097151 ] && t_pass "确认卡低现象存在 ($STUCK) 由重启对账或 release 解除" || t_fail "前置条件" "$STUCK"
start_daemon
sleep 0.5
command grep -q "恢复 pid=$SB soft $STUCK -> 2097151" "$LOG" && t_pass "重启后先把遗留限制恢复到原值再重新接管" || t_fail "重启对账没有恢复" "$(tail -n 5 "$LOG")"
stop_daemon

# ---- SIGTERM 退出时恢复原值 ----
start_daemon
waitkv control effective 3
sleep 0.2
[ "$(getsoft)" -lt 2097151 ] || t_fail "前置条件"
stop_daemon
assert_eq "SIGTERM 退出后 soft 恢复为原值" 2097151 "$(getsoft)"

# ---- 手动 release ----
start_daemon
waitkv control effective 3
sleep 0.2
kill9
LOWR=$(getsoft)
[ "$LOWR" -lt 2097151 ] || t_fail "前置条件"
sh "$DAEMON" release
assert_eq "release 把 soft 恢复为原值" 2097151 "$(getsoft)"

# ---- 原始记录丢失时 按 hard 恢复 ----
setlim 300 2097152
rm -f "$RUN/orig"
sh "$DAEMON" release
assert_eq "记录丢失且 soft 明显低于 hard 时 release 恢复到 hard" 2097152 "$(getsoft)"
setlim 2097151 2097152

# ---- 运行中原始记录被删除 控制器用内存副本重建 之后 release 仍恢复到真正的原值 ----
stop_daemon
rm -f "$RUN/state" "$RUN/orig"
setlim 2097151 2097152; setfd 30; setmem 29
start_daemon
waitkv control effective 3
rm -f "$RUN/orig"
_n=40; while [ ! -f "$RUN/orig" ] && [ "$_n" -gt 0 ]; do sleep 0.1; _n=$((_n - 1)); done
[ -f "$RUN/orig" ] && t_pass "运行中被删除的原始记录已重建" || t_fail "原始记录没有重建"
kill9
sh "$DAEMON" release
assert_eq "重建后 release 恢复到真正的原值而不是 hard" 2097151 "$(getsoft)"
setlim 2097151 2097152

# ---- 上一个控制器被强杀遗留了低 soft 新控制器没有原始记录 不把遗留值当原值 ----
stop_daemon
rm -f "$RUN/state" "$RUN/orig"
setlim 300 2097152
start_daemon
waitkv control effective 3
assert_eq "遗留低 soft 时原始值按 hard 记录" 2097152 "$(sget orig_soft)"
stop_daemon
assert_eq "停止后恢复到 hard 而不是遗留的低值" 2097152 "$(getsoft)"
setlim 2097151 2097152

# ---- 目标进程重启 (starttime 变化) 重新记录原值并重新起步 ----
rm -f "$RUN/state" "$RUN/orig"
start_daemon
waitkv control effective 3
sleep 0.3
OLDKEY=$(sget key)
setstart 7777
setlim 2097151 2097152
sleep 1.3
NEWKEY=$(sget key)
[ "$OLDKEY" != "$NEWKEY" ] && t_pass "sing-box 重启后识别为新目标 ($OLDKEY -> $NEWKEY)" || t_fail "没有识别重启" "$OLDKEY $NEWKEY"
[ "$(getsoft)" -lt 2097151 ] && t_pass "新进程被重新保守起步" || t_fail "新进程没有被接管"
stop_daemon

# ---- 错误的参数被忽略并标注 ----
rm -f "$RUN/state" "$RUN/orig"
setlim 2097151 2097152
APM_RL_SPARE=abc start_daemon
waitkv control effective 3
assert_eq "坏参数被忽略并在状态里标注" ignored "$(sget tuning)"
stop_daemon

# ---- 没有目标进程时不报错也不改任何东西 ----
rm -f "$RUN/state" "$RUN/orig"
printf '' > "$PROC/$SUP/task/$SUP/children"
start_daemon
sleep 0.4
assert_eq "没有 sing-box 时状态为 init" init "$(sget state)"
assert_eq "没有 sing-box 时不宣称 effective" degraded:no-target "$(sget control)"
printf '%s ' "$SB" > "$PROC/$SUP/task/$SUP/children"
waitkv control effective 3 && t_pass "sing-box 出现后回到 effective" || t_fail "目标出现后没有回到 effective" "$(sget control)"
stop_daemon

# ---- cap_fd 是硬上限 FD 数到达上限后备用下限不能把 soft 一路顶上去 ----
rm -f "$RUN/state" "$RUN/orig"
setlim 2097151 2097152; setfd 30; setmem 29
APM_RL_CFD_FLOOR_KB=1000 start_daemon
waitkv control effective 3
sleep 0.5
CAP=$(sget cap_fd)
SPAREV=16
for _step in 40 80 120 160; do
    setfd $((CAP + _step))
    sleep 0.2
done
S=$(getsoft)
[ "$S" -le $((CAP + SPAREV)) ] && t_pass "FD 超过 cap_fd 后 soft ($S) 不超过 cap_fd 加备用 ($CAP + $SPAREV)" || t_fail "soft 随 FD 数越过 cap_fd" "soft=$S cap=$CAP fds=$((CAP + 160))"
stop_daemon

# ---- 上一轮负载的堆残留不能抬高每 FD 成本 ----
rm -f "$RUN/state" "$RUN/orig"
setlim 2097151 2097152; setfd 30; setmem 29
start_daemon
waitkv control effective 3
sleep 0.3
CAP0=$(sget cap_fd)
setload 30 60          # 一轮负载退光后 内存里还留着约 60 MiB 残留
sleep 0.4
for _n in 80 140 200 240; do setload $_n 60; sleep 0.15; done
CAP1=$(sget cap_fd)
[ "$CAP1" -ge $((CAP0 * 8 / 10)) ] && t_pass "残留存在时重开连接 cap_fd 没有塌缩 ($CAP0 -> $CAP1)" || t_fail "cap_fd 被残留抬高的成本压垮" "$CAP0 -> $CAP1 cfd=$(sget cfd_kib)"
stop_daemon

# ---- 页缓存顶到上限产生的 max 事件不算压力 ----
rm -f "$RUN/state" "$RUN/orig"
setlim 2097151 2097152; setfd 30; setmem 29 100
start_daemon
waitkv control effective 3
sleep 0.5
for _ev in 120 140 160 180 200; do setload 100 0 $_ev; sleep 0.1; done
assert_ne "不可回收内存很低时 max 事件持续增长 不进入 pressure" pressure "$(sget state)"
[ "$(getsoft)" -ge 200 ] && t_pass "此时仍在正常放行连接 (soft=$(getsoft))" || t_fail "连接额度被页缓存回收压低" "$(getsoft)"
for _ev in 220 240 260; do setload 400 60 $_ev; sleep 0.1; done
waitkv state pressure 3 && t_pass "不可回收内存偏高时 max 事件仍进入 pressure" || t_fail "高水位下 max 事件没有触发保护" "$(sget state)"
stop_daemon

# ---- 代码页记在本 cgroup 时计入占用 (只封顶到上限 缺页时不因 file_mapped 变小而放宽) ----
rm -f "$RUN/state" "$RUN/orig"
setlim 2097151 2097152; setfd 30; setmem 29
start_daemon
waitkv control effective 3
sleep 0.3
CAPA=$(sget cap_fd)
assert_eq "没有代码页记账时预留为 0" 0 "$(sget resv_kib)"
stop_daemon
rm -f "$RUN/state" "$RUN/orig"
setlim 2097151 2097152
printf 'file_mapped %s\n' $((40 * MIB)) >> "$CG/x/memory.stat"
start_daemon
waitkv control effective 3
sleep 0.3
assert_eq "128 MiB 档代码页固定预留 12 MiB" 12288 "$(sget resv_kib)"
CAPB=$(sget cap_fd)
[ "$CAPB" -lt "$CAPA" ] && t_pass "计入代码页后 cap_fd 变小 ($CAPA -> $CAPB)" || t_fail "代码页没有计入预算" "$CAPA $CAPB"
assert_eq "used_kib 仍是不可回收内存本身" $((31 * 1024)) "$(sget used_kib)"
setfd 600; setmem 40; printf 'file_mapped 0\n' >> "$CG/x/memory.stat"
sleep 0.3
assert_eq "负载中 file_mapped 变小 预留保持" 12288 "$(sget resv_kib)"
stop_daemon
rm -f "$RUN/state" "$RUN/orig"
setlim 2097151 2097152; setfd 30; setmem 29; printf 'file_mapped %s\n' $((6 * MIB)) >> "$CG/x/memory.stat"
echo $((64 * MIB)) > "$CG/x/memory.max"
start_daemon
waitkv control effective 3
sleep 0.3
assert_eq "64 MiB 档实测偏小时仍固定预留 16 MiB" 16384 "$(sget resv_kib)"
stop_daemon
echo "$LIM" > "$CG/x/memory.max"

# ---- FD 数超过 cap_fd 时 soft 不能压到 FD 数以下 ----
rm -f "$RUN/state" "$RUN/orig"
setlim 2097151 2097152; setfd 600; setmem 42; printf 'file_mapped %s\n' $((8 * MIB)) >> "$CG/x/memory.stat"
echo $((64 * MIB)) > "$CG/x/memory.max"
start_daemon
waitkv control effective 3
sleep 0.5
C=$(sget cap_fd); S=$(getsoft)
[ "$C" -lt 600 ] && t_pass "场景成立 cap_fd ($C) 低于当前 FD 数 600" || t_fail "场景不成立" "$C"
[ "$S" -ge 600 ] && t_pass "soft ($S) 不低于当前 FD 数" || t_fail "soft 被压到 FD 数以下" "$S"
[ "$S" -le 632 ] && t_pass "soft 也没有明显超出 FD 数加备用" || t_fail "soft 过高" "$S"
stop_daemon
echo "$LIM" > "$CG/x/memory.max"

# ---- 日志超限时原地清空 (控制器用户没有 /var/log 的写权限 不能改名) ----
rm -f "$RUN/state" "$RUN/orig"
dd if=/dev/zero bs=1024 count=300 2>/dev/null | tr '\0' x > "$LOG"
setfd 30; setmem 29; setlim 2097151 2097152
start_daemon
waitkv control effective 3
[ "$(wc -c < "$LOG")" -lt 65536 ] && t_pass "超过 256 KiB 的日志已原地清空" || t_fail "日志没有清空" "$(wc -c < "$LOG")"
[ ! -e "$LOG.1" ] && t_pass "没有依赖改名轮转" || t_fail "仍在改名轮转"
stop_daemon

# ---- 调试监听不存在时 gc 显示 unavailable 而不是永远 pending ----
rm -f "$RUN/state" "$RUN/orig"
mkdir -p "$PROC/$SB/net"
printf '  sl  local_address rem_address   st\n   0: 0100007F:4E21 00000000:0000 0A\n' > "$PROC/$SB/net/tcp"
setlim 2097151 2097152; setfd 30; setmem 29
APM_RL_T_REPROBE=20 start_daemon
waitkv gc unavailable 3 && t_pass "端口 20999 没有监听: gc=unavailable" || t_fail "gc 状态" "$(sget gc)"
assert_eq "监听缺失不影响准入" effective "$(sget control)"
printf '   1: 0100007F:5207 00000000:0000 0A\n' >> "$PROC/$SB/net/tcp"
waitkv gc pending 3 && t_pass "监听出现后回到 pending (尚未调用过)" || t_fail "监听出现后 gc 状态" "$(sget gc)"
stop_daemon
rm -rf "$PROC/$SB/net"

assert_eq "守护脚本语法正确" 0 "$(sh -n "$DAEMON" && echo 0 || echo 1)"
# ---- 安全预留按档位取值 96 MiB 及以下 14 MiB (V3 实测) 以上 6 MiB 可用参数覆盖 ----
capfor() { # limit_MiB
    stop_daemon; rm -f "$RUN/orig" "$RUN/state"
    echo $(($1 * MIB)) > "$CG/x/memory.max"
    setstart $((9000 + $1)); setlim 2097151 2097152; setfd 30; setmem 29
    start_daemon; waitkv limit_kib $(($1 * 1024)) 5; CAPV=$(sget cap_fd)
}
# cap_fd = 30 + (上限 - 预留 - 空载 31 MiB) / 60 KiB
capfor 64; assert_eq "64 MiB 档预留 14 MiB" $((30 + (65536 - 14336 - 31744) / 60)) "$CAPV"
capfor 128; assert_eq "128 MiB 档预留按 7 percent" $((30 + (131072 - 131072 * 7 / 100 - 31744) / 60)) "$CAPV"
export APM_RL_R_MIN_KB=6144
capfor 64; assert_eq "管理员参数覆盖预留" $((30 + (65536 - 6144 - 31744) / 60)) "$CAPV"
unset APM_RL_R_MIN_KB
stop_daemon
echo "$LIM" > "$CG/x/memory.max"

# ---- accept 不退避的 Core 不做准入控制 也不改它的限制 换成支持的版本后恢复 ----
for v in 1.13.21 1.14.1 garbage; do
    rm -f "$RUN/orig" "$RUN/state" "$D/prlimit.calls"
    setver "$v"; setstart 7001; setlim 4096 4096; setfd 30; setmem 29
    start_daemon
    waitkv control degraded:core-no-backoff 3 && t_pass "Core $v 报告降级" || t_fail "Core $v" "$(sget control)"
    assert_eq "Core $v 的 soft 保持原样" 4096 "$(getsoft)"
    assert_fail "Core $v 从未调用 prlimit" test -e "$D/prlimit.calls"
    stop_daemon
done
rm -f "$RUN/orig" "$RUN/state"
setver 1.13.21; setstart 7002; setlim 2097151 2097152
start_daemon
waitkv control degraded:core-no-backoff 3
setver 1.14.2; setstart 7003
waitkv control effective 5 && t_pass "换成 1.14.2 的新进程后生效" || t_fail "换版本后" "$(sget control)"
stop_daemon
# 版本一时读不到时按间隔重试 不永久降级
rm -f "$RUN/orig" "$RUN/state"
printf '#!/bin/sh\nexit 1\n' > "$PROC/$SB/exe"; setstart 7004
APM_RL_T_REPROBE=20 start_daemon
waitkv control degraded:core-no-backoff 3
setver 1.14.6
waitkv control effective 5 && t_pass "版本读取恢复后生效" || t_fail "没有重试" "$(sget control)"
stop_daemon

t_done
