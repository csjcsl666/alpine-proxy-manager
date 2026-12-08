#!/bin/sh
# shellcheck shell=sh
# 动态资源管理控制器 (V110-001) OpenRC 服务 apm-rlctl 通过 /bin/sh 直接运行本文件 以 sing-box 用户运行
# 独立的最小脚本 不加载 Manager 的任何模块 稳态不 fork 外部命令 (只有改限制 调用 GC 与轮转日志时才派生)
#
# 做什么
#   用 prlimit 运行期调整 sing-box 进程的 RLIMIT_NOFILE soft (只改 soft 不改 hard 不超过原始 soft) 作为连接准入手段
#   上限 cap_fd 由内存档位的预算模型算出 (慢变量) 瞬时余量只能收紧 不能把 soft 放宽到 cap_fd 之上
#   放宽有速率限制 观察窗口与迟滞 GC 只在连接回落且内存残差较大时作为回收辅助 不参与放宽计算
# 不做什么
#   不杀连接 不重启 Core 不改 Core 配置 不改 hard 不使用 sudo 不扩大权限 不记录连接地址 端口 流量内容 凭据
# 局限
#   RLIMIT 不是内存硬保护 已建立连接 Go 堆垃圾 协程栈的增长它管不住
#   周期采样抓不到毫秒级峰值
# 子命令  run (常驻)  release (恢复原始 soft)  status (显示状态文件)
# 测试用环境变量  APM_RL_COMM APM_SYSROOT APM_RL_PROC APM_RL_CGROOT APM_RL_RUN APM_RL_LOG APM_RL_SVCPID APM_RL_PRLIMIT APM_RL_ONCE=1
# 参数默认值见下 可由 /etc/conf.d/apm-rlctl 里的 export APM_RL_<名字>=值 覆盖 (时间单位厘秒 内存单位 KiB)
set -u

R=${APM_SYSROOT:-}
PROC=${APM_RL_PROC:-$R/proc}
CGROOT=${APM_RL_CGROOT:-$R/sys/fs/cgroup}
RUN=${APM_RL_RUN:-$R/run/apm-rlctl}
LOGF=${APM_RL_LOG:-$R/var/log/apm-rlctl.log}
SVCPID=${APM_RL_SVCPID:-$R/run/sing-box.pid}
UPTIME=${APM_RL_UPTIME:-$PROC/uptime}
PRLIMIT=${APM_RL_PRLIMIT:-prlimit}
TARGET_COMM=${APM_RL_COMM:-sing-box}     # 目标进程名 (仅测试用 例如以 gcompat 运行的 glibc 构建进程名是装载器)
NCBIN=${APM_RL_NC:-nc}

GC=${APM_RL_GC:-off}                    # auto 才会调用 /debug/gc
DBGPORT=${APM_RL_DBGPORT:-}             # 回环调试监听端口 没有则 GC 不可用
R_MIN_KB=${APM_RL_R_MIN_KB:-6144}       # 安全预留下限
MIN_LIMIT_KB=${APM_RL_MIN_LIMIT_KB:-98304} # 内存上限不超过它时不做准入控制 (64 MiB 实测不达标) 只用于测试时改小
R_PCT=${APM_RL_R_PCT:-7}               # 安全预留占上限的比例
CFD_FLOOR_KB=${APM_RL_CFD_FLOOR_KB:-60} # 每个 FD 的内存成本下限 (实测每连接约 111 KiB 含 2 个 FD)
SPARE=${APM_RL_SPARE:-16}               # 永远保留给 sing-box 内部使用的备用 FD
INIT_FDS=${APM_RL_INIT_FDS:-64}         # 新目标起步时允许的新增 FD
P_HIGH=${APM_RL_P_HIGH:-90}             # 使用率达到它且内存仍在增长 进入压力保护 (百分比)
P_CRIT=${APM_RL_P_CRIT:-95}             # 使用率达到它无论是否增长都进入压力保护
GROW_KB=${APM_RL_GROW_KB:-1024}         # 一个观察窗口内增加超过它算增长
W_GROW=${APM_RL_W_GROW:-100}            # 增长观察窗口 (厘秒)
W_EVENT=${APM_RL_W_EVENT:-500}          # memory.events 的 max 增量视为压力的窗口
P_EVENT=${APM_RL_P_EVENT:-85}           # 占用低于它时 max 增量只是页缓存回收 不算压力 (百分比)
FILE_KEEP_KB=${APM_RL_FILE_KEEP_KB:-0} # 代码页记在本 cgroup 时固定预留的内存 0 表示按上限取 96 MiB 及以下 16 MiB 以上 12 MiB
FILE_SEEN_KB=${APM_RL_FILE_SEEN_KB:-2048} # file_mapped 超过它才认为代码页记在本 cgroup
W_STABLE=${APM_RL_W_STABLE:-300}        # 收紧 压力 GC 之后允许放宽前的最小稳定窗口
W_CALM=${APM_RL_W_CALM:-1000}           # 压力条件消失持续多久才退出压力保护
W_POSTGC=${APM_RL_W_POSTGC:-200}        # GC 之后禁止放宽的窗口 (回弹在 0.5 到 1 秒内 GC 同时记为一次收紧 所以实际按 W_STABLE 即 3 秒放宽)
RELAX_INT=${APM_RL_RELAX_INT:-100}      # 两次放宽之间的最小间隔
STEP_MIN=${APM_RL_STEP_MIN:-32}         # 每次放宽的最小 FD 数
STEP_PCT=${APM_RL_STEP_PCT:-10}         # 每次放宽占 cap_fd 的比例
GC_CD0=${APM_RL_GC_CD0:-3000}           # GC 冷却初值
GC_CD_MAX=${APM_RL_GC_CD_MAX:-30000}    # GC 冷却上限
G_MIN_KB=${APM_RL_G_MIN_KB:-8192}       # 触发 GC 的内存残差下限
G_MIN_PCT=${APM_RL_G_MIN_PCT:-10}       # 触发 GC 的内存残差占上限的比例
W_PEAK=${APM_RL_W_PEAK:-6000}           # 连接峰值的记忆窗口
T_REPROBE=${APM_RL_T_REPROBE:-1000}       # 降级后重新探测权限的间隔 (厘秒) 条件恢复即自愈
T_UNKNOWN=${APM_RL_T_UNKNOWN:-3000}     # 内存数据缺失多久后释放限制并降级
T_REBASE=${APM_RL_T_REBASE:-30000}      # 空闲多久后允许重设空载基线
F0_DEFAULT=${APM_RL_F0_DEFAULT:-30}     # 空闲时 sing-box 的 FD 数 (取到更小的值就更新)
FAST=${APM_RL_FAST:-0.3}
MID=${APM_RL_MID:-0.5}                # 压力下的采样周期 (秒)
SLOW=${APM_RL_SLOW:-1}                  # 平静时的采样周期 (秒)
GC_FAILS_MAX=3
TIGHT_MIN=16                            # 收紧幅度小于它不写 避免频繁派生进程

# 取数值参数 非数字回到默认 避免坏配置让控制器算错
_num() { case $1 in ''|*[!0-9]*) return 1 ;; esac; return 0; }
for _n in R_MIN_KB MIN_LIMIT_KB R_PCT CFD_FLOOR_KB SPARE INIT_FDS P_HIGH P_CRIT GROW_KB W_GROW W_EVENT P_EVENT FILE_KEEP_KB FILE_SEEN_KB W_STABLE W_CALM W_POSTGC RELAX_INT STEP_MIN STEP_PCT GC_CD0 GC_CD_MAX G_MIN_KB G_MIN_PCT W_PEAK T_REPROBE T_UNKNOWN T_REBASE F0_DEFAULT; do
    eval "_v=\$$_n"
    _num "$_v" && continue
    TUNING_BAD=yes
    case $_n in R_MIN_KB|MIN_LIMIT_KB|FILE_KEEP_KB) eval "$_n=0" ;; *) eval "$_n=1" ;; esac
done
# 采样周期允许小数 非法值回到默认
for _n in FAST MID SLOW; do
    eval "_v=\$$_n"
    case $_v in ''|*[!0-9.]*|*.*.*|.*|*.) eval "$_n=1"; TUNING_BAD=yes ;; esac
done
[ "$CFD_FLOOR_KB" -ge 1 ] || CFD_FLOOR_KB=1
[ "$R_PCT" -le 90 ] || R_PCT=90

mkdir -p -- "$RUN" 2>/dev/null

NOW=0
now_cs() { # 设置 NOW (厘秒) 不派生进程
    local _a
    read -r _a _ < "$UPTIME" 2>/dev/null || { NOW=$((NOW + 100)); return 1; }
    NOW=${_a%.*}${_a#*.}
}

LOGN=0
log() {
    LOGN=$((LOGN + 1))
    printf '%s %s\n' "$NOW" "$*" >> "$LOGF" 2>/dev/null || return 0
    [ $((LOGN % 200)) -ne 0 ] || log_trim
    return 0
}

# 控制器以 sing-box 用户运行 没有 /var/log 的写权限 不能改名轮转 只能原地清空自己拥有的日志文件
log_trim() {
    local _lsz
    _lsz=$(wc -c < "$LOGF" 2>/dev/null) || return 0
    if [ "${_lsz:-0}" -gt 262144 ] 2>/dev/null; then printf '%s 日志超过 256 KiB 已清空\n' "$NOW" > "$LOGF" 2>/dev/null; fi
    return 0
}

# ---- 目标进程与限制 ----

TPID=
TKEY=
find_target() {
    local _sup _c _comm _st
    TPID=
    TKEY=
    read -r _sup < "$SVCPID" 2>/dev/null || return 1
    [ -d "$PROC/$_sup" ] || return 1
    # supervise-daemon 的 pidfile 是监督者 取它的子进程 (children 文件没有结尾换行 read 返回非零但变量已读到)
    read -r _c _ < "$PROC/$_sup/task/$_sup/children" 2>/dev/null
    [ -n "$_c" ] || return 1
    read -r _comm < "$PROC/$_c/comm" 2>/dev/null || return 1
    [ "$_comm" = "$TARGET_COMM" ] || return 1
    _st=$(cat "$PROC/$_c/stat" 2>/dev/null) || return 1
    # shellcheck disable=SC2086
    set -- ${_st##*) }
    TPID=$_c
    TKEY="$_c:${20}"
    return 0
}

# 准入靠文件描述符用尽时 accept 失败实现 sing-box 1.14.2 起才会退避重试
# 更早的版本原地空转 (实测约 60% CPU 数分钟写出 2 GB 日志) 不能对它做准入控制 版本识别不出按不支持处理
core_backoff_ok() { # pid  0 支持 1 版本过低 2 没有读到版本
    local _v _a _b _c
    _v=$("$PROC/$1/exe" version 2>/dev/null | sed -n 's/^sing-box version \([0-9][0-9.]*\).*/\1/p')
    IFS=. read -r _a _b _c <<EOV
$_v
EOV
    _num "$_a" && _num "$_b" && _num "$_c" || return 2
    [ $((_a * 1000000 + _b * 1000 + _c)) -ge 1014002 ]
}

VKEY=
VOK=no
VTRY=
core_supported() { # 读到版本的结果按进程缓存 读不到 (内存紧张时可能发生) 隔 T_REPROBE 重试
    [ "$TKEY" != "$VKEY" ] || { [ "$VOK" = yes ]; return; }
    if [ "$VTRY" = "$TKEY" ] && [ $((NOW - VAT)) -lt "$T_REPROBE" ]; then return 1; fi
    VTRY=$TKEY
    VAT=$NOW
    core_backoff_ok "$TPID"
    case $? in
        0) VKEY=$TKEY; VOK=yes; return 0 ;;
        1) VKEY=$TKEY; VOK=no ;;
    esac
    return 1
}

SOFT=
HARD=
read_limits() { # pid
    local _l
    SOFT=
    HARD=
    while read -r _l; do
        case $_l in
            'Max open files'*)
                # shellcheck disable=SC2086
                set -- $_l
                SOFT=$4
                HARD=$5
                break ;;
        esac
    done < "$PROC/$1/limits" 2>/dev/null
    _num "$SOFT" && _num "$HARD"
}

# prlimit 是否可执行 (不用 command -v 单独判断 BusyBox ash 会缓存已执行过的命令位置 文件被移走后仍报告存在)
have_prlimit() {
    local _pp
    _pp=$(command -v "$PRLIMIT" 2>/dev/null) || return 1
    [ -x "$_pp" ]
}

DEG=
degrade() { # 原因 原因变化才记录
    if [ "$DEG" != "$1" ]; then DEG=$1; LAST_EVENT="degraded:$1"; log "降级 control=degraded:$1"; fi
}
undegrade() { [ -z "$DEG" ] || { log "恢复 control=effective"; LAST_EVENT=recovered; DEG=; }; }

# 修改 soft 并校验确实生效 失败立即降级并记录 绝不静默
setsoft() { # pid soft hard
    local _err
    have_prlimit || { degrade no-prlimit; return 1; }
    _err=$("$PRLIMIT" --pid="$1" --nofile="$2:$3" 2>&1) || { degrade "no-permission:$(printf %s "$_err" | tr -c 'A-Za-z0-9:._=,-' '_' | cut -c1-60)"; return 1; }
    read_limits "$1" || { degrade verify-unreadable; return 1; }
    [ "$SOFT" = "$2" ] || { degrade "verify-mismatch:want=$2,got=$SOFT"; return 1; }
    return 0
}

# 无副作用的权限探测 把 soft 写成与当前相同的值
probe_perm() { # pid
    local _err
    read_limits "$1" || { degrade verify-unreadable; return 1; }
    have_prlimit || { degrade no-prlimit; return 1; }
    _err=$("$PRLIMIT" --pid="$1" --nofile="$SOFT:$HARD" 2>&1) || { degrade "no-permission:$(printf %s "$_err" | tr -c 'A-Za-z0-9:._=,-' '_' | cut -c1-60)"; return 1; }
    undegrade
    return 0
}

ORIG_KEY=
ORIG_SOFT=
ORIG_HARD=
ORIG_MEM=
load_orig() { ORIG_KEY=; ORIG_SOFT=; ORIG_HARD=; [ -r "$RUN/orig" ] && read -r ORIG_KEY ORIG_SOFT ORIG_HARD < "$RUN/orig"; _num "$ORIG_SOFT" && _num "$ORIG_HARD"; }

# 把目标恢复到原始 soft 记录丢失时按 hard 恢复 (新进程默认 soft 接近 hard)
restore() {
    local _want _old
    find_target || return 0
    read_limits "$TPID" || return 1
    _old=$SOFT
    _want=$HARD
    if load_orig && [ "$ORIG_KEY" = "$TKEY" ]; then
        _want=$ORIG_SOFT
    elif [ "$SOFT" -ge $((HARD - 1)) ] 2>/dev/null; then
        return 0
    fi
    if [ "$SOFT" != "$_want" ]; then
        if setsoft "$TPID" "$_want" "$HARD"; then log "恢复 pid=$TPID soft $_old -> $_want hard=$HARD"; LAST_EVENT=restored; return 0; fi
        return 1
    fi
    return 0
}

# ---- 内存读取 ----

CGDIR=
CGL=
find_cgroup() { # 从目标进程所在 cgroup 向上 取数值上限最小的一层
    local _p _d _m _best
    CGDIR=
    CGL=
    _best=
    _p=$(sed -n 's/^0:://p' "$PROC/$TPID/cgroup" 2>/dev/null | head -n 1)
    [ "$_p" = / ] && _p=
    _d=$_p
    while :; do
        if [ -r "$CGROOT$_d/memory.max" ] && [ -r "$CGROOT$_d/memory.stat" ]; then
            read -r _m < "$CGROOT$_d/memory.max" 2>/dev/null
            if _num "$_m" && [ "$_m" -gt 0 ] && { [ -z "$_best" ] || [ "$_m" -le "$_best" ]; }; then _best=$_m; CGDIR=$CGROOT$_d; fi
        fi
        [ -n "$_d" ] || break
        _d=${_d%/*}
    done
    [ -n "$CGDIR" ] && CGL=$_best
}

UK=
FMK=0
RESV=0
MAXEV=
mem_read() { # 设置 UK (anon+kernel+sock KiB) FMK (file_mapped KiB) MAXEV 失败返回非零
    local _k _v _a _b _s _m _L
    UK=
    MAXEV=
    [ -n "$CGDIR" ] || return 1
    read -r _L < "$CGDIR/memory.max" 2>/dev/null || return 1
    _num "$_L" || return 1
    CGL=$_L
    _a=; _b=; _s=; _m=
    while read -r _k _v; do
        case $_k in anon) _a=$_v ;; kernel) _b=$_v ;; sock) _s=$_v ;; file_mapped) _m=$_v ;; esac
        [ -z "$_a" ] || [ -z "$_b" ] || [ -z "$_s" ] || [ -z "$_m" ] || break
    done < "$CGDIR/memory.stat" 2>/dev/null
    _num "$_a" && _num "$_b" && _num "$_s" || return 1
    UK=$(( (_a + _b + _s) / 1024 ))
    _num "$_m" || _m=0
    FMK=$((_m / 1024))
    while read -r _k _v; do
        [ "$_k" = max ] && { MAXEV=$_v; break; }
    done < "$CGDIR/memory.events" 2>/dev/null
    _num "$MAXEV" || MAXEV=0
    return 0
}

# ---- 调试监听 ----

# 目标进程的网络命名空间里调试端口是否在监听 (只读 /proc 不连接) 返回 0 在监听 1 没有 2 无法判断
gc_listening() {
    local _sl _la _ra _st _seen
    _seen=no
    while read -r _sl _la _ra _st _; do
        _seen=yes
        case $_la in *:"$DBGHEX") [ "$_st" = 0A ] && return 0 ;; esac
    done < "$PROC/$TPID/net/tcp" 2>/dev/null
    [ "$_seen" = yes ] || return 2
    return 1
}

# ---- 状态文件 ----

LAST_EVENT=none
RESID=0
PEAKF=0
CONTROL=effective
STATE=init
GCS=off
CAPF=0
F=0
LK=0
UWR=0
write_state() {
    local _ctl
    if [ -n "$DEG" ]; then _ctl="degraded:$DEG"; else _ctl=$CONTROL; fi
    # 一次写完整内容 以 end=1 结尾 读取方遇到缺失 end 的内容重读
    printf 'schema=1\ncontrol=%s\nstate=%s\ngc=%s\nsoft=%s\norig_soft=%s\nfds=%s\ncap_fd=%s\nused_kib=%s\nlimit_kib=%s\npid=%s\nkey=%s\nlast_event=%s\nts_up=%s\ntuning=%s\nresid_kib=%s\npeak_fds=%s\nu0_kib=%s\ncfd_kib=%s\nresv_kib=%s\nend=1\n' \
        "$_ctl" "$STATE" "$GCS" "${CUR:-0}" "${ORIG_SOFT:-0}" "$F" "$CAPF" "$((${UK:-$RESV} - RESV))" "$LK" "${TPID:-0}" "${TKEY:-none}" "$LAST_EVENT" "$NOW" "${TUNING_BAD:+ignored}" "$RESID" "$PEAKF" "${U0V:-0}" "${CFDV:-0}" "$RESV" > "$RUN/state" 2>/dev/null
    UWR=$NOW
}

# ---- 命令 ----

cmd_release() {
    now_cs
    restore
    _rc=$?
    log "release rc=$_rc"
    return "$_rc"
}

cmd_status() {
    if [ -r "$RUN/state" ]; then cat "$RUN/state"; else echo "control=none"; return 1; fi
}

# ---- 主循环 ----

CUR=0
cmd_run() {
    local _tick _lastkey _L _lastprobe _prevF _c _F0 _U0 _cfd _Rk _Ls _inst _um _target _step _want _cap
    local _t_tighten _t_relax _t_event _t_calm _t_gc _gc_cd _gc_pre _gc_wait _gcfails _unknown_since _peakT _idle_since _lastmax _settle_until _prs _calm_ok _gmin _initw _uref _t_uref _t_grow _growing _real _t_reprobe _t_gcprobe _floor _hold _Ub
    _tick=$SLOW
    _lastkey=
    _lastprobe=0
    _prevF=0
    _F0=$F0_DEFAULT
    _U0=0
    _Ub=0
    _cfd=$CFD_FLOOR_KB
    _t_tighten=0
    _t_relax=0
    _t_event=-1000000
    _t_calm=0
    _uref=-1
    _t_reprobe=0
    _t_uref=0
    _t_grow=-1000000
    _t_gc=-1000000
    _t_gcprobe=-1000000
    _gc_cd=$GC_CD0
    _gc_pre=0
    _gc_wait=0
    _gcfails=0
    _unknown_since=0
    PEAKF=0
    _peakT=0
    _idle_since=0
    _lastmax=-1
    _settle_until=0
    _prs=no
    _initw=no
    case $GC:$DBGPORT in auto:[0-9]*) GCS=pending; DBGHEX=$(printf '%04X' "$DBGPORT") ;; *) GCS=off ;; esac
    trap 'now_cs; log "SIGTERM 恢复限制后退出"; restore; write_state; exit 0' TERM INT HUP
    now_cs
    log_trim
    log "启动 R_MIN=${R_MIN_KB}KiB R_PCT=$R_PCT gc=$GCS"
    restore
    while :; do
        _tick=$SLOW
        now_cs
        if ! find_target; then
            STATE=init
            CONTROL=degraded:no-target
            TKEY=
            _lastkey=
            CAPF=0
            F=0
            CUR=0
            [ "$LAST_EVENT" = waiting-target ] || { LAST_EVENT=waiting-target; log "等待目标进程"; }
        elif ! core_supported; then
            # 不支持的 Core 不改它的任何限制
            degrade core-no-backoff
            read_limits "$TPID"
            UK=
            RESV=0
            LK=0
            ORIG_SOFT=
            STATE=init
            _lastkey=
            CAPF=0
            F=0
            CUR=${SOFT:-0}
        else
            CONTROL=effective
            if [ "$TKEY" != "$_lastkey" ]; then
                # 新进程或重启后第一次看到 记录原始 soft 并先收紧到保守起步
                if read_limits "$TPID"; then
                    if load_orig && [ "$ORIG_KEY" = "$TKEY" ]; then :
                    else
                        # 没有对应的原始记录 (首次接管 或记录被删) 且 soft 明显低于 hard 时 多半是上一个控制器被强杀后遗留的限制
                        # 不把它当作原始值记录 (否则永远恢复不回去) 按 hard 记录 新进程的默认 soft 接近 hard
                        _o=$SOFT
                        if [ "$SOFT" -lt $((HARD - 1)) ] 2>/dev/null; then
                            _o=$HARD
                            log "没有原始记录且 soft=$SOFT 明显低于 hard=$HARD 疑似遗留的限制 原始值按 hard 记录"
                        fi
                        printf '%s %s %s\n' "$TKEY" "$_o" "$HARD" > "$RUN/orig.tmp" 2>/dev/null && mv -f -- "$RUN/orig.tmp" "$RUN/orig"
                        load_orig
                    fi
                    ORIG_MEM="$ORIG_KEY $ORIG_SOFT $ORIG_HARD"
                fi
                _lastkey=$TKEY
                _prevF=0
                _cfd=$CFD_FLOOR_KB
                _U0=0
                _Ub=0
                RESV=0
                _unknown_since=0
                _idle_since=$NOW
                PEAKF=0
                _peakT=$NOW
                _settle_until=0
                _initw=yes
                _prs=no
                STATE=init
                LAST_EVENT="new-target:$TKEY"
                log "新目标 $TKEY soft=$SOFT hard=$HARD orig=${ORIG_SOFT:-?}"
                probe_perm "$TPID"
                _lastprobe=$NOW
                find_cgroup
            elif [ -n "$DEG" ] && [ "$DEG" != small-memory ] && [ $((NOW - _lastprobe)) -ge 3000 ]; then
                # 降级时每 30 秒重新探测 权限恢复后自动回到生效 顺便再尝试恢复被卡住的限制
                probe_perm "$TPID" && restore
                _lastprobe=$NOW
            fi
            # 原始 soft 记录被删除时按内存里的副本重建 (不再退回 hard 的近似值)
            if [ ! -r "$RUN/orig" ] && [ -n "$ORIG_MEM" ]; then
                printf '%s\n' "$ORIG_MEM" > "$RUN/orig.tmp" 2>/dev/null && mv -f -- "$RUN/orig.tmp" "$RUN/orig" && log "原始记录丢失 已按内存副本重建"
            fi
            load_orig
            read_limits "$TPID"
            CUR=${SOFT:-0}
            case $DEG in
                no-prlimit|no-permission*|verify-*)
                    if [ $((NOW - _t_reprobe)) -ge "$T_REPROBE" ]; then
                        _t_reprobe=$NOW
                        if probe_perm "$TPID"; then _initw=yes; fi
                    fi ;;
            esac
            [ -n "${ORIG_SOFT:-}" ] || ORIG_SOFT=$HARD
            # 当前 FD 数 (glob 展开是 sh 内建)
            set -- "$PROC/$TPID"/fd/*
            if [ -e "$1" ]; then F=$#; else F=0; fi
            [ "$F" -ge "$_F0" ] || _F0=$F
            if [ -z "$CGDIR" ]; then find_cgroup; fi
            if [ -z "$CGDIR" ]; then
                degrade no-cgroup
                [ -z "${CUR:-}" ] || [ "$CUR" = "$ORIG_SOFT" ] || setsoft "$TPID" "$ORIG_SOFT" "$HARD"
                STATE=unknown
            elif [ $((CGL / 1024)) -le "$MIN_LIMIT_KB" ]; then
                degrade small-memory
                [ -z "${CUR:-}" ] || [ "$CUR" = "$ORIG_SOFT" ] || ! setsoft "$TPID" "$ORIG_SOFT" "$HARD" || CUR=$ORIG_SOFT
                LK=$((CGL / 1024))
                STATE=unknown
            elif ! mem_read; then
                # 内存数据缺失 保持当前限制不放宽 超过 T_UNKNOWN 释放到原值并降级 (避免永久卡低)
                STATE=unknown
                [ "$_unknown_since" -ne 0 ] || _unknown_since=$NOW
                if [ $((NOW - _unknown_since)) -ge "$T_UNKNOWN" ]; then
                    degrade no-memory-data
                    if [ "$CUR" != "$ORIG_SOFT" ] && setsoft "$TPID" "$ORIG_SOFT" "$HARD"; then CUR=$ORIG_SOFT; log "数据缺失超时 释放到原值 soft=$CUR"; fi
                fi
            else
                _unknown_since=0
                case $DEG in no-memory-data|no-cgroup|small-memory) undegrade ;; esac
                # 代码页工作集 一旦看到代码页记在本 cgroup 就固定预留 之后不因 file_mapped 变小 (缺页风暴) 而撤销
                # 取固定值而不是实测值 连接同时断开时积压队列被瞬间接入 内存尖峰快于采样 只能提前留出余量
                if [ "$RESV" -eq 0 ] && [ "$FMK" -ge "$FILE_SEEN_KB" ]; then
                    RESV=$FILE_KEEP_KB
                    if [ "$RESV" -eq 0 ]; then
                        if [ $((CGL / 1024)) -le 98304 ]; then RESV=16384; else RESV=12288; fi
                    fi
                    log "代码页记在本 cgroup file_mapped=${FMK}KiB 预留 ${RESV}KiB"
                fi
                UK=$((UK + RESV))
                LK=$((CGL / 1024))
                _Rk=$((LK * R_PCT / 100))
                [ "$_Rk" -ge "$R_MIN_KB" ] || _Rk=$R_MIN_KB
                _Ls=$((LK - _Rk))
                # 每 FD 成本在线估计 用本轮负载相对最近一次空闲时内存的累计平均 (连接足够多时才估计 且不低于下限) 连接数下降时不更新
                # 不能相对空载基线 U0 计算 上一轮负载的堆残留会被算到本轮少量连接头上 使 cap_fd 长期塌缩
                [ "$F" -gt $((_F0 + 2 * SPARE)) ] || _Ub=$UK
                if [ "$_Ub" -gt 0 ] && [ $((F - _F0)) -ge 100 ] && [ "$F" -ge "$_prevF" ] && [ "$UK" -gt "$_Ub" ]; then
                    _c=$(( (UK - _Ub) / (F - _F0) ))
                    [ "$_c" -ge "$CFD_FLOOR_KB" ] || _c=$CFD_FLOOR_KB
                    [ "$_c" -le $((CFD_FLOOR_KB * 8)) ] || _c=$((CFD_FLOOR_KB * 8))
                    _cfd=$(( (_cfd * 7 + _c * 3) / 10 ))
                    [ "$_cfd" -ge "$CFD_FLOOR_KB" ] || _cfd=$CFD_FLOOR_KB
                fi
                _prevF=$F
                # 空载基线 U0 只在连接基本退光时测量与向下修正 不从增长期的曲线反推 (反推会把增长期的瞬时垃圾误算成每连接成本 把 U0 压到接近 0)
                # 目标进程中途才被看到且已经有大量连接时 用成本下限反推一个起始值 之后连接退光再修正
                if [ "$F" -le $((_F0 + 2 * SPARE)) ]; then
                    if [ "$_U0" -eq 0 ] || [ "$UK" -lt "$_U0" ]; then _U0=$UK; fi
                elif [ "$_U0" -eq 0 ]; then
                    _cap=$((UK - CFD_FLOOR_KB * (F - _F0)))
                    [ "$_cap" -gt 0 ] || _cap=$UK
                    _U0=$_cap
                    _Ub=$_cap
                fi
                U0V=$_U0
                CFDV=$_cfd
                # 预算上限 (慢变量) 与瞬时守卫
                if [ "$_Ls" -gt "$_U0" ]; then CAPF=$((_F0 + (_Ls - _U0) / _cfd)); else CAPF=0; fi
                # 预算很紧时也保留起步量 上限随预算单调 不会比预算耗尽时更小
                [ "$CAPF" -ge $((_F0 + SPARE + INIT_FDS)) ] || CAPF=$((_F0 + SPARE + INIT_FDS))
                if [ "$_Ls" -gt "$UK" ]; then _inst=$((F + (_Ls - UK) / _cfd)); else _inst=$F; fi
                # 备用 FD 下限 跟随当前 FD 数 超过 cap_fd 加备用后冻结在当前 soft 否则会逐 tick 把 soft 顶过 cap_fd
                # 冻结而不是压到 cap_fd 加备用 FD 数已经超过上限时把 soft 压到它以下会让 sing-box 连 DNS 与出站拨号都打不开
                _hold=$((CAPF + SPARE))
                [ "$CUR" -le "$_hold" ] || _hold=$CUR
                _floor=$((F + SPARE))
                [ "$_floor" -le "$_hold" ] || _floor=$_hold
                _target=$CAPF
                [ "$_inst" -ge "$_target" ] || _target=$_inst
                [ "$_target" -ge "$_floor" ] || _target=$_floor
                [ "$_target" -le "$ORIG_SOFT" ] || _target=$ORIG_SOFT
                # 压力信号
                # memory.events 的 max 在页缓存顶到上限被回收时同样增长 这在 Linux 上是常态 (例如 sing-box 自身的代码页记在本 cgroup)
                # 只有不可回收内存本身也偏高时才说明接近 OOM 否则空载的服务器会一直处于压力保护 新连接全部被拒绝
                if [ "$_lastmax" -ge 0 ] && [ "$MAXEV" -gt "$_lastmax" ] && [ $((UK * 100)) -ge $((LK * P_EVENT)) ]; then _t_event=$NOW; fi
                _lastmax=$MAXEV
                # 内存增长观察 单个窗口内增加超过 GROW_KB 算增长 并保持 W_EVENT
                if [ "$_uref" -lt 0 ]; then _uref=$UK; _t_uref=$NOW
                elif [ $((NOW - _t_uref)) -ge "$W_GROW" ]; then
                    if [ $((UK - _uref)) -ge "$GROW_KB" ]; then _t_grow=$NOW; fi
                    _uref=$UK
                    _t_uref=$NOW
                fi
                _growing=no
                [ $((NOW - _t_grow)) -ge "$W_EVENT" ] || _growing=yes
                # 压力 = 高水位且仍在增长 或 极高水位 或 刚发生 max 事件 (Go 堆退光连接后的残留不算压力 它会被后续连接复用)
                _prs_now=no
                # 极高水位只在存在超出空闲的连接时才算压力 连接退光后的 Go 堆残留可被后续连接复用 不能让软限制永远冻结在低位
        if { [ $((UK * 100)) -ge $((LK * P_CRIT)) ] && [ "$F" -gt $((_F0 + 2 * SPARE)) ]; } || [ $((NOW - _t_event)) -lt "$W_EVENT" ]; then _prs_now=yes
                elif [ $((UK * 100)) -ge $((LK * P_HIGH)) ] && [ "$_growing" = yes ]; then _prs_now=yes; fi
                if [ "$_prs_now" = yes ]; then
                    if [ "$_prs" = no ]; then log "压力保护 used=${UK}KiB limit=${LK}KiB max_events=$MAXEV soft=$CUR"; LAST_EVENT=pressure; fi
                    _prs=yes
                    _t_calm=$NOW
                elif [ "$_prs" = yes ] && { [ $((NOW - _t_calm)) -ge "$W_CALM" ] || [ "$F" -le $((_F0 + 2 * SPARE)) ]; }; then
                    _prs=no
                    log "压力解除"
                    LAST_EVENT=pressure-clear
                fi
                [ $((UK * 100)) -lt $((LK * 70)) ] || _tick=$FAST
                if [ "$_prs" = yes ]; then
                    # 已经收紧到最低 (soft 紧贴 FD 数) 时没有更快的动作可做 降低采样频率省 CPU
                    if [ "$CUR" -le $((F + 2 * SPARE)) ]; then _tick=$MID; else _tick=$FAST; fi
                fi
                # 瞬时守卫 内存正在增长或接近极限时用真实内存 (只会收紧) 否则用模型 (残留垃圾可被后续连接复用 预算上限已按模型计入 增长出现时压力检测立即收紧)
                _real=no
                if [ "$_growing" = yes ] || [ $((UK * 100)) -ge $((LK * P_CRIT)) ]; then _real=yes; fi
                if [ "$_real" = no ]; then
                    _target=$CAPF
                    [ "$_target" -ge "$_floor" ] || _target=$_floor
                    [ "$_target" -le "$ORIG_SOFT" ] || _target=$ORIG_SOFT
                fi
                # 决策 收紧立即 放宽需全部条件
                _want=$CUR
                if [ "$_initw" = yes ]; then
                    _want=$((F + SPARE + INIT_FDS))
                    [ "$_want" -le "$_target" ] || _want=$_target
                    _initw=no
                    _t_tighten=$NOW
                elif [ "$_prs" = yes ]; then
                    if [ "$CUR" -gt $((F + 2 * SPARE)) ]; then _want=$((F + SPARE)); fi
                elif [ "$_target" -lt "$CUR" ] && { [ $((CUR - _target)) -ge "$TIGHT_MIN" ] || [ "$_target" -le $((F + 2 * SPARE)) ]; }; then
                    _want=$_target
                elif [ "$_target" -gt "$CUR" ] && [ $((NOW - _t_tighten)) -ge "$W_STABLE" ] && [ "$NOW" -ge "$_settle_until" ] && [ $((NOW - _t_relax)) -ge "$RELAX_INT" ]; then
                    _step=$((CAPF * STEP_PCT / 100))
                    [ "$_step" -ge "$STEP_MIN" ] || _step=$STEP_MIN
                    _want=$((CUR + _step))
                    [ "$_want" -le "$_target" ] || _want=$_target
                fi
                [ "$_want" -le "$ORIG_SOFT" ] || _want=$ORIG_SOFT
                # 压力期间不抬高下限 soft 保持冻结 否则会随 FD 数逐 tick 上爬 突发连接把内存推过上限
                if [ "$_prs" != yes ] || [ "$_want" -gt "$CUR" ]; then
                    [ "$_want" -ge "$_floor" ] || _want=$_floor
                fi
                if [ "$_want" != "$CUR" ] && [ -z "$DEG" ]; then
                    if setsoft "$TPID" "$_want" "$HARD"; then
                        if [ "$_want" -lt "$CUR" ]; then _t_tighten=$NOW; else _t_relax=$NOW; fi
                        CUR=$_want
                        undegrade
                    fi
                fi
                if [ "$_prs" = yes ]; then STATE=pressure
                elif [ "$NOW" -lt "$_settle_until" ]; then STATE=settling
                elif [ "$CUR" -lt "$_target" ]; then STATE=recovering
                else STATE=limited; fi
                # GC 效果评估 只在窗口结束后用新测得的内存比较 调用失败不在此评估
                if [ "$_gc_wait" -ne 0 ] && [ "$NOW" -ge "$_gc_wait" ]; then
                    if [ $((_gc_pre - UK)) -lt 1024 ]; then
                        _gc_cd=$((_gc_cd * 2))
                        [ "$_gc_cd" -le "$GC_CD_MAX" ] || _gc_cd=$GC_CD_MAX
                        log "GC 无效 释放 $((_gc_pre - UK))KiB 冷却 ${_gc_cd}cs"
                        LAST_EVENT=gc-ineffective
                    else
                        _gc_cd=$GC_CD0
                        log "GC 有效 释放 $((_gc_pre - UK))KiB"
                        LAST_EVENT=gc-effective
                    fi
                    _gc_wait=0
                fi
                # 调试监听不存在时如实显示 unavailable 而不是永远停在 pending 只在连接很少时检查 避免读很长的连接表
                if [ "$GCS" != off ] && [ "$F" -le $((_F0 + 2 * SPARE)) ] && [ $((NOW - _t_gcprobe)) -ge "$T_REPROBE" ]; then
                    _t_gcprobe=$NOW
                    gc_listening
                    case $? in
                        1) [ "$GCS" = unavailable ] || { GCS=unavailable; LAST_EVENT=gc-no-listener; log "GC 调试监听 127.0.0.1:$DBGPORT 不存在 (需要重启 sing-box 使配置生效)"; } ;;
                        0) [ "$GCS" != unavailable ] || [ "$_gcfails" -ge "$GC_FAILS_MAX" ] || { GCS=pending; _gc_cd=$GC_CD0; } ;;
                    esac
                fi
                # 连接峰值与空闲时间
                if [ "$F" -ge "$PEAKF" ] || [ $((NOW - _peakT)) -ge "$W_PEAK" ]; then PEAKF=$F; _peakT=$NOW; fi
                if [ "$F" -le $((_F0 + SPARE)) ]; then :; else _idle_since=$NOW; fi
                # GC 触发 连接回落 内存残差大 冷却已过 目标可达 不依据余量比例
                RESID=$((UK - (_U0 + _cfd * (F - _F0))))
                _gmin=$((LK * G_MIN_PCT / 100))
                [ "$_gmin" -ge "$G_MIN_KB" ] || _gmin=$G_MIN_KB
                if [ "$GCS" != off ] && [ "$_gc_wait" -eq 0 ] && [ "$_prs" = no ] && [ "$RESID" -gt "$_gmin" ] && [ $((F * 2)) -le "$PEAKF" ] && [ $((NOW - _t_gc)) -ge "$_gc_cd" ]; then
                    _gc_pre=$UK
                    _t_gc=$NOW
                    if printf 'GET /debug/gc HTTP/1.0\r\n\r\n' | "$NCBIN" -w 2 127.0.0.1 "$DBGPORT" > /dev/null 2>&1; then
                        _gc_wait=$((NOW + W_POSTGC))
                        _settle_until=$_gc_wait
                        _t_tighten=$NOW
                        _gcfails=0
                        GCS=available
                        log "GC 已调用 残差 ${RESID}KiB 连接 $F 峰值 $PEAKF"
                        LAST_EVENT=gc-called
                    else
                        _gcfails=$((_gcfails + 1))
                        _gc_cd=$((_gc_cd * 2))
                        [ "$_gc_cd" -le "$GC_CD_MAX" ] || _gc_cd=$GC_CD_MAX
                        [ "$_gcfails" -lt "$GC_FAILS_MAX" ] || GCS=unavailable
                        log "GC 调用失败 次数 $_gcfails 冷却 ${_gc_cd}cs"
                        LAST_EVENT=gc-failed
                    fi
                fi
                # 空闲足够久且 GC 已无能为力 (关闭 不可用 或刚做过一次) 才把当前内存作为新的空载基线
                if [ $((NOW - _idle_since)) -ge "$T_REBASE" ] && [ "$UK" -gt "$_U0" ] && [ $((UK - _U0)) -gt "$_gmin" ] && { [ "$GCS" != available ] || [ $((NOW - _t_gc)) -lt "$T_REBASE" ]; }; then
                    log "重设空载基线 $_U0 -> ${UK}KiB"
                    _U0=$UK
                    _idle_since=$NOW
                    LAST_EVENT=rebaseline
                fi
            fi
        fi
        if [ $((NOW - UWR)) -ge 100 ] || [ "$STATE" != "${_laststate:-}" ] || [ "$DEG" != "${_lastdeg:-}" ]; then
            _laststate=$STATE
            _lastdeg=$DEG
            write_state
        fi
        [ -z "${APM_RL_ONCE:-}" ] || return 0
        # shellcheck disable=SC3045  # BusyBox ash 支持 read -t 与 -u 用它睡眠不派生进程
        read -r -t "$_tick" -u 3 _ 2>/dev/null
    done
}

case ${1:-} in
    run)
        rm -f "$RUN/tick.fifo"
        mkfifo "$RUN/tick.fifo" 2>/dev/null || { log "无法创建 tick 管道"; exit 1; }
        exec 3<>"$RUN/tick.fifo"
        cmd_run ;;
    release) cmd_release ;;
    status) cmd_status ;;
    *) echo "用法 $0 run|release|status" >&2; exit 2 ;;
esac
