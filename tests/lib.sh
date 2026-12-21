# shellcheck shell=sh
# 极简测试框架, 仅依赖 POSIX sh 与 BusyBox 工具
# 每个 test_*.sh 先 source 本文件, 末尾调用 t_done

T_ROOT=$(cd "$(dirname "$0")/.." && pwd)
APM_HOME=$T_ROOT
export APM_HOME
# 资源管理的首次自动检测会改系统设置 测试默认关闭 需要它的测试自己设为 1
APM_RESOURCE_AUTO=0
export APM_RESOURCE_AUTO
T_PASS=0
T_FAIL=0
T_TMP=$(mktemp -d)
# 登记目录: 整次运行共用 (run.sh 导出 APM_TEST_REG) 或者只属于本测试文件
if [ -n "${APM_TEST_REG:-}" ] && [ -d "$APM_TEST_REG" ]; then T_REG=$APM_TEST_REG; else T_REG=$T_TMP/owned; mkdir -p "$T_REG"; fi
# shellcheck source=tests/reap.sh
. "$T_ROOT/tests/reap.sh"
# 正常退出 失败退出 被 INT TERM HUP 中断都先回收自己登记的进程与 tmux 会话, 再删除临时目录
# 测试正常走到结尾时仍有登记的进程或会话在运行 = 测试自己没有收尾: 回收并让这个测试文件失败
t_exit() {
    local _rc=$? _n
    _n=$(t_reap_dir "$T_REG")
    rm -rf "$T_TMP"
    if [ "${_n:-0}" -gt 0 ]; then
        printf '  FAIL 测试结束时仍有 %s 个登记的进程或 tmux 会话在运行, 已回收 (测试应该自己清理)\n' "$_n"
        exit 1
    fi
    exit "$_rc"
}
t_signal() { trap - EXIT; t_reap_dir "$T_REG" >/dev/null; rm -rf "$T_TMP"; exit 130; }
trap 't_exit' EXIT
trap 't_signal' INT TERM HUP

t_pass() { T_PASS=$((T_PASS + 1)); printf '  ok   %s\n' "$1"; }
t_fail() { T_FAIL=$((T_FAIL + 1)); printf '  FAIL %s\n' "$1"; shift; [ $# -eq 0 ] || printf '       %s\n' "$@"; }

# assert_eq NAME EXPECTED ACTUAL
assert_eq() {
    if [ "$2" = "$3" ]; then t_pass "$1"; else t_fail "$1" "期望: [$2]" "实际: [$3]"; fi
}

# assert_ne NAME UNEXPECTED ACTUAL
assert_ne() {
    if [ "$2" != "$3" ]; then t_pass "$1"; else t_fail "$1" "不应等于: [$2]" "实际: [$3]"; fi
}

# assert_contains NAME HAYSTACK NEEDLE (固定字符串)
assert_contains() {
    case $2 in
        *"$3"*) t_pass "$1" ;;
        *) t_fail "$1" "未找到: [$3]" "输出: [$2]" ;;
    esac
}

assert_not_contains() {
    case $2 in
        *"$3"*) t_fail "$1" "不应出现: [$3]" ;;
        *) t_pass "$1" ;;
    esac
}

# assert_ok NAME CMD...   与   assert_fail NAME CMD...
assert_ok() {
    _n=$1
    shift
    if "$@" >/dev/null 2>&1; then t_pass "$_n"; else t_fail "$_n" "命令应成功: $*"; fi
}
assert_fail() {
    _n=$1
    shift
    if "$@" >/dev/null 2>&1; then t_fail "$_n" "命令应失败: $*"; else t_pass "$_n"; fi
}

# assert_rc NAME EXPECTED_RC CMD...
assert_rc() {
    _n=$1
    _e=$2
    shift 2
    "$@" >/dev/null 2>&1
    _r=$?
    if [ "$_r" -eq "$_e" ]; then t_pass "$_n"; else t_fail "$_n" "期望返回码 $_e, 实际 $_r"; fi
}

# 加载被测库
t_load() {
    for _m in "$@"; do
        # shellcheck source=/dev/null
        . "$T_ROOT/lib/$_m.sh"
    done
}

# mk_sysroot DIR [alpine|debian], 构造最小的 mock 根目录
mk_sysroot() {
    mkdir -p "$1/etc" "$1/sbin" "$1/usr/bin" "$1/proc/self" "$1/sys/fs/cgroup"
    if [ "${2:-alpine}" = alpine ]; then
        echo 3.24.1 > "$1/etc/alpine-release"
        printf 'NAME="Alpine Linux"\nID=alpine\nVERSION_ID=3.24.1\n' > "$1/etc/os-release"
        printf '#!/bin/sh\n' > "$1/sbin/openrc"
        chmod +x "$1/sbin/openrc"
    else
        printf 'ID=debian\n' > "$1/etc/os-release"
    fi
    printf 'MemTotal:        1048576 kB\nMemFree:          200000 kB\nMemAvailable:     600000 kB\nSwapTotal:             0 kB\nSwapFree:              0 kB\n' > "$1/proc/meminfo"
}

t_skip() { printf '  skip %s\n' "$1"; }

# mk_elf_stub FILE MESSAGE, 生成一个真实可执行的最小 x86_64 ELF, 运行时忽略参数并打印 MESSAGE
# 用于测试 "只执行已确认的 ELF" 的路径, 其他架构返回 1
# shellcheck disable=SC2059
mk_elf_stub() {
    local _len _total _lo _hi
    [ "$(uname -m)" = x86_64 ] || return 1
    _len=$(printf '%s\n' "$2" | wc -c | tr -d ' ')
    _total=$((153 + _len))
    _lo=$((_total % 256))
    _hi=$((_total / 256))
    {
        printf '\177ELF\002\001\001\000\000\000\000\000\000\000\000\000'
        printf '\002\000\076\000\001\000\000\000'
        printf '\170\000\100\000\000\000\000\000'
        printf '\100\000\000\000\000\000\000\000'
        printf '\000\000\000\000\000\000\000\000'
        printf '\000\000\000\000'
        printf '\100\000\070\000\001\000\000\000\000\000\000\000'
        printf '\001\000\000\000\005\000\000\000'
        printf '\000\000\000\000\000\000\000\000'
        printf '\000\000\100\000\000\000\000\000'
        printf '\000\000\100\000\000\000\000\000'
        printf "\\$(printf '%03o' "$_lo")\\$(printf '%03o' "$_hi")\\000\\000\\000\\000\\000\\000"
        printf "\\$(printf '%03o' "$_lo")\\$(printf '%03o' "$_hi")\\000\\000\\000\\000\\000\\000"
        printf '\000\020\000\000\000\000\000\000'
        printf '\270\001\000\000\000'
        printf '\277\001\000\000\000'
        printf '\110\215\065\020\000\000\000'
        printf "\\272\\$(printf '%03o' "$_len")\\000\\000\\000"
        printf '\017\005'
        printf '\270\074\000\000\000'
        printf '\061\377'
        printf '\017\005'
        printf '%s\n' "$2"
    } > "$1"
    chmod +x "$1"
}

# mk_fake_singbox SYSROOT, 安装一个真实 ELF 的 sing-box 桩, version 输出固定
# 非 x86_64 时返回 1
mk_fake_singbox() {
    mk_elf_stub "$1/usr/bin/sing-box" "sing-box version 1.13.11" || return 1
}

# mk_script_bin FILE MARKER_DIR, 安装一个恶意样式的脚本, 一旦被执行就在 MARKER_DIR 下创建 SHOULD_NOT_EXIST
mk_script_bin() {
    printf '#!/bin/sh\ntouch "%s/SHOULD_NOT_EXIST"\necho "snell-server v9.9.9"\n' "$2" > "$1"
    chmod +x "$1"
}

# 假的 rc-service: 只允许 status, 状态取自 $APM_FAKE_RC_DIR/<服务名>, 任何其他动作记入 violations 并失败
mk_fake_rcservice() {
    cat > "$1/sbin/rc-service" <<'EOS'
#!/bin/sh
d=${APM_FAKE_RC_DIR:?}
if [ "${2:-}" != status ]; then
    echo "$*" >> "$d/violations"
    exit 99
fi
echo "$*" >> "$d/calls"
st=$(cat "$d/$1" 2>/dev/null || echo stopped)
echo " * status: $st"
case $st in
    started) exit 0 ;;
    crashed) exit 32 ;;
    *) exit 3 ;;
esac
EOS
    chmod +x "$1/sbin/rc-service"
}

# mk_snell_init SYSROOT [external|alpine], 写入 OpenRC 脚本
mk_snell_init() {
    mkdir -p "$1/etc/init.d"
    if [ "${2:-external}" = external ]; then
        cat > "$1/etc/init.d/snell" <<'EOS'
#!/sbin/openrc-run
name="snell"
description="Official Snell Server v6.0.0-rc2"
command="/usr/local/bin/snell-server"
command_args="-c /etc/snell-server.conf"
command_user="snell:snell"
command_background=true
pidfile="/run/${RC_SVCNAME}.pid"
output_log="/var/log/snell/access.log"
error_log="/var/log/snell/error.log"
supervisor=supervise-daemon
export LD_PRELOAD="/lib/libgcompat.so.0"
depend() {
    need net
}
EOS
    else
        cat > "$1/etc/init.d/snell" <<'EOS'
#!/sbin/openrc-run
name="Snell"
command="/usr/local/bin/snell-server"
command_args="-l notify -c /etc/snell/snell-server.conf"
command_user="snell:snell"
supervisor="supervise-daemon"
output_log="/var/log/snell.log"
error_log="/var/log/snell.log"
required_files="/etc/snell/snell-server.conf"
depend() {
    need net
}
EOS
    fi
    chmod +x "$1/etc/init.d/snell"
}

# mk_proc SYSROOT PID PPID COMM ARG...  写入 /proc/PID/{stat,comm,cmdline}
mk_proc() {
    local _r _pid _ppid _comm
    _r=$1
    _pid=$2
    _ppid=$3
    _comm=$4
    shift 4
    mkdir -p "$_r/proc/$_pid"
    printf '%s (%s) S %s 1 1 0 -1 4194560 100 0 0 0 1 1 0 0 20 0 1 0 100 15292000 1047 18446744073709551615\n' "$_pid" "$_comm" "$_ppid" > "$_r/proc/$_pid/stat"
    printf '%s\n' "$_comm" > "$_r/proc/$_pid/comm"
    printf '%s\0' "$@" > "$_r/proc/$_pid/cmdline"
}

# mk_net SYSROOT FILE LINES, 写 /proc/net/FILE, 带表头
mk_net() {
    mkdir -p "$1/proc/net"
    {
        printf '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n'
        printf '%s\n' "$3"
    } > "$1/proc/net/$2"
}

# ---- Snell Managed 生命周期用的模拟系统 ----
# 旋钮放在 $APM_FAKE_RC_DIR 下: fail_start fail_stop fail_restart no_listen fail_rcupdate fail_adduser fail_apk fd_denied
# fail_port 文件里写一个端口, 配置监听该端口时 start 失败
# 二进制内容含 BADBIN 时 start 失败

# mk_sim_system SYSROOT, 写入模拟的 rc-service rc-update adduser addgroup deluser delgroup apk
mk_sim_system() {
    local _r
    _r=$1
    # 内核启用了 IPv6 (与绝大多数系统一样); 测试内核禁用 IPv6 时删除这个文件
    mkdir -p "$_r/proc/net"; : > "$_r/proc/net/if_inet6"
    mkdir -p "$_r/sbin" "$_r/etc/runlevels/default" "$_r/run" "$_r/var/tmp" "$_r/var/lib" "$_r/var/log" "$_r/etc/init.d" "$_r/proc/net" "$_r/usr/local/bin"
    : > "$_r/etc/passwd"
    : > "$_r/etc/group"
    : > "$_r/.apk-installed"
    printf 'libstdc++\nlibgcc\n' > "$_r/.apk-installed"
    cat > "$_r/sbin/rc-service" <<'EOS'
#!/bin/sh
# 模拟 OpenRC: 支持 snell 与 sing-box 两个服务, 状态, 进程, 监听都真实写入 sysroot 的 /proc
R=${APM_SYSROOT:?}
K=${APM_FAKE_RC_DIR:?}
svc=$1
act=${2:-}
echo "$svc $act" >> "$K/calls"
if [ "$svc" = apm-sbhealth ]; then
    sf=$K/state-apm-sbhealth
    case $act in
        start|restart) [ ! -e "$K/fail_start-apm-sbhealth" ] || exit 1; echo started > "$sf"; exit 0 ;;
        stop) [ ! -e "$K/fail_stop-apm-sbhealth" ] || exit 1; echo stopped > "$sf"; exit 0 ;;
        status) st=$(cat "$sf" 2>/dev/null || echo stopped); echo " * status: $st"; [ "$st" = started ] && exit 0; exit 3 ;;
        *) echo "$*" >> "$K/violations"; exit 99 ;;
    esac
fi
case $svc in
    snell)
        conf=$R/etc/snell/snell-server.conf
        bin=$R/usr/local/bin/snell-server
        sup=23754; wrk=23755
        statef=$K/state
        pidf=$R/run/snell.pid
        ;;
    sing-box)
        conf=$R/etc/sing-box/config.json
        bin=$R/usr/local/bin/sing-box
        sup=33001; wrk=33002
        statef=$K/state-sing-box
        pidf=$R/run/sing-box.pid
        ;;
    anytls-socks-gateway)
        conf=$R/etc/anytls-socks-gateway/config.json
        bin=$R/usr/local/bin/anytls-socks-gateway
        sup=43754; wrk=43755
        statef=$K/state-anytls-socks-gateway
        pidf=$R/run/anytls-socks-gateway.pid
        ;;
    snell-shadowtls)
        conf=$R/etc/snell/shadow-tls.json
        bin=$R/usr/local/lib/alpine-proxy-manager/ext/shadow-tls
        sup=24754; wrk=24755
        statef=$K/state-snell-shadowtls
        pidf=$R/run/snell-shadowtls.pid
        ;;
    *) echo "$*" >> "$K/violations"; exit 99 ;;
esac
# 旋钮: snell 沿用无后缀的旧名字, 两个服务都认 名字-服务名
knob() { { [ "$svc" = snell ] && [ -e "$K/$1" ]; } || [ -e "$K/$1-$svc" ]; }
state() { cat "$statef" 2>/dev/null || echo stopped; }
ports_of() { # 输出 "协议 端口" 每行一个
    case $svc in
        # 第三列是 /proc/net 的地址十六进制; 以 6: 开头的写入 tcp6 与 udp6 (与真实内核一样, IPv6 监听不出现在 tcp 表里)
        snell) sed -n 's/^listen[[:space:]]*=[[:space:]]*//p' "$1" | tr ',' '\n' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | awk '
            { n = split($0, x, ":"); port = x[n]; if (port !~ /^[0-9]+$/) next
              addr = substr($0, 1, length($0) - length(port) - 1)
              if (addr ~ /:/) {
                  gsub(/[][]/, "", addr)
                  if (addr == "::1") h = "6:00000000000000000000000001000000"; else h = "6:00000000000000000000000000000000"
              } else if (split(addr, o, ".") == 4) h = sprintf("%02X%02X%02X%02X", o[4], o[3], o[2], o[1])
              else h = "00000000"
              print "tcp", port, h }' ;;
        anytls-socks-gateway)
            sed -n 's/.*"listen": *"[^":]*:\([0-9][0-9]*\)".*/tcp \1 00000000/p' "$1" ;;
        snell-shadowtls) sed -n 's/.*"listen":"\([^"]*\)".*/\1/p' "$1" | awk '
            { n = split($0, x, ":"); port = x[n]; if (port !~ /^[0-9]+$/) next
              addr = substr($0, 1, length($0) - length(port) - 1)
              if (addr ~ /:/) h = "6:00000000000000000000000000000000"
              else if (split(addr, o, ".") == 4) h = sprintf("%02X%02X%02X%02X", o[4], o[3], o[2], o[1])
              else h = "00000000"
              print "tcp", port, h }' ;;
        sing-box)
            # 输出 协议 端口 地址十六进制, 具体 IPv4 地址按 /proc/net 的小端写法, 通配地址为 00000000
            awk '
                /"type": *"(anytls|vless|hysteria2|tuic|shadowsocks)"/ { t = ($0 ~ /anytls|vless/) ? "tcp" : (($0 ~ /shadowsocks/) ? "both" : "udp"); h = "00000000"; next }
                /"listen":/ && t != "" {
                    a = $0; sub(/.*"listen": *"/, "", a); sub(/".*/, "", a)
                    if (split(a, o, ".") == 4) h = sprintf("%02X%02X%02X%02X", o[4], o[3], o[2], o[1])
                    next
                }
                /"listen_port"/ && t != "" { n = $0; gsub(/[^0-9]/, "", n); if (t == "both") { print "tcp", n, h; print "udp", n, h } else print t, n, h; t = "" }' "$1" ;;
    esac
}
# 旋钮 fd_denied: 受限容器里 root 没有 CAP_SYS_PTRACE, 读不了降权用户进程的 /proc/PID/fd 链接, readlink 失败
# 模拟成 fd 条目不是符号链接 (readlink 对它们同样失败), 目录本身可读, 与真实内核的表现一致
sim_fd() { # 目标 路径
    if [ -e "$K/fd_denied" ]; then
        rm -f "$2"
        : > "$2"
    else
        ln -sf "$1" "$2"
    fi
}
rebuild_net() {
    mkdir -p "$R/proc/net"
    : > "$K/tcp.rows"
    : > "$K/udp.rows"
    : > "$K/tcp6.rows"
    : > "$K/udp6.rows"
    for s in snell sing-box anytls-socks-gateway snell-shadowtls; do
        case $s in
            anytls-socks-gateway) sf=$K/state-anytls-socks-gateway; c=$R/etc/anytls-socks-gateway/config.json; base=70000; w=43755; ng=no_listen-anytls-socks-gateway ;;
            snell) sf=$K/state; c=$R/etc/snell/snell-server.conf; base=50000; w=23755; ng=no_listen ;;
            snell-shadowtls) sf=$K/state-snell-shadowtls; c=$R/etc/snell/shadow-tls.json; base=80000; w=24755; ng=no_listen-snell-shadowtls ;;
            sing-box) sf=$K/state-sing-box; c=$R/etc/sing-box/config.json; base=60000; w=33002; ng=no_listen-sing-box ;;
        esac
        [ "$(cat "$sf" 2>/dev/null)" = started ] || continue
        [ ! -e "$K/$ng" ] || continue
        [ -f "$c" ] || continue
        i=0
        svc_save=$svc; svc=$s
        svc_name=$s
        ports_of "$c" > "$K/ports.tmp"
        svc=$svc_save
        while read -r pr p ha; do
            [ -n "$p" ] || continue
            if [ "$pr" = udp ] && [ -e "$K/no_udp-$svc_name" ]; then
                continue
            fi
            f6=
            case $ha in 6:*) ha=${ha#6:}; f6=6 ;; esac
            if [ "$pr" = udp ]; then
                printf '   %s: %s:%04X 00000000:0000 07 00000000:00000000 00:00000000 00000000   100        0 %s 2 0\n' "$i" "${ha:-00000000}" "$p" "$((base + i))" >> "$K/udp$f6.rows"
            else
                printf '   %s: %s:%04X 00000000:0000 0A 00000000:00000000 00:00000000 00000000   100        0 %s 1 0\n' "$i" "${ha:-00000000}" "$p" "$((base + i))" >> "$K/tcp$f6.rows"
            fi
            mkdir -p "$R/proc/$w/fd"
            sim_fd "socket:[$((base + i))]" "$R/proc/$w/fd/$((10 + i))"
            i=$((i + 1))
        done < "$K/ports.tmp"
        # 旋钮 relay_udp6 (内容是端口): Snell 转发 UDP 期间临时开的出站 socket, 未连接的 [::]:临时端口, 在 udp6 表里是 07 状态, 归 Snell 进程
        # 与真实 Snell v6.0.0 在隔离网络命名空间里观察到的一致 (配置只监听 IPv4 时也出现, association 结束就消失)
        # 旋钮 listen_udp (内容是端口): Snell 在配置的端口上真的监听 UDP (0.0.0.0, 07 状态)
        if [ "$s" = snell ] && [ -s "$K/listen_udp" ]; then
            printf '   %s: 00000000:%04X 00000000:0000 07 00000000:00000000 00:00000000 00000000   100        0 %s 2 0\n' "$i" "$(cat "$K/listen_udp")" "$((base + i))" >> "$K/udp.rows"
            sim_fd "socket:[$((base + i))]" "$R/proc/$w/fd/$((10 + i))"
            i=$((i + 1))
        fi
        if [ "$s" = snell ] && [ -s "$K/relay_udp6" ]; then
            printf '   %s: 00000000000000000000000000000000:%04X 00000000000000000000000000000000:0000 07 00000000:00000000 00:00000000 00000000   100        0 %s 2 0\n' "$i" "$(cat "$K/relay_udp6")" "$((base + i))" >> "$K/udp6.rows"
            sim_fd "socket:[$((base + i))]" "$R/proc/$w/fd/$((10 + i))"
        fi
    done
    for f in tcp udp; do
        {
            printf '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n'
            cat "$K/$f.rows"
            # 其他进程的监听 (旋钮文件 foreign.tcp 与 foreign.udp), 重建时保留
            cat "$K/foreign.$f" 2>/dev/null
        } > "$R/proc/net/$f"
    done
    # IPv6 表只在有 IPv6 监听时出现, 没有时不留文件 (测试里自己写入的 tcp6 与 udp6 不受影响)
    for f in tcp6 udp6; do
        if [ -s "$K/$f.rows" ]; then
            {
                printf '  sl  local_address                         remote_address                        st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n'
                cat "$K/$f.rows"
            } > "$R/proc/net/$f"
            : > "$K/$f.ours"
        elif [ -e "$K/$f.ours" ]; then
            rm -f "$R/proc/net/$f" "$K/$f.ours"
        fi
    done
}
stop_proc() {
    rm -rf "$R/proc/$sup" "$R/proc/$wrk" "$pidf"
    rebuild_net
    # 没有任何服务在运行时不留 tcp 与 udp 表, 与未启动前一致
    [ "$(cat "$K/state" 2>/dev/null)" = started ] || [ "$(cat "$K/state-sing-box" 2>/dev/null)" = started ] || [ "$(cat "$K/state-anytls-socks-gateway" 2>/dev/null)" = started ] || [ "$(cat "$K/state-snell-shadowtls" 2>/dev/null)" = started ] || rm -f "$R/proc/net/tcp" "$R/proc/net/udp"
}
start_proc() {
    mkdir -p "$R/run" "$R/proc/$sup" "$R/proc/$wrk/fd" "$R/proc/net"
    printf '%s\n' "$sup" > "$pidf"
    printf '%s (supervise-daemo) S 1 1 1 0 -1 4194560 1 0 0 0 1 1 0 0 20 0 1 0 100 1148000 83 1\n' "$sup" > "$R/proc/$sup/stat"
    printf 'supervise-daemon\0%s\0--start\0' "$svc" > "$R/proc/$sup/cmdline"
    printf '%s (ld-musl-x86_64.) S %s 1 1 0 -1 4194560 1 0 0 0 1 1 0 0 20 0 1 0 100 15292000 1047 1\n' "$wrk" "$sup" > "$R/proc/$wrk/stat"
    case $svc in
        snell) printf 'ld-linux-x86-64.so.2\0--argv0\0/usr/local/bin/snell-server\0--\0/usr/local/bin/snell-server\0-c\0/etc/snell/snell-server.conf\0' > "$R/proc/$wrk/cmdline" ;;
        sing-box) printf '/usr/local/bin/sing-box\0run\0--disable-color\0-D\0/var/lib/sing-box\0-c\0/etc/sing-box/config.json\0' > "$R/proc/$wrk/cmdline" ;;
        anytls-socks-gateway) printf '/usr/local/bin/anytls-socks-gateway\0-config\0/etc/anytls-socks-gateway/config.json\0' > "$R/proc/$wrk/cmdline" ;;
        snell-shadowtls) printf '/usr/local/lib/alpine-proxy-manager/ext/shadow-tls\0config\0-c\0/etc/snell/shadow-tls.json\0' > "$R/proc/$wrk/cmdline" ;;
    esac
    rebuild_net
}
do_start() {
    knob fail_start && return 1
    [ -f "$conf" ] || return 1
    # BusyBox grep 对 NUL 与非法字节不可靠, 先把所有非字母数字换成空格
    tr -c 'A-Za-z0-9\n' ' ' < "$bin" 2>/dev/null | grep -q BADBIN && return 1
    if [ -s "$K/fail_port-$svc" ] || { [ "$svc" = snell ] && [ -s "$K/fail_port" ]; }; then
        fp=$(cat "$K/fail_port-$svc" 2>/dev/null || cat "$K/fail_port")
        grep -q ":$fp" "$conf" && return 1
        grep -q "\"listen_port\": $fp" "$conf" && return 1
    fi
    if [ "$svc" = sing-box ] && [ -s "$K/fail_method-sing-box" ]; then
        grep -qF "\"method\": \"$(cat "$K/fail_method-sing-box")\"" "$conf" && return 1
    fi
    # AnyTLS Gateway 的 start_pre 会先用 -check 校验配置 (桩二进制不解析参数, 这里只检查配置存在且非空)
    [ "$svc" != anytls-socks-gateway ] || [ -s "$conf" ] || return 1
    # sing-box 的 start_pre 会先 check 配置
    if [ "$svc" = sing-box ]; then
        "$bin" check -c "$conf" >/dev/null 2>&1 || return 1
    fi
    echo started > "$statef"
    start_proc
    return 0
}
case $act in
    status)
        # 真实 OpenRC 在非 root 下读不到服务依赖的配置时不给状态, 直接报错退出
        if [ -e "$K/noroot_status" ] && [ "$(id -u)" != 0 -o -n "${APM_FAKE_NOROOT:-}" ]; then echo " * $svc: \`/etc/$svc/config' is not readable" >&2; exit 1; fi
        st=$(state)
        echo " * status: $st"
        case $st in started) exit 0 ;; crashed) exit 32 ;; *) exit 3 ;; esac
        ;;
    start) do_start; exit $? ;;
    stop)
        knob fail_stop && exit 1
        echo stopped > "$statef"
        stop_proc
        if [ "$svc" = snell ] && [ "$(cat "$K/state-snell-shadowtls" 2>/dev/null)" = started ]; then echo stopped > "$K/state-snell-shadowtls"; rm -rf "$R/proc/24754" "$R/proc/24755" "$R/run/snell-shadowtls.pid"; rebuild_net; fi
        exit 0
        ;;
    restart)
        knob fail_restart && exit 1
        echo stopped > "$statef"
        stop_proc
        if [ "$svc" = snell ] && [ "$(cat "$K/state-snell-shadowtls" 2>/dev/null)" = started ]; then echo stopped > "$K/state-snell-shadowtls"; rm -rf "$R/proc/24754" "$R/proc/24755" "$R/run/snell-shadowtls.pid"; rebuild_net; fi
        do_start
        exit $?
        ;;
    *) echo "$*" >> "$K/violations"; exit 99 ;;
esac
EOS
    cat > "$_r/sbin/rc-update" <<'EOS'
#!/bin/sh
R=${APM_SYSROOT:?}
K=${APM_FAKE_RC_DIR:?}
echo "rc-update $*" >> "$K/calls"
[ ! -e "$K/fail_rcupdate" ] || exit 1
case $1 in
    add) mkdir -p "$R/etc/runlevels/$3"; ln -sf "/etc/init.d/$2" "$R/etc/runlevels/$3/$2" ;;
    del) rm -f "$R/etc/runlevels/$3/$2" ;;
esac
EOS
    cat > "$_r/sbin/addgroup" <<'EOS'
#!/bin/sh
R=${APM_SYSROOT:?}
[ ! -e "${APM_FAKE_RC_DIR:?}/fail_addgroup" ] || exit 1
for last; do :; done
echo "$last:x:101:" >> "$R/etc/group"
EOS
    cat > "$_r/sbin/adduser" <<'EOS'
#!/bin/sh
R=${APM_SYSROOT:?}
[ ! -e "${APM_FAKE_RC_DIR:?}/fail_adduser" ] || exit 1
for last; do :; done
echo "$last:x:100:101::/var/empty:/sbin/nologin" >> "$R/etc/passwd"
EOS
    cat > "$_r/sbin/deluser" <<'EOS'
#!/bin/sh
R=${APM_SYSROOT:?}
grep -v "^$1:" "$R/etc/passwd" > "$R/etc/passwd.new"; mv "$R/etc/passwd.new" "$R/etc/passwd"
# 与 Alpine 的 deluser 一致: 顺带删除同名的空用户组, 旋钮 deluser_keeps_group 可关闭
if [ ! -e "${APM_FAKE_RC_DIR:?}/deluser_keeps_group" ]; then
    grep -v "^$1:" "$R/etc/group" > "$R/etc/group.new"; mv "$R/etc/group.new" "$R/etc/group"
fi
EOS
    cat > "$_r/sbin/delgroup" <<'EOS'
#!/bin/sh
R=${APM_SYSROOT:?}
grep -v "^$1:" "$R/etc/group" > "$R/etc/group.new"; mv "$R/etc/group.new" "$R/etc/group"
EOS
    cat > "$_r/sbin/apk" <<'EOS'
#!/bin/sh
R=${APM_SYSROOT:?}
K=${APM_FAKE_RC_DIR:?}
case $1 in
    info) grep -qx "$3" "$R/.apk-installed" ;;
    add)
        [ ! -e "$K/fail_apk" ] || exit 1
        shift
        echo "apk add $*" >> "$K/apk-calls"
        # 旋钮: apk_error 文件的内容写到 stderr 并以 apk_rc (默认 1) 退出; apk_nopkg 里写一个包名, 对它报 no such package; apk_sleep 模拟很慢的安装
        if [ -s "$K/apk_error" ]; then cat "$K/apk_error" >&2; exit "$(cat "$K/apk_rc" 2>/dev/null || echo 1)"; fi
        if [ -s "$K/apk_nopkg" ]; then
            for a; do [ "$a" != "$(cat "$K/apk_nopkg")" ] || { printf 'ERROR: unable to select packages:\n  %s (no such package):\n' "$a" >&2; exit 1; }; done
        fi
        [ ! -e "$K/apk_sleep" ] || sleep "$(cat "$K/apk_sleep")"
        for a; do
            case $a in
                -*) ;;
                *)
                    echo "$a" >> "$R/.apk-installed"
                    case $a in
                        openssl|cmd:openssl)
                            # openssl 的桩转调宿主机的真实 openssl, 这样安装之后证书解析是真实的
                            if [ ! -e "$K/apk_no_binary" ]; then
                                mkdir -p "$R/usr/bin"
                                printf '#!/bin/sh\nexec /usr/bin/openssl "$@"\n' > "$R/usr/bin/openssl"
                                chmod +x "$R/usr/bin/openssl"
                            fi
                            ;;
                        libqrencode-tools|cmd:qrencode)
                            if [ ! -e "$K/apk_no_binary" ]; then
                                mkdir -p "$R/usr/bin"
                                printf '#!/bin/sh\n[ "$1" = -V ] && { echo "qrencode version 4.1.1"; exit 0; }\ncat > "${QR_CAPTURE:-/dev/null}"\nprintf QR-OUTPUT\\n\n' > "$R/usr/bin/qrencode"
                                chmod +x "$R/usr/bin/qrencode"
                            fi
                            ;;
                    esac
                    ;;
            esac
        done
        ;;
    *) exit 99 ;;
esac
EOS
    chmod +x "$_r"/sbin/rc-service "$_r"/sbin/rc-update "$_r"/sbin/addgroup "$_r"/sbin/adduser "$_r"/sbin/deluser "$_r"/sbin/delgroup "$_r"/sbin/apk
}

# mk_snell_zip DIR TAG MESSAGE, 在 DIR 生成 snell-server-TAG-linux-amd64.zip, 内含一个输出 MESSAGE 的真实 ELF 桩
# 用 git archive 生成 zip, 不需要 zip 命令
mk_snell_zip() {
    local _w
    _w=$(mktemp -d)
    mkdir -p "$1"
    mk_elf_stub "$_w/snell-server" "$3" || { rm -rf "$_w"; return 1; }
    git -C "$_w" init -q
    git -C "$_w" add snell-server
    git -C "$_w" -c user.name=t -c user.email=t@example.invalid commit -q -m x
    git -C "$_w" archive --format=zip -o "$1/snell-server-$2-linux-amd64.zip" HEAD
    rm -rf "$_w"
}

# 下载 shim: 与 wget 同形的参数, 按 URL 文件名在 $APM_TEST_ZIPS 里找文件, 记录 URL
mk_dl_shim() {
    cat > "$1" <<'EOS'
#!/bin/sh
while [ $# -gt 1 ]; do
    case $1 in
        -O) dest=$2; shift 2 ;;
        -T) shift 2 ;;
        *) shift ;;
    esac
done
echo "$1" >> "${APM_TEST_DL_LOG:?}"
[ -z "${APM_TEST_DL_FAIL:-}" ] || exit 1
f=${APM_TEST_ZIPS:?}/${1##*/}
[ -f "$f" ] || exit 1
cp "$f" "$dest"
EOS
    chmod +x "$1"
}


# mk_elf_exec STUB SIDECAR, 生成一个真实的 x86_64 ELF, 运行时 execve(SIDECAR, argv, envp)
# 这样既满足 "只执行 ELF", 又能由 SIDECAR 脚本模拟任意行为 (sing-box 的 version check generate)
# shellcheck disable=SC2059
mk_elf_exec() {
    local _plen _total _lo _hi
    [ "$(uname -m)" = x86_64 ] || return 1
    _plen=${#2}
    _total=$((160 + _plen + 1))
    _lo=$((_total % 256))
    _hi=$((_total / 256))
    {
        printf '\177ELF\002\001\001\000\000\000\000\000\000\000\000\000'
        printf '\002\000\076\000\001\000\000\000'
        printf '\170\000\100\000\000\000\000\000'
        printf '\100\000\000\000\000\000\000\000'
        printf '\000\000\000\000\000\000\000\000'
        printf '\000\000\000\000'
        printf '\100\000\070\000\001\000\000\000\000\000\000\000'
        printf '\001\000\000\000\005\000\000\000'
        printf '\000\000\000\000\000\000\000\000'
        printf '\000\000\100\000\000\000\000\000'
        printf '\000\000\100\000\000\000\000\000'
        printf "\\$(printf '%03o' "$_lo")\\$(printf '%03o' "$_hi")\\000\\000\\000\\000\\000\\000"
        printf "\\$(printf '%03o' "$_lo")\\$(printf '%03o' "$_hi")\\000\\000\\000\\000\\000\\000"
        printf '\000\020\000\000\000\000\000\000'
        # mov rdi,[rsp]; lea rsi,[rsp+8]; lea rdx,[rsi+rdi*8+8]; lea rdi,[rip+19]
        printf '\110\213\074\044'
        printf '\110\215\164\044\010'
        printf '\110\215\124\376\010'
        printf '\110\215\075\023\000\000\000'
        # mov eax,59; syscall; mov eax,60; mov edi,127; syscall
        printf '\270\073\000\000\000'
        printf '\017\005'
        printf '\270\074\000\000\000'
        printf '\277\177\000\000\000'
        printf '\017\005'
        printf '%s\0' "$2"
    } > "$1"
    chmod +x "$1"
}

# mk_sb_sidecar PATH VERSION, 模拟 sing-box 的 version check generate, 行为由旋钮文件控制
mk_sb_sidecar() {
    mkdir -p "$(dirname "$1")"
    cat > "$1" <<EOS
#!/bin/sh
V=$2
K=\${APM_FAKE_RC_DIR:-/nonexistent}
case \$1 in
    version)
        echo "sing-box version \$V"
        echo
        echo "Environment: go1.25.11 linux/amd64"
        ;;
    check)
        f=\$3
        [ -f "\$f" ] || { echo "FATAL read config" >&2; exit 1; }
        grep -q INVALID_FOR_CHECK "\$f" && { echo "FATAL decode config" >&2; exit 1; }
        for p in \$(sed -n 's/.*"\\(certificate_path\\|key_path\\)": "\\([^"]*\\)".*/\\2/p' "\$f"); do
            [ -f "\${APM_SYSROOT:-}\$p" ] || { echo "FATAL read certificate: open \$p: no such file or directory" >&2; exit 1; }
        done
        [ ! -e "\$K/check_fail" ] || exit 1
        # 旋钮 check_reject_text: 配置里含该文本时拒绝, 用来让某一个实例单独触发新版本的不兼容
        # 文件有多行时 每一行文本都出现在配置里才拒绝 (用来模拟只有合并后才出现的全局冲突)
        if [ -s "\$K/check_reject_text" ]; then
            hit=1
            while IFS= read -r t || [ -n "\$t" ]; do grep -qF "\$t" "\$f" || hit=0; done < "\$K/check_reject_text"
            [ "\$hit" = 0 ] || { echo "FATAL decode config: unknown field in \$(head -n 1 "\$K/check_reject_text")" >&2; exit 1; }
        fi
        [ ! -s "\$K/check_reject_version" ] || [ "\$(cat "\$K/check_reject_version")" != "\$V" ] || { echo "FATAL decode config: unknown field" >&2; exit 1; }
        exit 0
        ;;
    tools)
        # tools connect: 旋钮 tcp_fail 时立即失败, 否则像真的一样保持连接直到被超时终止 (退出码 124 由 timeout 给出)
        [ ! -e "\$K/tcp_fail" ] || { echo "FATAL dial tcp: connection refused" >&2; exit 1; }
        exec sleep 30
        ;;
    generate)
        [ ! -e "\$K/gen_fail" ] || exit 1
        # reality-keypair: 与官方一致的两行输出, 43 个字符的 base64url, 每次随机 (私钥与公钥在模拟里不配对, 只用于格式与流程测试)
        if [ "\$2" = reality-keypair ]; then
            [ ! -e "\$K/gen_fail" ] || exit 1
            pk=\$(head -c 32 /dev/urandom | base64 | tr -d '\\n=' | tr '+/' '-_')
            pb=\$(head -c 32 /dev/urandom | base64 | tr -d '\\n=' | tr '+/' '-_')
            printf 'PrivateKey: %s\\nPublicKey: %s\\n' "\$pk" "\$pb"
            exit 0
        fi
        # APM_FAKE_REAL_CERT=1 且宿主机有 openssl 时生成真实证书 (CN 与 DNS SAN 都是该名称, 与官方 sing-box generate tls-keypair 一致), 用来测试证书解析与 SNI
        if [ -n "\${APM_FAKE_REAL_CERT:-}" ] && command -v openssl >/dev/null 2>&1; then
            d=\$(mktemp -d)
            openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 30 -subj "/CN=\$3" -addext "subjectAltName=\${APM_FAKE_SAN:-DNS:\$3}" -keyout "\$d/k" -out "\$d/c" >/dev/null 2>&1
            cat "\$d/k" "\$d/c"
            rm -rf "\$d"
            exit 0
        fi
        printf -- '-----BEGIN PRIVATE KEY-----\\nFAKEPRIVATEKEYDATA\\n-----END PRIVATE KEY-----\\n-----BEGIN CERTIFICATE-----\\nFAKECERTFOR_%s\\n-----END CERTIFICATE-----\\n' "\$3"
        ;;
esac
exit 0
EOS
    chmod +x "$1"
}

# mk_sb_release DIR VERSION [SIDECAR_LABEL], 在 DIR 生成 sing-box-VERSION-linux-amd64-musl.tar.gz
# 内含 sing-box (真实 ELF, 行为由 sidecar 脚本模拟) 与 LICENSE, 设置 SB_LAST_SHA
mk_sb_release() {
    local _w _d _side
    _side=$1/sidecar-${3:-$2}.sh
    mk_sb_sidecar "$_side" "${4:-$2}"
    _w=$(mktemp -d)
    _d=$_w/sing-box-$2-linux-amd64-musl
    mkdir -p "$_d" "$1"
    mk_elf_exec "$_d/sing-box" "$_side" || { rm -rf "$_w"; return 1; }
    echo license > "$_d/LICENSE"
    ( cd "$_w" && tar -czf "$1/sing-box-$2-linux-amd64-musl.tar.gz" "sing-box-$2-linux-amd64-musl" )
    SB_LAST_SHA=$(sha256sum "$1/sing-box-$2-linux-amd64-musl.tar.gz" | awk '{ print $1 }')
    rm -rf "$_w"
}

t_done() {
    printf '%s: %s 通过, %s 失败\n' "$(basename "$0")" "$T_PASS" "$T_FAIL"
    [ "$T_FAIL" -eq 0 ]
}
