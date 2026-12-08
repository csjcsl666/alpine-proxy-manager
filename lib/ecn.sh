# shellcheck shell=sh
# ECN 管理: 查看 tcp_ecn 与 tcp_ecn_fallback, 运行时切换模式, 恢复原值, 用 ss -ti 检查实际协商
# 只改运行时的 net.ipv4.tcp_ecn, 不写 sysctl 配置文件, 不起常驻进程, 不抓包
# 原值保存在 /run (重启后清空, 与运行时修改的生命周期一致)
# 测试用覆盖变量: APM_SYSROOT (前缀 /proc /run /etc) APM_EUID (root 判断) APM_SS (ss 命令路径, 默认 ss) APM_IP (ip 命令路径, 默认 ip)

_ecn_path() { env_path /proc/sys/net/ipv4/tcp_ecn; }
_ecn_fb_path() { env_path /proc/sys/net/ipv4/tcp_ecn_fallback; }
_ecn_orig_file() { env_path /run/alpine-proxy-manager/ecn.orig; }

# 内核是否提供 tcp_ecn
ecn_supported() { [ -e "$(_ecn_path)" ]; }

# 读取参数的第一个词, 空或不可读返回 1
_ecn_read() {
    local _v
    _v=
    [ -r "$1" ] || return 1
    IFS= read -r _v < "$1" 2>/dev/null || :
    [ -n "$_v" ] || return 1
    printf '%s' "$_v"
}

ecn_value() { _ecn_read "$(_ecn_path)"; }

ecn_mode_text() { # 值
    case $1 in
        0) printf '关闭（不请求也不接受）' ;;
        1) printf '主动收发（发起时请求，也接受请求）' ;;
        2) printf '被动接受（只在对端请求时使用）' ;;
        *) printf '其他取值 %s（本页不提供切换）' "$1" ;;
    esac
}

ecn_fallback_text() { # 值
    case $1 in
        1) printf '开启（握手无响应时改用普通方式重试）' ;;
        0) printf '关闭' ;;
        *) printf '其他取值 %s' "$1" ;;
    esac
}

# 回退参数: 内核没有提供 与 读不到 是两种状态
ecn_fallback_state() {
    local _v
    if _v=$(_ecn_read "$(_ecn_fb_path)"); then ecn_fallback_text "$_v"
    elif [ -e "$(_ecn_fb_path)" ]; then printf '无法读取'
    else printf '内核没有提供'; fi
}

# sysctl 配置文件里是否设置了 tcp_ecn: 输出文件名 (重启后会按它恢复), 没有则返回 1
ecn_conf_file() {
    local _f
    for _f in "$(env_path /etc/sysctl.conf)" "$(env_path /etc/sysctl.d)"/*.conf "$(env_path /usr/lib/sysctl.d)"/*.conf; do
        [ -f "$_f" ] || continue
        if grep -Eq '^[[:space:]]*net[./]ipv4[./]tcp_ecn[[:space:]]*=' "$_f" 2>/dev/null; then
            printf '%s' "${_f#"${APM_SYSROOT:-}"}"
            return 0
        fi
    done
    return 1
}

# 已保存的原值, 没有保存过返回 1
ecn_saved() { _ecn_read "$(_ecn_orig_file)"; }

# 切换前保存原值 (只在第一次保存, 之后多次切换仍能恢复到最初的值)
_ecn_save_orig() { # 当前值
    local _f
    ecn_saved >/dev/null 2>&1 && return 0
    _f=$(_ecn_orig_file)
    mkdir -p -- "$(dirname "$_f")" 2>/dev/null || return 1
    printf '%s\n' "$1" > "$_f" 2>/dev/null || return 1
    chmod 600 "$_f" 2>/dev/null
    return 0
}

# 写入并回读确认, 失败原因输出到标准错误
_ecn_write() { # 值
    local _p _got
    _p=$(_ecn_path)
    if ! printf '%s\n' "$1" > "$_p" 2>/dev/null; then
        apm_err "写入 $_p 失败：没有权限或该参数只读（容器与受限环境可能不允许修改）"
        return 1
    fi
    _got=$(ecn_value) || _got=
    if [ "$_got" != "$1" ]; then
        apm_err "写入后回读为 ${_got:-空}，期望 $1，修改没有生效"
        return 1
    fi
    return 0
}

_ecn_need_root() {
    env_is_root && return 0
    apm_err "修改 ECN 需要 root，APM 不会自动 sudo。请手动执行：sudo sysctl -w net.ipv4.tcp_ecn=$1"
    return 1
}

# ecn_set 0|1|2
ecn_set() {
    local _cur
    case $1 in 0|1|2) ;; *) apm_err "ECN 模式只能是 0 1 2"; return 2 ;; esac
    ecn_supported || { apm_err "内核不提供 tcp_ecn（没有 $(_ecn_path)），无法设置"; return 1; }
    _cur=$(ecn_value) || { apm_err "无法读取当前 tcp_ecn"; return 1; }
    _ecn_need_root "$1" || return 1
    if [ "$_cur" = "$1" ]; then
        printf 'tcp_ecn 已经是 %s，没有修改\n' "$1"
        return 0
    fi
    _ecn_save_orig "$_cur" || { apm_err "无法保存原值到 $(_ecn_orig_file)，没有做任何修改"; return 1; }
    _ecn_write "$1" || return 1
    printf '已切换为 %s\n' "$(ecn_mode_text "$1")"
    printf 'tcp_ecn：%s -> %s\n' "$_cur" "$1"
    printf '只对之后新建的连接生效，重启后失效，没有修改 sysctl 配置文件\n'
}

# 恢复到切换前保存的原值
ecn_restore() {
    local _o _cur
    _o=$(ecn_saved) || { printf '没有保存过原值，不需要恢复\n'; return 0; }
    # 原值是切换前内核的实际取值 (新内核有 3 到 5) 恢复时原样写回
    case $_o in 0|1|2|3|4|5) ;; *) apm_err "保存的原值 $_o 无效，不恢复"; return 1 ;; esac
    ecn_supported || { apm_err "内核不提供 tcp_ecn，无法恢复"; return 1; }
    _cur=$(ecn_value) || { apm_err "无法读取当前 tcp_ecn"; return 1; }
    _ecn_need_root "$_o" || return 1
    if [ "$_cur" != "$_o" ]; then _ecn_write "$_o" || return 1; fi
    rm -f -- "$(_ecn_orig_file)"
    printf 'tcp_ecn 已恢复为原值 %s（切换前是 %s）\n' "$_o" "$_cur"
}

# 本机 TUN 接口 (有 tun_flags 的接口) 上配置的地址, 空格分隔; 没有 TUN 输出空; 有 TUN 但读不到地址返回 1
_ecn_tun_addrs() {
    local _d _if _a _any
    _any=0
    for _d in "$(env_path /sys/class/net)"/*; do
        [ -e "$_d/tun_flags" ] || continue
        _if=${_d##*/}
        _any=1
        _a=$("${APM_IP:-ip}" -o addr show dev "$_if" 2>/dev/null | awk '{ sub(/\/.*/, "", $4); printf "%s ", $4 }') || _a=
        [ -n "$_a" ] || return 1
        printf '%s' "$_a"
    done
    return 0
}

# 实际连接检查 (只运行一次 ss -ti 加 -e, 只看已建立的 TCP 连接; iproute2 6.17 与 7.2 没有 -e 就不输出 ecn 与 ecnseen 标记, 实测见 research/ECN_MANAGEMENT.md)
# 统计的是本机套接字与它的直接对端协商的结果 经 TUN NAT 代理的连接是多段 TCP 每段各自协商 所以
#   本机回环连接 (两端都在本机) 与 本机 TUN 接口上的连接 (另一端是 TUN 接口 在本机内核里协商) 不计入 单独报告条数
# 结果 ECN_CONNS 计入的连接数 ECN_NEG 已协商 (info 行含独立单词 ecn) ECN_SEEN 观察到 ECT 码点 (ecnseen) ECN_LOOP 排除的回环条数 ECN_TUN 排除的 TUN 本机段条数 ECN_TUN_UNKNOWN=1 表示有 TUN 接口但读不到它的地址 无法排除
# 返回 0 成功  1 没有 ss 或执行失败 (ECN_ERR 说明原因)
ecn_probe() {
    local _out _rc _tun
    ECN_CONNS=0
    ECN_NEG=0
    ECN_SEEN=0
    ECN_LOOP=0
    ECN_TUN=0
    ECN_TUN_UNKNOWN=0
    ECN_ERR=
    if ! command -v "${APM_SS:-ss}" >/dev/null 2>&1; then
        ECN_ERR="找不到 ss 命令（Alpine 需要安装 iproute2-ss）"
        return 1
    fi
    _out=$("${APM_SS:-ss}" -H -tine state established 2>&1)
    _rc=$?
    if [ "$_rc" -ne 0 ]; then
        ECN_ERR="ss 执行失败（返回码 $_rc）：$(printf '%s' "$_out" | head -n 1)"
        return 1
    fi
    if ! _tun=$(_ecn_tun_addrs); then _tun=; ECN_TUN_UNKNOWN=1; fi
    # 每条连接两行: 第一行顶格是地址 (第 3 列本地 第 4 列对端) 第二行以空白开头是 TCP 信息. 单词必须整词相等, ecnseen 不会被当成 ecn
    # 有意按空白拆分: awk 输出固定的五个整数
    # shellcheck disable=SC2086,SC2046
    set -- $(printf '%s\n' "$_out" | awk -v tun="$_tun" '
        function host(a) { sub(/:[0-9]+$/, "", a); gsub(/^\[|\]$/, "", a); sub(/^::ffff:/, "", a); sub(/%.*/, "", a); return a }
        BEGIN { n = split(tun, t, " "); for (i = 1; i <= n; i++) T[t[i]] = 1 }
        /^[^ \t]/ { l = host($3); p = host($4); skip = 0
            if (l ~ /^127\./ || l == "::1" || p ~ /^127\./ || p == "::1") { loop++; skip = 1 }
            else if (l in T) { tunc++; skip = 1 }
            if (!skip) c++
            next }
        /^[ \t]/ { if (skip) next; for (i = 1; i <= NF; i++) { if ($i == "ecn") neg++; if ($i == "ecnseen") seen++ } }
        END { print c + 0, neg + 0, seen + 0, loop + 0, tunc + 0 }')
    ECN_CONNS=$1
    ECN_NEG=$2
    ECN_SEEN=$3
    ECN_LOOP=$4
    ECN_TUN=$5
    return 0
}

# 三层信息 (V110-003): ecn_status 日常状态  ecn_detail 详细诊断  ecn_help 术语与限制  TUI 与命令行共用

# 日常状态: 当前模式 内核支持 回退 本次采样的实际协商
ecn_status() {
    local _v _o _f
    if ! ecn_supported; then
        printf '当前模式：不可用\n'
        printf '内核支持：不支持（没有 tcp_ecn 参数）\n'
        return 0
    fi
    if _v=$(ecn_value); then printf '当前模式：%s\n' "$(ecn_mode_text "$_v")"
    else printf '当前模式：无法读取（权限或环境限制）\n'; fi
    printf '内核支持：支持\n'
    printf '失败回退：%s\n' "$(ecn_fallback_state)"
    if ! ecn_probe; then
        printf '实际协商：无法检查（%s）\n' "$ECN_ERR"
    elif [ "$ECN_CONNS" -eq 0 ]; then
        printf '实际协商：本次没有可检测的连接（不代表失败）\n'
    else
        printf '实际协商：本次读到本机直接连接 %s 条，%s 条协商了 ECN\n' "$ECN_CONNS" "$ECN_NEG"
    fi
    if _o=$(ecn_saved); then printf '切换之前：%s，可恢复\n' "$(ecn_mode_text "$_o")"; fi
    if _f=$(ecn_conf_file); then printf '! 开机配置 %s 设置了 ECN，重启后以它为准\n' "$_f"; fi
    if [ "${ECN_TUN_UNKNOWN:-0}" = 1 ]; then printf '! 读不到 TUN 地址，协商数可能包含本机 TUN 段\n'; fi
}

ecn_detail() {
    local _v _fb _o _f
    printf '本页数据在打开时读取一次，不做持续监测\n'
    printf '\n[内核参数]\n'
    if ! ecn_supported; then
        printf '  内核不提供 tcp_ecn：%s\n' "$(_ecn_path)"
        return 0
    fi
    if _v=$(ecn_value); then printf '  net.ipv4.tcp_ecn = %s\n' "$_v"; else printf '  net.ipv4.tcp_ecn 无法读取\n'; fi
    if _fb=$(_ecn_read "$(_ecn_fb_path)"); then printf '  net.ipv4.tcp_ecn_fallback = %s\n' "$_fb"
    else printf '  net.ipv4.tcp_ecn_fallback：%s\n' "$(ecn_fallback_state)"; fi
    if _o=$(ecn_saved); then printf '  切换前原值：%s（%s）\n' "$_o" "$(_ecn_orig_file)"
    else printf '  切换前原值：本次开机后没有经 APM 修改\n'; fi
    if _f=$(ecn_conf_file); then printf '  开机配置：%s\n' "$_f"
    else printf '  开机配置：sysctl 配置文件里没有设置 tcp_ecn\n'; fi
    printf '\n[连接采样]（ss -H -tine state established）\n'
    if ! ecn_probe; then
        printf '  无法检查：%s\n' "$ECN_ERR"
        return 0
    fi
    printf '  计入的连接：%s\n' "$ECN_CONNS"
    printf '  已协商（ecn）：%s\n' "$ECN_NEG"
    printf '  未协商：%s\n' "$((ECN_CONNS - ECN_NEG))"
    printf '  见过 ECT 标记（ecnseen）：%s\n' "$ECN_SEEN"
    printf '  排除的回环连接：%s\n' "$ECN_LOOP"
    printf '  排除的本机 TUN 段连接：%s\n' "$ECN_TUN"
    if [ "$ECN_TUN_UNKNOWN" = 1 ]; then printf '  注意：有 TUN 接口但读不到地址，无法排除 TUN 本机段\n'; fi
    printf '  CE 拥塞标记：本页不统计\n'
}

ecn_help() {
    cat <<'EOS'
模式
  关闭      既不请求也不接受 ECN
  主动收发  发起连接时请求，也接受对端请求
  被动接受  只在对端请求时使用，常见的内核默认值

切换
  只改运行时参数，只影响之后新建的连接
  重启后失效，APM 不写 sysctl 配置文件
  恢复原值回到本次开机第一次切换之前
  主动收发在个别网络设备上可能导致握手变慢，
  失败回退开启时内核会改用普通方式重试

术语
  协商      握手时双方同意使用 ECN
  ECT       数据包声明支持 ECN 的标记
  ecnseen   收到过带 ECT 标记的包
  CE        网络设备表示发生拥塞的标记
  ecnseen 不是 CE，不能据此判断发生过拥塞

范围
  统计只覆盖本机套接字与直接对端
  经过代理、NAT、TUN 的访问由多段 TCP 组成，
  每段分别协商，本页不代表整条链路
  开启 ECN 不保证速度或延迟改善

命令  apm ecn status | detail | help | set 0|1|2 | restore
文档  https://github.com/csjcsl666/alpine-proxy-manager#ecn-管理
EOS
}

ecn_cli() {
    local _sub
    _sub=${1:-status}
    [ $# -eq 0 ] || shift
    case $_sub in
        status) printf 'ECN 管理\n'; ecn_status; printf '详细诊断 apm ecn detail  帮助 apm ecn help\n' ;;
        detail) ecn_detail ;;
        help) ecn_help ;;
        set) [ $# -eq 1 ] || { apm_err "用法: ecn set 0|1|2"; return 2; }; ecn_set "$1" ;;
        off) ecn_set 0 ;;
        active) ecn_set 1 ;;
        passive) ecn_set 2 ;;
        restore) ecn_restore ;;
        *) apm_err "用法: ecn [status | detail | help | set 0|1|2 | off | active | passive | restore]"; return 2 ;;
    esac
}
