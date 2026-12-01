# shellcheck shell=sh
# Snell Managed Core: 由 Alpine Proxy Manager 安装并拥有的 Snell 的完整生命周期
#
# 原则
#   - 只管理自己安装的 Snell: 归属只看 cores/snell.meta, external 与归属不明的部署一律拒绝写操作
#   - 元数据最后写入, 之前任何一步失败都回滚到安装前, 绝不出现 managed=true 但 Snell 没装好
#   - PSK 只存在于 /etc/snell/snell-server.conf, 不进元数据, 日志与临时副本
#     自动生成的 PSK 只在生成当次打印一次, 之后读取只显示 "已配置"
#   - 状态判断复用 core_discover, 不看 /proc/*/comm
#   - 不实现 adopt 与 migrate
#
# 测试接缝: 设置 APM_SYSROOT 时, 系统工具 (apk adduser rc-service 等) 只在 sysroot 内查找,
#           找不到就失败, 因此测试永远不会调用真实的系统工具
#           chown 在 sysroot 模式下只记录到 $APM_SYSROOT/.chown.log
#           APM_DOWNLOADER 替换 wget, APM_SNELL_DL_BASE 覆盖下载地址, APM_SNELL_WAIT 覆盖等待秒数
#
# 退出码: 0 成功, 1 失败, 2 用法错误, 3 未实现, 4 被拒绝 (归属, 已存在, 残留)

# 唯一的默认 release 来源, 使用官方下载地址里的标签写法
SNELL_DEFAULT_RELEASE="v6.0.0"
SNELL_DL_BASE_DEFAULT="https://dl.nssurge.com/snell"
SNELL_USER="snell"
SNELL_GROUP="snell"
SNELL_DEPS="gcompat libstdc++ libgcc"
# 官方 v6.0.0 二进制 --help 与 Surge 手册确认的取值 (沙盒实测: 非法 mode 启动失败, 非法 dns-ip-preference 静默回落 default)
SNELL_MODES="default unshaped unsafe-raw"
SNELL_DNS_PREFS="default prefer-ipv4 prefer-ipv6 ipv4-only ipv6-only"
# 官方 v6.0.0 --help 列出的全部配置键
#   当前键 listen psk mode dns dns-ip-preference egress-interface
#   历史兼容别名 ipv-preference (等同 dns-ip-preference)
#   已弃用 ipv6 (false 映射 ipv4-only, true 映射 default, 设了 dns-ip-preference 则以后者为准)
SNELL_KEYS="listen psk mode dns dns-ip-preference ipv-preference ipv6 egress-interface"
SNELL_INIT_MARK="# apm-managed: snell"

# 固定布局 (逻辑路径, 访问时经 env_path)
SNELL_BIN=/usr/local/bin/snell-server
SNELL_PRELOAD=/lib/libgcompat.so.0
SNELL_CONF_DIR=/etc/snell
SNELL_CONF=/etc/snell/snell-server.conf
SNELL_INIT=/etc/init.d/snell
SNELL_LOG_DIR=/var/log/snell

SNELL_STAGING=
SNELL_LOCKED=0
SNELL_CREATED_VAR=0

_snell_say() { printf '%s\n' "$*"; }

# ---- 系统工具接缝 ----

_snell_tool() {
    local _n _d
    _n=$1
    if [ -n "${APM_SYSROOT:-}" ]; then
        for _d in /sbin /usr/sbin /bin /usr/bin; do
            if [ -x "$(env_path "$_d/$_n")" ]; then
                env_path "$_d/$_n"
                return 0
            fi
        done
        return 1
    fi
    command -v "$_n"
}

# _snell_run NAME ARGS..., 找不到工具时返回 127
_snell_run() {
    local _t _n
    _n=$1
    shift
    _t=$(_snell_tool "$_n") || return 127
    "$_t" "$@"
}

# chown 在 sysroot 模式下只记录, 宿主机上不存在 snell 用户
_snell_chown() {
    local _o
    _o=$1
    shift
    if [ -n "${APM_SYSROOT:-}" ]; then
        for _p in "$@"; do
            printf '%s %s\n' "$_o" "$(_core_logical "$_p")" >> "$(env_path /.chown.log)"
        done
        return 0
    fi
    chown "$_o" "$@"
}

_snell_rc() { _snell_run rc-service snell "$1"; }

# ---- 通用检查 ----

_snell_need_root() {
    if ! env_is_root; then
        apm_err "需要 root 权限"
        return 4
    fi
}

_snell_cleanup() {
    [ -z "$SNELL_STAGING" ] || rm -rf -- "$SNELL_STAGING"
    SNELL_STAGING=
    if [ "$SNELL_LOCKED" = 1 ]; then
        rm -rf -- "$(state_var)/snell.lock"
        SNELL_LOCKED=0
        # 数据目录是为锁临时创建的且没有别的内容时, 一并移除, 失败的命令不留痕迹
        [ "$SNELL_CREATED_VAR" = 1 ] && rmdir "$(state_var)" 2>/dev/null
        SNELL_CREATED_VAR=0
    fi
}

# 写操作期间忽略 HUP INT TERM: SSH 断线或 Ctrl+C 打断事务会留下半完成状态 (半装的 Core, 配置与实例不一致)
# 只有没有副作用的下载阶段允许被打断 (见 _snell_fetch), 子进程不会继承这里的忽略
# PIPE 用空操作 trap 而不是忽略: 非 TTY 的 ssh 断开后 stdout 变成断管, 主 shell 不能被 SIGPIPE 杀掉, 子进程仍保持默认处理 (忽略会让 head 之类的管道产生 write error 噪音)
_snell_signals_ignore() { trap '' HUP INT TERM; trap ':' PIPE; }

# PID 是不是当前进程的祖先 (沿 /proc 的父进程链向上 最多 30 层)
_snell_is_ancestor() {
    local _p _n
    _p=$$
    _n=0
    while [ "$_n" -lt 30 ]; do
        _p=$(sed 's/^.*) [A-Za-z] //' "/proc/$_p/stat" 2>/dev/null | cut -d' ' -f1)
        case $_p in ''|*[!0-9]*|0|1) return 1 ;; esac
        if [ "$_p" = "$1" ]; then
            # 只认 Manager 自己的进程 (旧版 manager update 的命令行是 sh 路径/proxy-manager 或 apm 加参数) 任意祖先进程持有的锁不算
            tr '\0' ' ' < "/proc/$_p/cmdline" 2>/dev/null | grep -Eq '(^|[ /])(proxy-manager|apm)( |$)'
            return $?
        fi
        _n=$((_n + 1))
    done
    return 1
}

_snell_lock() {
    local _l _pid
    _l=$(state_var)/snell.lock
    [ -d "$(state_var)" ] || SNELL_CREATED_VAR=1
    mkdir -p -- "$(state_var)" || return 1
    chmod 700 -- "$(state_var)" 2>/dev/null
    if ! mkdir -- "$_l" 2>/dev/null; then
        _pid=$(head -n 1 "$_l/pid" 2>/dev/null)
        # 锁由本进程的祖先持有 (旧版 Manager 的 manager update 持锁并以子进程调用新版安装器 安装器再调用迁移) 视为同一次更新的一部分 可重入
        # 不重复获取 也不在退出时释放 (SNELL_LOCKED 保持 0) 锁仍由祖先负责
        if [ -n "$_pid" ] && _snell_is_ancestor "$_pid"; then
            return 0
        fi
        if [ -n "$_pid" ] && kill -0 "$_pid" 2>/dev/null; then
            apm_err "另一个 Manager 写操作正在运行 (pid $_pid), 请等待它结束"
            return 4
        fi
        rm -rf -- "$_l"
        mkdir -- "$_l" 2>/dev/null || return 1
    fi
    SNELL_LOCKED=1
    printf '%s\n' "$$" > "$_l/pid"
    _snell_signals_ignore
    _snell_sweep_staging
}

# 持有独占锁时不可能有别的写操作在使用暂存目录, 剩下的都是被 kill -9 或断电打断的操作留下的
# 里面有实例文件的副本 (含凭据), 不让它们一直留在 /var/tmp
_snell_sweep_staging() {
    local _d
    for _d in "$(env_path /var/tmp)"/apm-snell.*; do
        [ -d "$_d" ] && rm -rf -- "$_d"
    done
    return 0
}

# 允许写操作之前的归属检查, 参数 allow_broken 为 yes 时允许 managed 但 broken 的实例
# 失败返回 4 并说明原因
_snell_require_managed() {
    core_discover snell
    if [ "$CF_INSTALLED" = no ]; then
        apm_err "未检测到 Snell"
        return 4
    fi
    if [ "$CF_INSTALLED" = unverified ]; then
        apm_err "检测到 Snell 命名入口但它不是已确认的 ELF, 拒绝执行写操作"
        return 4
    fi
    if [ "$CF_META_STATE" = invalid ]; then
        apm_err "Manager 元数据异常, 无法证明这是由 Alpine Proxy Manager 管理的 Snell, 拒绝执行写操作"
        return 4
    fi
    if [ "$CF_MANAGED" != yes ]; then
        apm_err "检测到现有 Snell 部署, 但该实例不是由 Alpine Proxy Manager 管理"
        apm_err "拒绝执行写操作, 不会覆盖或接管"
        return 4
    fi
    if [ "$CF_STATE" = broken ] && [ "${1:-no}" != yes ]; then
        apm_err "Snell 处于异常状态 (二进制无法给出版本), 请先执行 snell update --force 或 snell uninstall"
        return 4
    fi
    return 0
}

# ---- 文件与校验 ----

_snell_valid_port() {
    case $1 in ''|*[!0-9]*) return 1 ;; esac
    [ ${#1} -le 5 ] && [ "$1" -ge 1025 ] && [ "$1" -le 65535 ]
}

# IPv6 字面量 (不含方括号): 只含十六进制 冒号 点, 至多一个 ::, 非压缩写法正好 8 组, 末尾可以是内嵌 IPv4 (占 2 组)
_snell_valid_ipv6() {
    printf '%s\n' "$1" | awk '
        function grp(g) { return length(g) >= 1 && length(g) <= 4 && g ~ /^[0-9A-Fa-f]+$/ }
        function cnt(p, last,   n, a, i, c) {
            if (p == "") return 0
            n = split(p, a, ":"); c = 0
            for (i = 1; i <= n; i++) {
                if (grp(a[i])) c++
                else if (last && i == n && a[i] ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) c += 2
                else return -1
            }
            return c
        }
        {
            s = $0
            if (s !~ /^[0-9A-Fa-f:.]+$/) exit 1
            i = index(s, "::")
            if (i) {
                l = substr(s, 1, i - 1); r = substr(s, i + 2)
                if (index(r, "::") || substr(r, 1, 1) == ":") exit 1
                x = cnt(l, 0); y = cnt(r, 1)
                if (x < 0 || y < 0 || x + y > 7) exit 1
                exit 0
            }
            x = cnt(s, 1)
            exit (x == 8) ? 0 : 1
        }'
}

# listen 值: 逗号分隔的 ADDR:PORT, ADDR 为 IPv4 或 [IPv6], 与 Snell 官方写法一致 (例如 0.0.0.0:20001,[::]:20001)
_snell_valid_listen() {
    local _item _h _p _seen
    [ -n "$1" ] || return 1
    _seen=" "
    for _item in $(printf '%s' "$1" | tr ',' ' '); do
        case $_item in *:*) ;; *) return 1 ;; esac
        _h=${_item%:*}
        _p=${_item##*:}
        _snell_valid_port "$_p" || return 1
        case $_h in
            \[*\]) _h=${_h#\[}; _snell_valid_ipv6 "${_h%\]}" || return 1 ;;
            *) is_ipv4 "$_h" || return 1 ;;
        esac
        case $_seen in *" $_item "*) return 1 ;; esac
        _seen="$_seen$_item "
    done
}

# 官方规则 12 到 255 字节 (v6.0.0 --help)
# APM 另外限定为可打印 ASCII 且不含空白: 配置文件按行解析, 空白与控制字符在 ini 解析中的行为没有官方说明, 非 ASCII 无法安全进入 Surge 单行与分享链接
# 逗号 引号 反斜杠等字符允许写入服务端配置 (实测服务端接受), 但 Surge 单行无法安全表达, 导出时单独拒绝 见 client.sh
_snell_valid_psk() { printf '%s' "$1" | LC_ALL=C grep -Eq '^[!-~]{12,255}$'; }

# 自定义 DNS 服务器列表: 逗号分隔的 IPv4 或 IPv6 地址, 不带端口
# 实测官方二进制遇到带端口或非地址的值会段错误, 所以这里必须严格校验
_snell_valid_dns() {
    local _item _seen
    [ -n "$1" ] || return 1
    _seen=","
    for _item in $(printf '%s' "$1" | tr ',' ' '); do
        case $_item in
            *[!0-9A-Fa-f:.]*) return 1 ;;
            *:*) _snell_valid_ipv6 "$_item" || return 1 ;;
            *) is_ipv4 "$_item" || return 1 ;;
        esac
        case $_seen in *",$_item,"*) return 1 ;; esac
        _seen="$_seen$_item,"
    done
}

# 网卡名: Linux 限 15 字符
_snell_valid_iface() { printf '%s' "$1" | grep -Eq '^[A-Za-z0-9_.:-]{1,15}$'; }

_snell_valid_dnspref() {
    local _m
    for _m in $SNELL_DNS_PREFS; do
        [ "$1" = "$_m" ] && return 0
    done
    return 1
}

# 实例名称只用于客户端导出的标签, 1 到 64 个字符, 不含控制字符
_snell_valid_name() {
    [ -n "$1" ] && [ ${#1} -le 64 ] || return 1
    printf '%s' "$1" | LC_ALL=C grep -q '[[:cntrl:]]' && return 1
    return 0
}

_snell_valid_mode() {
    local _m
    for _m in $SNELL_MODES; do
        [ "$1" = "$_m" ] && return 0
    done
    return 1
}

# 读取配置里某个键的值 (取第一次出现, 去掉首尾空白), 键不存在输出空
_snell_conf_get() { # FILE KEY
    sed -n "s/^[[:space:]]*$2[[:space:]]*=[[:space:]]*//p" "$1" | head -n 1 | sed 's/[[:space:]]*$//'
}

# 配置校验器, 供 txn_commit 与导出使用: 单个 [snell-server] 段
# 键集合以官方 v6.0.0 --help 为准 (SNELL_KEYS) 每个键校验取值, 未知键与重复键拒绝
# 官方二进制对未知键静默忽略 对非法 dns-ip-preference 静默回落 default 对非法 listen 回落 0.0.0.0:7177 对非法 dns 段错误
# 所以这里不能放过任何一项
# 支持合法键的读取与保留 不等于每个键都有独立交互: 没有菜单的键 (dns egress-interface ipv6 ipv-preference) 手工写入后同样被接受与保留
snell_validate_config() {
    local _f _k _v _n _a
    _f=$1
    [ -r "$_f" ] || { apm_err "无法读取候选配置"; return 1; }
    [ "$(grep -c '^\[snell-server\][[:space:]]*$' "$_f")" = 1 ] || { apm_err "配置必须恰好有一个 [snell-server] 段"; return 1; }
    if grep -Env '^[[:space:]]*($|#|\[snell-server\][[:space:]]*$|[A-Za-z0-9_-]+[[:space:]]*=)' "$_f" | head -n 1 | grep -q .; then
        apm_err "配置含有无法识别的行"
        return 1
    fi
    # shellcheck disable=SC2013
    for _k in $(sed -n 's/^[[:space:]]*\([A-Za-z0-9_-][A-Za-z0-9_-]*\)[[:space:]]*=.*/\1/p' "$_f"); do
        case " $SNELL_KEYS " in *" $_k "*) ;; *) apm_err "配置含有 Snell v6 不支持的键: $_k (官方支持 $SNELL_KEYS)"; return 1 ;; esac
    done
    _n=$(sed -n 's/^[[:space:]]*\([A-Za-z0-9_-][A-Za-z0-9_-]*\)[[:space:]]*=.*/\1/p' "$_f" | sort | uniq -d | head -n 1)
    [ -z "$_n" ] || { apm_err "配置含有重复的键: $_n"; return 1; }
    _v=$(_snell_conf_get "$_f" listen)
    _snell_valid_listen "$_v" || { apm_err "listen 无效: 需要 ADDR:PORT 逗号分隔, 端口 1025 到 65535"; return 1; }
    _v=$(_snell_conf_get "$_f" psk)
    _snell_valid_psk "$_v" || { apm_err "psk 无效: 需要 12 到 255 个可打印 ASCII 字符 (不含空白)"; return 1; }
    _v=$(_snell_conf_get "$_f" mode)
    if [ -n "$_v" ]; then
        _snell_valid_mode "$_v" || { apm_err "mode 取值无效: $_v (官方取值: $SNELL_MODES)"; return 1; }
    fi
    _v=$(_snell_conf_get "$_f" dns-ip-preference)
    if [ -n "$_v" ]; then
        _snell_valid_dnspref "$_v" || { apm_err "dns-ip-preference 取值无效: $_v (官方取值: $SNELL_DNS_PREFS)"; return 1; }
    fi
    _a=$(_snell_conf_get "$_f" ipv-preference)
    if [ -n "$_a" ]; then
        _snell_valid_dnspref "$_a" || { apm_err "ipv-preference 取值无效: $_a (它是 dns-ip-preference 的别名)"; return 1; }
        if [ -n "$_v" ] && [ "$_v" != "$_a" ]; then
            apm_err "ipv-preference 与 dns-ip-preference 同时出现且取值不同, 官方没有说明优先级, 请只保留一个"
            return 1
        fi
    fi
    _v=$(_snell_conf_get "$_f" ipv6)
    if [ -n "$_v" ]; then
        case $_v in true|false) ;; *) apm_err "ipv6 取值无效: $_v (已弃用的兼容键 只接受 true false 实测其他值被当作 ipv4-only)"; return 1 ;; esac
    fi
    _v=$(_snell_conf_get "$_f" dns)
    if [ -n "$_v" ]; then
        _snell_valid_dns "$_v" || { apm_err "dns 无效: 需要逗号分隔的 IPv4 或 IPv6 地址, 不带端口 (官方二进制遇到其他写法会崩溃)"; return 1; }
    fi
    _v=$(_snell_conf_get "$_f" egress-interface)
    if [ -n "$_v" ]; then
        _snell_valid_iface "$_v" || { apm_err "egress-interface 无效: 需要网卡名 (最长 15 个字符)"; return 1; }
    fi
    return 0
}

# 生效的 DNS 地址族偏好 (配置里没写时是官方默认 default)
# 优先 dns-ip-preference 其次 ipv-preference 其次已弃用的 ipv6 (false 映射 ipv4-only true 映射 default)
snell_effective_dnspref() { # FILE -> 偏好值 与 来源 (空格分隔)
    local _v
    _v=$(_snell_conf_get "$1" dns-ip-preference)
    [ -z "$_v" ] || { printf '%s config' "$_v"; return 0; }
    _v=$(_snell_conf_get "$1" ipv-preference)
    [ -z "$_v" ] || { printf '%s alias' "$_v"; return 0; }
    _v=$(_snell_conf_get "$1" ipv6)
    case $_v in
        false) printf 'ipv4-only deprecated-ipv6'; return 0 ;;
        true) printf 'default deprecated-ipv6'; return 0 ;;
    esac
    printf 'default builtin'
}

# 生效的 mode (配置里没写时是官方默认 default)
snell_effective_mode() { # FILE -> 模式值 与 来源
    local _v
    _v=$(_snell_conf_get "$1" mode)
    if [ -n "$_v" ]; then printf '%s config' "$_v"; else printf 'default builtin'; fi
}

# ---- 历史配置兼容性 (1.0.0) ----
# 1.0.0 之前的校验器只检查键名 不检查取值 所以旧实例的配置里可能有取值非法的键 (最常见 dns-ip-preference = ipv4-first)
# 官方二进制对这些值不拒绝 它记录错误并静默回落到默认值 实例照常运行 新的校验器会拒绝它们 如果不处理 config set 与导出都会被拒绝
# 更新到新版之前先检测 由用户重新选择合法值 迁移前备份 迁移后用新校验器验证 不放宽校验
# 问题列表每行 类型|键|当前值|说明
#   可选择修复 pref (dns-ip-preference 与 ipv-preference 取值) conflict (别名与主键冲突) mode ipv6 dns iface unknown
#   只能人工处理 manual (结构 listen psk 重复键 这些没有可以代替用户选择的合法值 改 PSK 会让客户端全部失效)
snell_compat_problems() { # FILE
    local _f _k _v _a
    _f=$1
    [ -r "$_f" ] || return 0
    if [ "$(grep -c '^\[snell-server\][[:space:]]*$' "$_f")" != 1 ]; then
        printf 'manual|[snell-server]||配置必须恰好有一个 [snell-server] 段\n'
        return 0
    fi
    if grep -Env '^[[:space:]]*($|#|\[snell-server\][[:space:]]*$|[A-Za-z0-9_-]+[[:space:]]*=)' "$_f" | head -n 1 | grep -q .; then
        printf 'manual|||配置含有无法识别的行\n'
        return 0
    fi
    # shellcheck disable=SC2013
    for _k in $(sed -n 's/^[[:space:]]*\([A-Za-z0-9_-][A-Za-z0-9_-]*\)[[:space:]]*=.*/\1/p' "$_f" | sort -u); do
        case " $SNELL_KEYS " in *" $_k "*) ;; *) printf 'unknown|%s|%s|官方 v6.0.0 不支持这个键 官方二进制会忽略它\n' "$_k" "$(_snell_conf_get "$_f" "$_k" | cut -c1-40)" ;; esac
    done
    for _k in $(sed -n 's/^[[:space:]]*\([A-Za-z0-9_-][A-Za-z0-9_-]*\)[[:space:]]*=.*/\1/p' "$_f" | sort | uniq -d); do
        printf 'manual|%s||重复的键 官方没有说明取哪一个\n' "$_k"
    done
    _v=$(_snell_conf_get "$_f" listen)
    _snell_valid_listen "$_v" || printf 'manual|listen|%s|listen 无效 非法的 listen 会让官方二进制静默监听 0.0.0.0:7177\n' "$(printf '%s' "$_v" | cut -c1-60)"
    _v=$(_snell_conf_get "$_f" psk)
    _snell_valid_psk "$_v" || printf 'manual|psk||psk 不符合 12 到 255 个可打印 ASCII 且不含空白 (不显示值 更换 PSK 会让所有客户端失效 需要人工处理)\n'
    _v=$(_snell_conf_get "$_f" mode)
    if [ -n "$_v" ] && ! _snell_valid_mode "$_v"; then printf 'mode|mode|%s|非法的 mode 官方二进制无法启动\n' "$_v"; fi
    _v=$(_snell_conf_get "$_f" dns-ip-preference)
    if [ -n "$_v" ] && ! _snell_valid_dnspref "$_v"; then printf 'pref|dns-ip-preference|%s|非法取值 官方二进制记录错误后静默回落 default 实例按 default 运行\n' "$_v"; fi
    _a=$(_snell_conf_get "$_f" ipv-preference)
    if [ -n "$_a" ]; then
        if ! _snell_valid_dnspref "$_a"; then
            printf 'pref|ipv-preference|%s|非法取值 它是 dns-ip-preference 的别名\n' "$_a"
        elif [ -n "$_v" ] && _snell_valid_dnspref "$_v" && [ "$_v" != "$_a" ]; then
            printf 'conflict|ipv-preference|%s|与 dns-ip-preference (%s) 取值不同 官方没有说明优先级\n' "$_a" "$_v"
        fi
    fi
    _v=$(_snell_conf_get "$_f" ipv6)
    if [ -n "$_v" ]; then case $_v in true|false) ;; *) printf 'ipv6|ipv6|%s|已弃用的键只接受 true false 其他值被官方二进制当作 false (ipv4-only)\n' "$_v" ;; esac; fi
    _v=$(_snell_conf_get "$_f" dns)
    if [ -n "$_v" ] && ! _snell_valid_dns "$_v"; then printf 'dns|dns|%s|dns 必须是逗号分隔的 IPv4 或 IPv6 地址且不带端口 否则官方二进制会崩溃\n' "$(printf '%s' "$_v" | cut -c1-60)"; fi
    _v=$(_snell_conf_get "$_f" egress-interface)
    if [ -n "$_v" ] && ! _snell_valid_iface "$_v"; then printf 'iface|egress-interface|%s|网卡名最长 15 个字符 只含字母数字 _ . : -\n' "$_v"; fi
    return 0
}

# 某类问题的合法取值与推荐值 输出 合法取值|推荐值|推荐理由
_snell_compat_options() { # TYPE
    case $1 in
        pref) printf '%s|default|官方二进制对非法值回落 default 选 default 与实例当前实际的运行行为一致' "$SNELL_DNS_PREFS" ;;
        conflict) printf '%s|default|两个键取值必须一致 default 是官方默认值' "$SNELL_DNS_PREFS" ;;
        mode) printf '%s|default|官方默认模式 (客户端的 mode 必须与服务端一致)' "$SNELL_MODES" ;;
        ipv6) printf 'false true|false|官方二进制把非法值当作 false (ipv4-only) 选 false 保持当前运行行为' ;;
        dns) printf '移除 重新输入|移除|移除后使用系统 DNS' ;;
        iface) printf '移除 重新输入|移除|移除后不绑定出口网卡' ;;
        unknown) printf '删除 保留并取消|删除|官方二进制会忽略这个键 删除不改变运行行为' ;;
    esac
}

# 检测 输出人类可读的说明 退出码 0 兼容或不适用 10 有可选择修复的问题 11 含只能人工处理的问题
snell_compat_check() {
    local _c _p _t _k _v _w _opt _name _manual _n
    core_discover snell
    [ "$CF_INSTALLED" = yes ] && [ "$CF_MANAGED" = yes ] || return 0
    [ "$CF_CONFIG_READABLE" = yes ] || return 0
    _c=$(env_path "$CF_CONFIG")
    _p=$(snell_compat_problems "$_c")
    [ -n "$_p" ] || return 0
    _name=$(kv_get "$(core_meta_file snell)" instance_name)
    printf 'Snell 实例 %s 的配置与新版校验不兼容\n' "${_name:-Snell}"
    printf '配置文件 %s\n' "$CF_CONFIG"
    _manual=0
    _n=0
    while IFS='|' read -r _t _k _v _w; do
        [ -n "$_t" ] || continue
        _n=$((_n + 1))
        printf '  %s. 参数 %s 当前值 %s\n' "$_n" "${_k:--}" "${_v:-(空)}"
        printf '     原因 %s\n' "$_w"
        if [ "$_t" = manual ]; then
            _manual=1
            printf '     这一项没有可以代替你选择的合法值 需要人工处理\n'
        else
            _opt=$(_snell_compat_options "$_t")
            printf '     合法选项 %s 推荐 %s (%s)\n' "$(printf '%s' "$_opt" | cut -d'|' -f1)" "$(printf '%s' "$_opt" | cut -d'|' -f2)" "$(printf '%s' "$_opt" | cut -d'|' -f3)"
        fi
    done <<EOF
$_p
EOF
    [ "$_manual" = 0 ] || return 11
    return 10
}

# 对配置应用修复动作 动作文件每行 set|键|值 或 del|键 其余行原样保留 输出到候选文件
_snell_compat_edit() { # CONF ACTIONS CAND
    awk -v act="$2" '
        BEGIN {
            while ((getline l < act) > 0) {
                n = split(l, a, "|")
                if (a[1] == "set") { setv[a[2]] = a[3]; has[a[2]] = 1 }
                else if (a[1] == "del") { del[a[2]] = 1 }
            }
        }
        {
            if (match($0, /^[[:space:]]*[A-Za-z0-9_-]+[[:space:]]*=/)) {
                k = $0; sub(/^[[:space:]]*/, "", k); sub(/[[:space:]]*=.*/, "", k)
                if (k in del) next
                if (k in has) { print k " = " setv[k]; done[k] = 1; next }
            }
            print
        }
        END { for (k in has) if (!(k in done)) print k " = " setv[k] }' "$1" > "$3"
}

# 端口是否已被监听 (tcp 或 udp), 来自 /proc/net
_snell_port_in_use() {
    [ -n "$(_core_proc_listeners "" " $1 ")" ]
}

_snell_rand_port() {
    local _i _n _p
    _i=0
    while [ "$_i" -lt 30 ]; do
        _n=$(od -An -N2 -tu2 /dev/urandom 2>/dev/null | tr -d ' \n')
        [ -n "$_n" ] || return 1
        _p=$((10240 + _n % 21760))
        _snell_port_in_use "$_p" || { printf '%s' "$_p"; return 0; }
        _i=$((_i + 1))
    done
    return 1
}

_snell_gen_psk() {
    local _p
    _p=$(tr -dc 'A-Za-z0-9' < /dev/urandom 2>/dev/null | head -c 32)
    [ "${#_p}" -eq 32 ] || return 1
    printf '%s' "$_p"
}

# 把 listen 里的端口列表输出为空格分隔
_snell_ports_of() { printf '%s' "$1" | tr ',' '\n' | sed -n 's/.*:\([0-9][0-9]*\)[[:space:]]*$/\1/p' | tr '\n' ' ' | sed 's/ $//'; }

# 只改端口: 每个监听项的地址与顺序原样保留, 逗号分隔, 不带空格 (listen LIST PORT)
_snell_listen_with_port() {
    printf '%s' "$1" | tr ',' '\n' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | awk -v p="$2" '
        NF { sub(/:[0-9]+$/, ":" p); printf "%s%s", (n++ ? "," : ""), $0 }'
}

# 本机是否有可用的全局 IPv6: 协议栈没有被禁用, 并且有全局范围的地址
# 只说明本机能监听 IPv6, 不代表公网 IPv6 可达 (路由 防火墙 上游网络都在容器外)
_snell_ipv6_usable() {
    local _d
    _d=$(env_path /proc/sys/net/ipv6/conf/all/disable_ipv6)
    [ ! -r "$_d" ] || [ "$(cat "$_d" 2>/dev/null)" != 1 ] || return 1
    [ -r "$(env_path /proc/net/if_inet6)" ] || return 1
    # if_inet6 每行: 地址 接口序号 前缀长度 范围 标志 名称, 范围 00 是全局范围
    # 唯一本地地址 fc00::/7 (ULA, 例如容器内网的 fd42:...) 也是全局范围, 但不能从公网访问, 不算
    awk 'tolower($1) !~ /^f[cd]/ && $4 == "00" { f = 1 } END { exit !f }' "$(env_path /proc/net/if_inet6)"
}

# 配置要求的监听项里, 哪些没有对应的实际监听: 输出 ADDR:PORT, 每行一个
# 参数: 配置的 listen, CF_LISTEN 格式的实际监听 (协议 地址:端口 inode)
# 按 地址+端口 比对, 不能只比端口: 配置了 IPv6 而实际只有 IPv4 时端口集合相同, 但 IPv6 监听缺失
# 覆盖关系: 配置的具体地址可以由同端口同协议族的通配地址覆盖; IPv4 与 IPv6 互不覆盖
# 不让 [::] 去覆盖 0.0.0.0: Snell 在同一端口同时绑定 IPv4 与 IPv6 时 IPv6 socket 必然是 v6only,
# 而 /proc/net/tcp6 分不出 v6only, 放宽会把真正缺失的 IPv4 监听当成已满足
_snell_listen_missing() {
    {
        printf '%s\n' "$1" | tr ',' '\n' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | awk 'NF { print "C", $0 }'
        printf '%s\n' "$2" | awk '$1 == "tcp" { print "A", $2 }'
    } | awk '
        function port(x) { sub(/.*:/, "", x); return x }
        function addr(x,   p) { p = port(x); return substr(x, 1, length(x) - length(p) - 1) }
        function norm(x,   a) {
            a = addr(x)
            if (a == "[::0]" || a == "[0:0:0:0:0:0:0:0]") a = "[::]"
            return a ":" port(x)
        }
        $1 == "A" { act[norm($2)] = 1; next }
        $1 == "C" { cfg[++n] = norm($2) }
        END {
            for (i = 1; i <= n; i++) {
                c = cfg[i]; p = port(c); a = addr(c)
                if (c in act) continue
                if (a !~ /^\[/) {
                    if (a != "0.0.0.0" && (("0.0.0.0:" p) in act)) continue
                } else if (a != "[::]" && (("[::]:" p) in act)) continue
                print c
            }
        }'
}

# ---- 发布与下载 ----

# 规范化 release 标签: v6.0.0-rc2 与 v6.0.0rc2 视为同一个, 输出官方下载地址使用的写法
snell_norm_release() {
    printf '%s' "$1" | sed 's/^\(v[0-9][0-9.]*\)-/\1/'
}

_snell_valid_release() { printf '%s' "$1" | grep -Eq '^v6\.[0-9]+\.[0-9]+([a-z]+[0-9]*)?$'; }

_snell_asset_arch() {
    case ${APM_ARCH:-$(uname -m)} in
        x86_64) printf 'amd64' ;;
        aarch64) printf 'aarch64' ;;
        x86|i386|i486|i586|i686) printf 'i386' ;;
        *) return 1 ;;
    esac
}

_snell_fetch() {
    local _dl _rc
    _dl=${APM_DOWNLOADER:-wget}
    command -v "$_dl" >/dev/null 2>&1 || { apm_err "缺少下载工具 $_dl"; return 1; }
    rm -f -- "$2"
    # 下载阶段没有副作用, 允许 Ctrl+C 与断线中止: exit 会触发调用方的 EXIT trap 清理临时目录与锁
    trap 'exit 130' HUP INT TERM
    "$_dl" -q -T 30 -O "$2" "$1" 2>/dev/null && [ -s "$2" ]
    _rc=$?
    if [ "$SNELL_LOCKED" = 1 ]; then _snell_signals_ignore; else trap - HUP INT TERM; fi
    return "$_rc"
}

_snell_ensure_staging() {
    local _vt
    [ -z "$SNELL_STAGING" ] || return 0
    _vt=$(env_path /var/tmp)
    mkdir -p -- "$_vt" || return 1
    SNELL_STAGING=$(mktemp -d "$_vt/apm-snell.XXXXXX") || { apm_err "无法创建临时目录"; return 1; }
    chmod 700 -- "$SNELL_STAGING"
}

# 依赖: 只在写操作里安装, 只读命令绝不调用
_snell_ensure_deps() {
    local _p _missing
    _missing=
    for _p in $SNELL_DEPS; do
        _snell_run apk info -e "$_p" >/dev/null 2>&1 || _missing="$_missing $_p"
    done
    [ -n "$_missing" ] || return 0
    _snell_say "安装运行依赖:$_missing"
    # shellcheck disable=SC2086
    _snell_run apk add --no-cache $_missing >/dev/null 2>&1 || {
        apm_err "安装运行依赖失败:$_missing"
        return 1
    }
}

# 下载, 校验并试运行, 设置 SNELL_NEW_BIN SNELL_NEW_REPORTED
_snell_stage_release() {
    local _tag _arch _url _zip _dir _out
    _tag=$1
    _arch=$(_snell_asset_arch) || { apm_err "当前 CPU 架构没有 Snell 官方 Server 二进制 (支持 amd64, aarch64, i386)"; return 1; }
    _snell_ensure_staging || return 1
    _url="${APM_SNELL_DL_BASE:-$SNELL_DL_BASE_DEFAULT}/snell-server-$_tag-linux-$_arch.zip"
    _zip=$SNELL_STAGING/snell.zip
    _dir=$SNELL_STAGING/x
    _snell_say "下载 $_url"
    _snell_fetch "$_url" "$_zip" || { apm_err "下载失败: $_url"; return 1; }
    unzip -l "$_zip" >/dev/null 2>&1 || { apm_err "压缩包损坏或格式无效"; return 1; }
    mkdir -p -- "$_dir"
    unzip -o -q "$_zip" snell-server -d "$_dir" >/dev/null 2>&1 || { apm_err "压缩包内没有 snell-server 或解压失败"; return 1; }
    SNELL_NEW_BIN=$_dir/snell-server
    [ "$(core_file_kind "$SNELL_NEW_BIN")" = elf ] || { apm_err "下载的 snell-server 不是 ELF, 拒绝运行"; return 1; }
    chmod 755 -- "$SNELL_NEW_BIN"
    _snell_chown root:root "$SNELL_NEW_BIN" || { apm_err "设置 snell-server 属主失败"; return 1; }
    _out=$(_core_timeout "$SNELL_NEW_BIN" -v 2>&1 | head -n 3)
    SNELL_NEW_REPORTED=$(printf '%s\n' "$_out" | sed -n 's/.*snell-server \(v[0-9][0-9A-Za-z.]*\).*/\1/p' | head -n 1)
    case $SNELL_NEW_REPORTED in
        v6.*) ;;
        *) apm_err "新的 snell-server 无法执行或不是 Snell v6, 可能缺少 gcompat, libstdc++, libgcc, 或临时目录以 noexec 挂载"; return 1 ;;
    esac
}

# ---- 元数据 ----

# _snell_write_meta EXACT REPORTED CREATED_USER CREATED_GROUP, 先写候选再校验再原子替换
_snell_write_meta() {
    local _f _c
    _f=$(core_meta_file snell)
    state_ensure_dirs || return 1
    _c=$(txn_new_candidate "$_f") || return 1
    {
        printf 'schema=1\nmanaged=true\ncore=snell\n'
        printf 'exact_release=%s\nreported_version=%s\n' "$1" "$2"
        printf 'binary_path=%s\nconfig_path=%s\nservice_name=snell\nlog_dir=%s\n' "$SNELL_BIN" "$SNELL_CONF" "$SNELL_LOG_DIR"
        printf 'installed_at=%s\ncreated_user=%s\ncreated_group=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$3" "$4"
        [ -z "${SNELL_NAME:-}" ] || printf 'instance_name=%s\n' "$SNELL_NAME"
    } > "$_c" || { rm -f -- "$_c"; return 1; }
    txn_commit "$_f" "$_c" kv_check_syntax
}

# 更新元数据里的一个键值, 用于 update 成功后
_snell_update_meta() { # EXACT REPORTED
    local _f _c
    _f=$(core_meta_file snell)
    _c=$(txn_new_candidate "$_f") || return 1
    awk -v e="$1" -v r="$2" '
        /^exact_release=/ { print "exact_release=" e; next }
        /^reported_version=/ { print "reported_version=" r; next }
        { print }' "$_f" > "$_c" || { rm -f -- "$_c"; return 1; }
    txn_commit "$_f" "$_c" kv_check_syntax
}

# ---- OpenRC 脚本 ----

_snell_write_init() {
    local _t
    _t=$(env_path "$SNELL_INIT")
    mkdir -p -- "$(dirname "$_t")" || return 1
    case $(command -v snn_mode >/dev/null 2>&1 && snn_mode) in
        egress|access)
            snn_init_text "$(snn_mode)" > "$_t" || return 1
            chmod 755 -- "$_t"
            return 0
            ;;
    esac
    cat > "$_t" <<'EOF'
#!/sbin/openrc-run
# apm-managed: snell
# 由 Alpine Proxy Manager 生成, 请使用 proxy-manager snell 管理, 手工修改可能被覆盖

name="snell"
description="Snell proxy server (managed by Alpine Proxy Manager)"
command="/usr/local/bin/snell-server"
command_args="-c /etc/snell/snell-server.conf"
command_user="snell:snell"
supervisor="supervise-daemon"
respawn_delay=5
respawn_max=5
respawn_period=60
pidfile="/run/${RC_SVCNAME}.pid"
output_log="/var/log/snell/access.log"
error_log="/var/log/snell/error.log"
required_files="/etc/snell/snell-server.conf"
# 官方二进制是 glibc 程序, Alpine 上通过 gcompat 运行
export LD_PRELOAD="/lib/libgcompat.so.0"

depend() {
    need net
    after firewall
}

start_pre() {
    # 降权运行的进程必须能写日志, 否则会静默启动失败
    checkpath -d -m 0750 -o snell:snell /var/log/snell
    checkpath -f -m 0640 -o snell:snell /var/log/snell/access.log
    checkpath -f -m 0640 -o snell:snell /var/log/snell/error.log
}
EOF
    chmod 755 -- "$_t"
}

# ---- 启停与健康检查 ----

_snell_wait_secs() { printf '%s' "${APM_SNELL_WAIT:-15}"; }

# 等待: OpenRC 为 running, 找到服务进程, 配置里的每个端口都处于监听
_snell_wait_healthy() {
    local _t _max
    _max=$(_snell_wait_secs)
    _t=0
    while [ "$_t" -le "$_max" ]; do
        core_discover snell
        if [ "$CF_STATE" = running ] && [ -n "$CF_PID" ] && [ -n "$CF_SNELL_LISTEN" ]; then
            # 每个配置的监听项 (地址+端口) 都要在监听, 双栈配置只起来 IPv4 不算健康
            [ -z "$(_snell_listen_missing "$CF_SNELL_LISTEN" "$CF_LISTEN")" ] && return 0
        fi
        [ "$_t" -lt "$_max" ] && sleep 1
        _t=$((_t + 1))
    done
    return 1
}

_snell_wait_stopped() {
    local _t _max
    _max=$(_snell_wait_secs)
    _t=0
    while [ "$_t" -le "$_max" ]; do
        core_discover snell
        # 用服务状态而不是 CF_STATE, 二进制损坏时 CF_STATE 恒为 broken
        if [ "$CF_SERVICE_STATE" = stopped ] && [ -z "$CF_PID" ]; then
            return 0
        fi
        [ "$_t" -lt "$_max" ] && sleep 1
        _t=$((_t + 1))
    done
    return 1
}

_snell_show_failure() {
    apm_err "服务状态: ${CF_SERVICE_STATE:-未知}"
    if [ -n "${CF_LOG_ERR:-}" ] && [ -f "$(env_path "$CF_LOG_ERR")" ]; then
        apm_err "最近日志 ($CF_LOG_ERR, 可能含目标域名):"
        tail -n 10 "$(env_path "$CF_LOG_ERR")" 2>/dev/null | sed 's/^/    /' >&2
    fi
}

# ---- install ----

# 回滚本次安装创建的东西, 按相反顺序, 只处理对应标志位为 1 的步骤
_snell_install_rollback() {
    if [ "${R_STARTED:-0}" = 1 ]; then
        _snell_rc stop >/dev/null 2>&1
    fi
    [ "${R_RCUPDATE:-0}" = 1 ] && _snell_run rc-update del snell default >/dev/null 2>&1
    [ "${R_INIT:-0}" = 1 ] && rm -f -- "$(env_path "$SNELL_INIT")"
    [ "${R_BIN:-0}" = 1 ] && rm -f -- "$(env_path "$SNELL_BIN")" "$(env_path "$SNELL_BIN").new"
    if [ "${R_CONF:-0}" = 1 ]; then
        rm -f -- "$(env_path "$SNELL_CONF")"
        rm -f -- "$(env_path "$SNELL_CONF_DIR")"/.snell-server.conf.cand.* 2>/dev/null
    fi
    [ "${R_LOGDIR:-0}" = 1 ] && rm -rf -- "$(env_path "$SNELL_LOG_DIR")"
    [ "${R_MARK_USER:-0}" = 1 ] && rm -f -- "$(env_path "$SNELL_CONF_DIR")/.apm-created-user"
    [ "${R_MARK_GROUP:-0}" = 1 ] && rm -f -- "$(env_path "$SNELL_CONF_DIR")/.apm-created-group"
    [ "${R_CONFDIR:-0}" = 1 ] && rmdir "$(env_path "$SNELL_CONF_DIR")" 2>/dev/null
    [ "${R_USER:-0}" = 1 ] && _snell_run deluser "$SNELL_USER" >/dev/null 2>&1
    [ "${R_GROUP:-0}" = 1 ] && _snell_run delgroup "$SNELL_GROUP" >/dev/null 2>&1
    rm -f -- "$(core_meta_file snell)"
    return 0
}

_snell_group_exists() { grep -q "^$SNELL_GROUP:" "$(env_path /etc/group)" 2>/dev/null; }
_snell_user_exists() { grep -q "^$SNELL_USER:" "$(env_path /etc/passwd)" 2>/dev/null; }

_snell_install_fail() {
    apm_err "$1"
    _snell_say "正在回滚本次安装"
    _snell_install_rollback
    return 1
}

snell_install() {
    local _release _port _listen _psk _psk_mode _tag _reuse _stdin_psk _a _cmark _gmark _family _mode _dnspref _name _phost _pport
    _release=$SNELL_DEFAULT_RELEASE
    _mode=default
    _dnspref=default
    _name=
    _phost=
    _pport=
    _port=
    _listen=
    _family=
    _psk=
    _psk_mode=generate
    while [ $# -gt 0 ]; do
        case $1 in
            --release) [ $# -ge 2 ] || { apm_err "--release 需要参数"; return 2; }; _release=$2; shift ;;
            --port) [ $# -ge 2 ] || { apm_err "--port 需要参数"; return 2; }; _port=$2; shift ;;
            --listen) [ $# -ge 2 ] || { apm_err "--listen 需要参数"; return 2; }; _listen=$2; shift ;;
            --ip-family) [ $# -ge 2 ] || { apm_err "--ip-family 需要参数 (ipv4 ipv6 dual)"; return 2; }; _family=$2; shift ;;
            --psk-stdin) _psk_mode=stdin ;;
            --mode) [ $# -ge 2 ] || { apm_err "--mode 需要参数 ($SNELL_MODES)"; return 2; }; _mode=$2; shift ;;
            --dns-ip-preference) [ $# -ge 2 ] || { apm_err "--dns-ip-preference 需要参数 ($SNELL_DNS_PREFS)"; return 2; }; _dnspref=$2; shift ;;
            --name) [ $# -ge 2 ] || { apm_err "--name 需要参数"; return 2; }; _name=$2; shift ;;
            --public-host) [ $# -ge 2 ] || { apm_err "--public-host 需要参数"; return 2; }; _phost=$2; shift ;;
            --public-port) [ $# -ge 2 ] || { apm_err "--public-port 需要参数"; return 2; }; _pport=$2; shift ;;
            *) apm_err "未知参数: $1"; return 2 ;;
        esac
        shift
    done
    _tag=$(snell_norm_release "$_release")
    _snell_valid_release "$_tag" || { apm_err "release 格式无效: $_release (示例 v6.0.0rc2)"; return 2; }
    [ -z "$_port" ] || _snell_valid_port "$_port" || { apm_err "端口无效: $_port (需要 1025 到 65535)"; return 2; }
    [ -z "$_listen" ] || [ -z "$_port" ] || { apm_err "--port 与 --listen 不能同时使用"; return 2; }
    [ -z "$_listen" ] || _snell_valid_listen "$_listen" || { apm_err "listen 无效"; return 2; }
    case $_family in
        ''|ipv4|ipv6|dual) ;;
        *) apm_err "--ip-family 取值无效: $_family (ipv4 ipv6 dual)"; return 2 ;;
    esac
    [ -z "$_family" ] || [ -z "$_listen" ] || { apm_err "--ip-family 与 --listen 不能同时使用"; return 2; }
    _snell_valid_mode "$_mode" || { apm_err "--mode 取值无效: $_mode (官方取值: $SNELL_MODES)"; return 2; }
    _snell_valid_dnspref "$_dnspref" || { apm_err "--dns-ip-preference 取值无效: $_dnspref (官方取值: $SNELL_DNS_PREFS)"; return 2; }
    [ -z "$_name" ] || _snell_valid_name "$_name" || { apm_err "--name 无效 (1 到 64 个字符 不含控制字符)"; return 2; }
    if [ -n "$_phost" ] || [ -n "$_pport" ]; then
        if [ -z "$_phost" ] || [ -z "$_pport" ]; then apm_err "--public-host 与 --public-port 必须同时给出"; return 2; fi
        client_host_norm "$_phost" >/dev/null 2>&1 || { apm_err "--public-host 无效"; return 2; }
        is_port "$_pport" || { apm_err "--public-port 无效 (1 到 65535)"; return 2; }
    fi
    _snell_need_root || return 4

    # 已有的部署一律拒绝, 绝不隐式更新或覆盖
    core_discover snell
    if [ "$CF_INSTALLED" != no ] || [ -n "$CF_SERVICE" ]; then
        if [ "$CF_MANAGED" = yes ]; then
            apm_err "Snell 已经由 Alpine Proxy Manager 安装, 如需升级请使用 snell update"
        elif [ "$CF_META_STATE" = invalid ]; then
            apm_err "检测到 Snell 相关文件且 Manager 元数据异常, 归属不明, 拒绝安装"
        else
            apm_err "发现现有 Snell 部署, 当前不会覆盖或接管"
        fi
        return 4
    fi
    for _a in "$SNELL_BIN" "$SNELL_INIT"; do
        if [ -e "$(env_path "$_a")" ] || [ -L "$(env_path "$_a")" ]; then
            apm_err "检测到残留文件 $_a, 为避免覆盖已停止安装"
            return 4
        fi
    done
    if [ -e "$(core_meta_file snell)" ]; then
        apm_err "检测到残留的 Manager 元数据 $(core_meta_file snell), 归属不明, 为避免覆盖已停止安装"
        return 4
    fi
    _snell_lock || return 4
    trap '_snell_cleanup' EXIT

    # 沿用卸载时保留的有效配置, 否则生成新配置
    _reuse=no
    if [ -e "$(env_path "$SNELL_CONF")" ]; then
        snell_validate_config "$(env_path "$SNELL_CONF")" >/dev/null 2>&1 || {
            apm_err "检测到已有配置 $SNELL_CONF 但它无效, 请先处理 (或 snell uninstall --purge 的残留) 后再安装"
            return 4
        }
        _reuse=yes
        _listen=$(sed -n 's/^[[:space:]]*listen[[:space:]]*=[[:space:]]*//p' "$(env_path "$SNELL_CONF")" | head -n 1 | sed 's/[[:space:]]*$//')
        _snell_say "沿用已保留的配置 $SNELL_CONF"
    elif [ -z "$_listen" ]; then
        # 没有明确选择时按本机环境决定: 有可用的全局 IPv6 就双栈, 否则只监听 IPv4
        # 只影响全新安装: 已有部署拒绝安装, 沿用保留配置的重装不走这里, 升级 Manager 不碰 Snell 配置
        if [ -z "$_family" ]; then
            if _snell_ipv6_usable; then
                _family=dual
                _snell_say "检测到本机有全局 IPv6 地址, 默认监听 IPv4 加 IPv6 (双栈), 只需要 IPv4 请加 --ip-family ipv4"
            else
                _family=ipv4
            fi
        fi
        case $_family in
            ipv6|dual) _snell_ipv6_usable || { apm_err "未检测到可用的全局 IPv6 地址 (协议栈被禁用 没有地址 或只有内网的 ULA 地址), 不会生成 IPv6 监听。请先确认容器分配了公网 IPv6, 或使用 --ip-family ipv4"; return 1; } ;;
        esac
        [ -n "$_port" ] || _port=$(_snell_rand_port) || { apm_err "无法选出可用的随机端口"; return 1; }
        case $_family in
            ipv6) _listen="[::]:$_port" ;;
            dual) _listen="0.0.0.0:$_port,[::]:$_port" ;;
            *) _listen="0.0.0.0:$_port" ;;
        esac
    fi
    for _a in $(_snell_ports_of "$_listen"); do
        if _snell_port_in_use "$_a"; then
            apm_err "端口 $_a 已被占用"
            return 1
        fi
    done
    if [ "$_reuse" = no ]; then
        if [ "$_psk_mode" = stdin ]; then
            IFS= read -r _psk || :
            _snell_valid_psk "$_psk" || { apm_err "从标准输入读取的 psk 无效 (12 到 255 个可打印 ASCII 字符 不含空白)"; return 2; }
        else
            _psk=$(_snell_gen_psk) || { apm_err "生成 PSK 失败 (/dev/urandom 不可用?)"; return 1; }
        fi
    fi

    _snell_say "[1/7] 依赖"
    _snell_ensure_deps || return 1
    _snell_say "[2/7] 下载并校验 Snell $_tag"
    _snell_stage_release "$_tag" || return 1

    R_STARTED=0 R_RCUPDATE=0 R_INIT=0 R_BIN=0 R_CONF=0 R_LOGDIR=0 R_MARK_USER=0 R_MARK_GROUP=0 R_CONFDIR=0 R_USER=0 R_GROUP=0
    _cmark=no
    _gmark=no
    _snell_say "[3/7] 用户与目录"
    if _snell_group_exists; then
        [ ! -f "$(env_path "$SNELL_CONF_DIR")/.apm-created-group" ] || _gmark=yes
    else
        _snell_run addgroup -S "$SNELL_GROUP" >/dev/null 2>&1 || { _snell_install_fail "创建用户组 $SNELL_GROUP 失败"; return 1; }
        R_GROUP=1
        _gmark=yes
    fi
    if _snell_user_exists; then
        [ ! -f "$(env_path "$SNELL_CONF_DIR")/.apm-created-user" ] || _cmark=yes
    else
        _snell_run adduser -S -D -H -h /var/empty -s /sbin/nologin -G "$SNELL_GROUP" "$SNELL_USER" >/dev/null 2>&1 || { _snell_install_fail "创建用户 $SNELL_USER 失败"; return 1; }
        R_USER=1
        _cmark=yes
    fi
    if [ ! -d "$(env_path "$SNELL_CONF_DIR")" ]; then
        mkdir -p -- "$(env_path "$SNELL_CONF_DIR")" || { _snell_install_fail "创建 $SNELL_CONF_DIR 失败"; return 1; }
        R_CONFDIR=1
    fi
    chmod 750 -- "$(env_path "$SNELL_CONF_DIR")"
    _snell_chown "root:$SNELL_GROUP" "$(env_path "$SNELL_CONF_DIR")" || { _snell_install_fail "设置 $SNELL_CONF_DIR 属主失败"; return 1; }
    if [ "$_cmark" = yes ] && [ ! -f "$(env_path "$SNELL_CONF_DIR")/.apm-created-user" ]; then
        : > "$(env_path "$SNELL_CONF_DIR")/.apm-created-user" && R_MARK_USER=1
    fi
    if [ "$_gmark" = yes ] && [ ! -f "$(env_path "$SNELL_CONF_DIR")/.apm-created-group" ]; then
        : > "$(env_path "$SNELL_CONF_DIR")/.apm-created-group" && R_MARK_GROUP=1
    fi
    if [ ! -d "$(env_path "$SNELL_LOG_DIR")" ]; then
        mkdir -p -- "$(env_path "$SNELL_LOG_DIR")" || { _snell_install_fail "创建 $SNELL_LOG_DIR 失败"; return 1; }
        R_LOGDIR=1
    fi
    chmod 750 -- "$(env_path "$SNELL_LOG_DIR")"
    _snell_chown "$SNELL_USER:$SNELL_GROUP" "$(env_path "$SNELL_LOG_DIR")" || { _snell_install_fail "设置 $SNELL_LOG_DIR 属主失败"; return 1; }

    _snell_say "[4/7] 配置"
    if [ "$_reuse" = no ]; then
        _a=$(txn_new_candidate "$(env_path "$SNELL_CONF")") || { _snell_install_fail "无法创建候选配置"; return 1; }
        {
            printf '[snell-server]\nlisten = %s\npsk = %s\nmode = %s\ndns-ip-preference = %s\n' "$_listen" "$_psk" "$_mode" "$_dnspref"
        } > "$_a"
        _snell_chown "root:$SNELL_GROUP" "$_a"
        chmod 640 -- "$_a"
        R_CONF=1
        TXN_NEW_MODE=640 txn_commit "$(env_path "$SNELL_CONF")" "$_a" snell_validate_config || { _snell_install_fail "写入配置失败"; return 1; }
    else
        _snell_chown "root:$SNELL_GROUP" "$(env_path "$SNELL_CONF")"
        chmod 640 -- "$(env_path "$SNELL_CONF")"
    fi

    _snell_say "[5/7] 安装二进制与 OpenRC 服务"
    mkdir -p -- "$(dirname "$(env_path "$SNELL_BIN")")"
    R_BIN=1
    { cp -- "$SNELL_NEW_BIN" "$(env_path "$SNELL_BIN").new" && chmod 755 -- "$(env_path "$SNELL_BIN").new" \
        && mv -f -- "$(env_path "$SNELL_BIN").new" "$(env_path "$SNELL_BIN")"; } || { _snell_install_fail "安装 $SNELL_BIN 失败"; return 1; }
    R_INIT=1
    _snell_write_init || { _snell_install_fail "写入 $SNELL_INIT 失败"; return 1; }
    R_RCUPDATE=1
    _snell_run rc-update add snell default >/dev/null 2>&1 || { _snell_install_fail "rc-update add snell default 失败"; return 1; }

    _snell_say "[6/7] 启动并验证"
    R_STARTED=1
    if ! _snell_rc start >/dev/null 2>&1; then
        core_discover snell
        _snell_show_failure
        _snell_install_fail "rc-service snell start 失败"
        return 1
    fi
    if ! _snell_wait_healthy; then
        _snell_show_failure
        _snell_install_fail "Snell 没有在 $(_snell_wait_secs) 秒内进入健康状态 (运行中, 有服务进程, 端口监听)"
        return 1
    fi

    _snell_say "[7/7] 写入 Manager 元数据"
    SNELL_NAME=$_name _snell_write_meta "$_tag" "$SNELL_NEW_REPORTED" "$_cmark" "$_gmark" || { _snell_install_fail "写入元数据失败"; return 1; }

    core_discover snell
    _snell_say ""
    _snell_say "Snell 安装完成并已验证"
    _snell_say "  release：$_tag (二进制自报 $SNELL_NEW_REPORTED)"
    _snell_say "  监听：$_listen (容器或系统内端口, NAT 公网映射需自行配置)"
    case $_listen in
        *\[*) _snell_say "  IPv6：只表示本机已监听 IPv6, 公网 IPv6 能否到达取决于路由 防火墙与上游网络, 需要自行从外部验证" ;;
    esac
    _snell_say "  配置：$SNELL_CONF"
    _a=$(env_path "$SNELL_CONF")
    _snell_say "  mode：$(snell_effective_mode "$_a" | cut -d' ' -f1) (客户端的 mode 必须与服务端一致)"
    _snell_say "  DNS 地址族偏好：$(snell_effective_dnspref "$_a" | cut -d' ' -f1) (只影响服务器访问目标时的地址选择 与监听地址无关)"
    [ "$(snell_effective_mode "$_a" | cut -d' ' -f1)" != unsafe-raw ] || _snell_say "  警告：unsafe-raw 不加密不整形 只应在已有安全隧道内使用"
    if [ "$_reuse" = no ] && [ "$_psk_mode" = generate ]; then
        _snell_say "  PSK：$_psk"
        _snell_say "  这是自动生成的 PSK, 只在此处显示一次, 之后需要时可用 export 的 secret 操作显式查看, 请自行保存"
    elif [ "$_reuse" = yes ]; then
        _snell_say "  PSK：沿用已保留的配置, 不显示"
    else
        _snell_say "  PSK：已使用你提供的值"
    fi
    _snell_say "  查看状态：proxy-manager snell status"
    trap - EXIT
    _snell_cleanup
    [ -z "$_phost" ] || snell_endpoint set "$_phost" "$_pport" >/dev/null || apm_warn "保存客户端连接地址失败, 可稍后执行 snell endpoint set"
    # 只有 PSK 是本次生成并已显示的才在安装结果里给出客户端配置, 用户自带的 PSK 不再回显
    if [ "$_reuse" = no ] && [ "$_psk_mode" = generate ]; then
        _snell_say ""
        _snell_say "客户端配置 (含 PSK, 请自行保存)"
        snell_export surge || :
        snell_export url || :
    else
        _snell_say "  客户端配置：proxy-manager snell export surge 与 snell export url"
    fi
}

# ---- start stop restart ----

snell_start() {
    _snell_need_root || return 4
    _snell_lock || return 4
    trap '_snell_cleanup' EXIT
    _snell_require_managed no || return 4
    if [ "$CF_STATE" = running ]; then
        _snell_say "Snell 已经在运行"
        return 0
    fi
    if ! _snell_rc start >/dev/null 2>&1; then
        core_discover snell
        _snell_show_failure
        apm_err "rc-service snell start 失败"
        return 1
    fi
    _snell_wait_healthy || { _snell_show_failure; apm_err "Snell 没有进入健康状态"; return 1; }
    _snell_stls_hook || apm_warn "ShadowTLS 前置层没有进入监听状态, 见 snell shadowtls status"
    _snell_say "Snell 已启动并验证"
}

snell_stop() {
    _snell_need_root || return 4
    _snell_lock || return 4
    trap '_snell_cleanup' EXIT
    _snell_require_managed yes || return 4
    if [ "$CF_STATE" = stopped ]; then
        _snell_say "Snell 已经停止"
        return 0
    fi
    _snell_rc stop >/dev/null 2>&1 || { apm_err "rc-service snell stop 失败"; return 1; }
    _snell_wait_stopped || { apm_err "Snell 没有停止"; return 1; }
    _snell_say "Snell 已停止"
}

snell_restart() {
    _snell_need_root || return 4
    _snell_lock || return 4
    trap '_snell_cleanup' EXIT
    _snell_require_managed no || return 4
    if ! _snell_rc restart >/dev/null 2>&1; then
        core_discover snell
        _snell_show_failure
        apm_err "rc-service snell restart 失败"
        return 1
    fi
    _snell_wait_healthy || { _snell_show_failure; apm_err "Snell 重启后没有进入健康状态"; return 1; }
    _snell_stls_hook || apm_warn "ShadowTLS 前置层没有进入监听状态, 见 snell shadowtls status"
    _snell_say "Snell 已重启并验证"
}

# ---- config ----

snell_config_show() {
    core_discover snell
    if [ "$CF_INSTALLED" = no ]; then
        apm_err "未检测到 Snell"
        return 1
    fi
    printf 'Snell 配置 (PSK 已脱敏)\n'
    if [ -z "$CF_CONFIG" ]; then
        printf '  配置：未找到\n'
        return 0
    fi
    printf '  路径：%s\n' "$CF_CONFIG"
    [ -z "$CF_CONFIG_PERM" ] || printf '  权限：%s\n' "$CF_CONFIG_PERM"
    if [ "$CF_CONFIG_READABLE" != yes ]; then
        printf '  无法读取配置\n'
        return 0
    fi
    printf '  listen：%s\n' "${CF_SNELL_LISTEN:--}"
    printf '  mode：%s\n' "${CF_SNELL_MODE:--}"
    case $CF_PSK in
        configured) printf '  psk：已配置\n' ;;
        *) printf '  psk：未配置\n' ;;
    esac
    printf '  管理状态：%s\n' "$(core_managed_label)"
}

# 重启并验证, 用作 txn_commit 的 reload
_snell_reload_verify() {
    _snell_rc restart >/dev/null 2>&1 || return 1
    _snell_wait_healthy || return 1
    _snell_stls_hook
}

# ShadowTLS 前置层启用时, Snell 重启后确认前置层也在运行 (OpenRC 对依赖服务的联动重启行为不依赖假设)
_snell_stls_hook() {
    command -v stls_ensure_running >/dev/null 2>&1 || return 0
    stls_ensure_running
}

# 实例名称保存在 Manager 元数据里 (不是 Snell 配置键), 只用于客户端导出的标签, 不重启
_snell_set_name() { # NAME
    local _f _c
    _f=$(core_meta_file snell)
    _c=$(txn_new_candidate "$_f") || return 1
    awk -v n="$1" 'BEGIN { d = 0 } /^instance_name=/ { print "instance_name=" n; d = 1; next } { print } END { if (!d) print "instance_name=" n }' "$_f" > "$_c" || { rm -f -- "$_c"; return 1; }
    txn_commit "$_f" "$_c" kv_check_syntax
}

# snell config set KEY [VALUE|--stdin|--generate]   snell config set --unset dns
# 键 listen port family mode psk dns-ip-preference dns name  (其余官方合法键只读取与保留 不提供修改入口)
snell_config_set() {
    local _key _val _cur _cand _was _newports _p _old _rc _del
    _del=0
    if [ "${1:-}" = --unset ]; then _del=1; shift; fi
    _key=${1:-}
    shift
    [ -n "$_key" ] || { apm_err "用法: snell config set listen|port|family|mode|psk|dns-ip-preference|dns|name 值"; return 2; }
    case $_key in listen|port|family|mode|psk|dns-ip-preference|dns|name) ;; *) apm_err "不支持的键: $_key (支持 listen port family mode psk dns-ip-preference dns name)"; return 2 ;; esac
    if [ "$_del" = 1 ]; then
        [ "$_key" = dns ] || { apm_err "--unset 只支持 dns"; return 2; }
        set -- unset
    fi
    _val=
    GENERATED_PSK=
    if [ "$_key" = psk ]; then
        case ${1:-} in
            --stdin) IFS= read -r _val || : ;;
            --generate) _val=$(_snell_gen_psk) || { apm_err "生成 PSK 失败"; return 1; }; GENERATED_PSK=$_val ;;
            *) apm_err "psk 不接受命令行明文参数, 请使用 --stdin 或 --generate"; return 2 ;;
        esac
        _snell_valid_psk "$_val" || { apm_err "psk 无效 (12 到 255 个可打印 ASCII 字符 不含空白)"; return 2; }
    else
        _val=${1:-}
        [ -n "$_val" ] || { apm_err "缺少值"; return 2; }
        case $_key in
            listen) _snell_valid_listen "$_val" || { apm_err "listen 无效"; return 2; } ;;
            port) _snell_valid_port "$_val" || { apm_err "端口无效: $_val (需要 1025 到 65535)"; return 2; } ;;
            family) case $_val in ipv4|ipv6|dual) ;; *) apm_err "family 取值无效: $_val (ipv4 ipv6 dual)"; return 2 ;; esac ;;
            mode) _snell_valid_mode "$_val" || { apm_err "mode 取值无效: $_val (官方取值: $SNELL_MODES)"; return 2; } ;;
            dns-ip-preference) _snell_valid_dnspref "$_val" || { apm_err "dns-ip-preference 取值无效: $_val (官方取值: $SNELL_DNS_PREFS)"; return 2; } ;;
            dns) [ "$_del" = 1 ] || _snell_valid_dns "$_val" || { apm_err "dns 无效: 需要逗号分隔的 IPv4 或 IPv6 地址, 不带端口"; return 2; } ;;
            name) _snell_valid_name "$_val" || { apm_err "name 无效 (1 到 64 个字符 不含控制字符)"; return 2; } ;;
        esac
    fi
    _snell_need_root || return 4
    _snell_lock || return 4
    trap '_snell_cleanup' EXIT
    _snell_require_managed no || return 4
    if command -v stls_enabled >/dev/null 2>&1 && stls_enabled; then
        case $_key in
            listen|port|family)
                apm_err "ShadowTLS 已启用: Snell 只监听内部回环端口, 公网入口属于 ShadowTLS 前置层"
                apm_err "请使用 snell shadowtls set port|family 修改入口 (Snell 的内部监听不对外暴露 也不应手工改成公网地址)"
                return 4
                ;;
        esac
    fi
    if [ "$_key" = name ]; then
        _snell_set_name "$_val" || { apm_err "保存实例名称失败"; return 1; }
        _snell_say "实例名称已更新为 $_val (只影响客户端导出的标签, Snell 没有重启)"
        return 0
    fi
    [ "$CF_CONFIG_READABLE" = yes ] || { apm_err "无法读取当前配置"; return 1; }
    _cur=$(env_path "$CF_CONFIG")
    # 当前配置本身不符合规范时 (例如历史遗留的非法取值或手工修改) 在它上面做任何修改都会被校验器拒绝 先指出并给出修复入口
    if ! snell_validate_config "$_cur" >/dev/null 2>&1; then
        apm_err "当前配置与校验规则不兼容 (下面列出具体问题), 在它上面修改会被拒绝 当前配置没有改动"
        snell_compat_check >&2
        apm_err "请先执行 proxy-manager snell compat-migrate 重新选择合法值 它会先备份原配置"
        return 1
    fi
    _old=$CF_SNELL_LISTEN
    # port 与 family 都是对 listen 的结构化修改: 在现有监听上算出新的 listen, 之后与 listen 走同一条事务路径
    case $_key in
        port)
            _val=$(_snell_listen_with_port "$_old" "$_val")
            _snell_valid_listen "$_val" || { apm_err "按新端口生成的 listen 无效: $_val, 当前配置未改动"; return 1; }
            _key=listen
            ;;
        family)
            _p=$(_snell_ports_of "$_old" | tr ' ' '\n' | sort -un | tr '\n' ' ' | sed 's/ $//')
            case $_p in
                ''|*' '*) apm_err "当前 listen 含有多个端口 (${_p:-无}), 无法按 family 自动生成, 请直接用 listen 明确指定"; return 1 ;;
            esac
            case $_val in
                ipv6|dual) _snell_ipv6_usable || { apm_err "未检测到可用的全局 IPv6 地址 (协议栈被禁用或没有全局地址), 当前配置未改动"; return 1; } ;;
            esac
            case $_val in
                ipv4) _val="0.0.0.0:$_p" ;;
                ipv6) _val="[::]:$_p" ;;
                dual) _val="0.0.0.0:$_p,[::]:$_p" ;;
            esac
            _key=listen
            ;;
    esac
    if [ "$_key" = listen ]; then
        for _p in $(_snell_ports_of "$_val"); do
            case " $(_snell_ports_of "$_old") " in *" $_p "*) continue ;; esac
            if _snell_port_in_use "$_p"; then
                apm_err "端口 $_p 已被占用"
                return 1
            fi
        done
    fi
    _cand=$(txn_new_candidate "$_cur") || return 1
    # dns-ip-preference 的别名 ipv-preference 若已存在, 同步改成同一个值 (两者取值不同会被校验器拒绝) 不新增别名
    V=$_val D=$_del awk -v k="$_key" '
        BEGIN { done = 0; alias = (k == "dns-ip-preference") ? "ipv-preference" : "" }
        $0 ~ "^[[:space:]]*" k "[[:space:]]*=" { if (ENVIRON["D"] != "1") print k " = " ENVIRON["V"]; done = 1; next }
        alias != "" && $0 ~ "^[[:space:]]*" alias "[[:space:]]*=" { print alias " = " ENVIRON["V"]; next }
        { print }
        END { if (!done && ENVIRON["D"] != "1") print k " = " ENVIRON["V"] }' "$_cur" > "$_cand" || { rm -f -- "$_cand"; return 1; }
    _snell_chown "root:$SNELL_GROUP" "$_cand"
    chmod 640 -- "$_cand"
    _was=$CF_STATE
    APM_BACKUP_KEEP=${APM_BACKUP_KEEP:-2}
    export APM_BACKUP_KEEP
    if [ "$_was" = running ]; then
        txn_commit "$_cur" "$_cand" snell_validate_config _snell_reload_verify
    else
        txn_commit "$_cur" "$_cand" snell_validate_config
    fi
    _rc=$?
    case $_rc in
        0) ;;
        12)
            apm_err "新配置下 Snell 没有进入健康状态, 已恢复旧配置"
            _snell_say "正在用旧配置重新启动"
            if _snell_reload_verify; then
                _snell_say "已恢复旧配置并验证 Snell 正常运行"
            else
                _snell_show_failure
                apm_err "恢复旧配置后 Snell 仍不健康, 请查看日志"
            fi
            return 1
            ;;
        10) apm_err "新配置校验失败, 当前配置未改动"; return 1 ;;
        *) apm_err "配置更新失败 (代码 $_rc)"; return 1 ;;
    esac
    if [ "$_del" = 1 ]; then
        _snell_say "$_key 已移除 (回到官方默认)"
    elif [ "$_key" = psk ]; then
        _snell_say "psk 已更新"
        if [ -n "$GENERATED_PSK" ]; then
            _snell_say "  新 PSK：$GENERATED_PSK"
            _snell_say "  这是自动生成的 PSK, 只在此处显示一次, 之后需要时可用 export 的 secret 操作显式查看, 请自行保存"
        fi
    else
        _snell_say "$_key 已更新为 $_val"
        case $_key in mode) _snell_say "客户端的 mode 必须同步改为 $_val"; [ "$_val" != unsafe-raw ] || _snell_say "警告：unsafe-raw 不加密不整形 只应在已有安全隧道内使用" ;; esac
        case $_val in
            *\[*) _snell_say "IPv6 监听只表示本机已监听, 公网 IPv6 能否到达取决于路由 防火墙与上游网络" ;;
        esac
    fi
    if [ "$_was" = running ]; then
        _snell_say "Snell 已重启并验证"
    else
        _snell_say "Snell 当前未运行, 配置已写入, 下次启动生效"
    fi
}

# ---- update ----

# Core 更新前的兼容性闸门 兼容直接通过 可修复且在交互终端则迁移 否则中止 当前版本与配置不变
_snell_compat_gate() { # FROM TO
    local _rc
    compat_run check core "$1" "$2" snell
    _rc=$?
    [ "$_rc" != 0 ] || return 0
    if [ "$_rc" = 10 ] && [ -t 0 ] && [ -t 1 ]; then
        compat_run migrate core "$1" "$2" snell || { apm_err "配置迁移没有完成 更新已中止"; return 1; }
        return 0
    fi
    apm_err "更新已中止 当前版本与配置保持不变 请执行 proxy-manager snell compat-migrate 修复后重新更新"
    return 1
}

snell_update() {
    local _release _tag _force _cur_exact _was _bin _old _rc _new_reported _st
    _release=$SNELL_DEFAULT_RELEASE
    _force=0
    while [ $# -gt 0 ]; do
        case $1 in
            --force) _force=1 ;;
            v*) _release=$1 ;;
            *) apm_err "未知参数: $1"; return 2 ;;
        esac
        shift
    done
    _tag=$(snell_norm_release "$_release")
    _snell_valid_release "$_tag" || { apm_err "release 格式无效: $_release (示例 v6.0.0rc2)"; return 2; }
    _snell_need_root || return 4
    _snell_lock || return 4
    trap '_snell_cleanup' EXIT
    _snell_require_managed yes || return 4
    _cur_exact=$CF_VERSION_EXACT
    # Core 更新的兼容性入口 只有存在适用于这次 release 变化的规则时才检查 (lib/compat.sh 现在没有这类规则 没有实际需求不预先添加)
    if command -v compat_has_rules >/dev/null 2>&1 && compat_has_rules core "$_cur_exact" "$_tag" snell; then
        _snell_compat_gate "$_cur_exact" "$_tag" || return 1
    fi
    _snell_say "当前 release：$_cur_exact (二进制自报 ${CF_VERSION_REPORTED:-未知})"
    _snell_say "目标 release：$_tag"
    if [ "$_cur_exact" = "$_tag" ] && [ "$_force" = 0 ] && [ "$CF_STATE" != broken ]; then
        _snell_say "已经是目标版本, 无需更新 (--force 可强制重装二进制)"
        return 0
    fi
    _was=$CF_STATE
    _snell_ensure_deps || return 1
    _snell_stage_release "$_tag" || { apm_err "更新已中止, 现有版本未改动"; return 1; }
    _new_reported=$SNELL_NEW_REPORTED
    _bin=$(env_path "$SNELL_BIN")
    _old=$_bin.old
    # 新旧二进制逐字节相同 (例如官方 v6.0.0 与 v6.0.0rc2 是同一个二进制) 只更新元数据里记录的标签 不停服务 不替换 不重启
    if [ "$_force" = 0 ] && [ "$CF_STATE" != broken ] && [ -f "$_bin" ] \
        && [ "$(sha256sum "$SNELL_NEW_BIN" | awk '{ print $1 }')" = "$(sha256sum "$_bin" | awk '{ print $1 }')" ]; then
        _snell_update_meta "$_tag" "$_new_reported" || { apm_err "更新元数据失败"; return 1; }
        _snell_say "新旧二进制完全相同 (sha256 一致) 只更新了记录的 release: $_cur_exact -> $_tag 没有停止或重启 Snell"
        return 0
    fi

    cp -p -- "$_bin" "$_old" || { apm_err "备份旧二进制失败, 更新已中止"; return 1; }
    if [ "$_was" = running ]; then
        if ! _snell_rc stop >/dev/null 2>&1 || ! _snell_wait_stopped; then
            rm -f -- "$_old"
            apm_err "停止 Snell 失败, 更新已中止, 现有版本未改动"
            _snell_rc start >/dev/null 2>&1
            return 1
        fi
    fi
    if ! { cp -- "$SNELL_NEW_BIN" "$_bin.new" && chmod 755 -- "$_bin.new" && mv -f -- "$_bin.new" "$_bin"; }; then
        apm_err "替换二进制失败, 恢复旧版本"
        rm -f -- "$_bin.new"
        mv -f -- "$_old" "$_bin"
        [ "$_was" != running ] || { _snell_rc start >/dev/null 2>&1; _snell_wait_healthy; }
        return 1
    fi
    _rc=0
    if [ "$_was" = running ]; then
        _snell_rc start >/dev/null 2>&1 || _rc=1
        [ "$_rc" = 0 ] && { _snell_wait_healthy || _rc=1; }
    else
        # 之前没在运行就不启动, 只确认新二进制能给出版本
        _st=$(_core_timeout "$_bin" -v 2>&1 | sed -n 's/.*snell-server \(v[0-9][0-9A-Za-z.]*\).*/\1/p' | head -n 1)
        [ -n "$_st" ] || _rc=1
    fi
    if [ "$_rc" = 0 ] && _snell_update_meta "$_tag" "$_new_reported"; then
        rm -f -- "$_old"
        _snell_say "更新完成并已验证: $_cur_exact -> $_tag (二进制自报 $_new_reported)"
        return 0
    fi
    apm_err "新版本验证失败, 回滚到旧版本"
    core_discover snell
    _snell_show_failure
    _snell_rc stop >/dev/null 2>&1
    if mv -f -- "$_old" "$_bin"; then
        if [ "$_was" = running ]; then
            if _snell_rc start >/dev/null 2>&1 && _snell_wait_healthy; then
                _snell_say "已回滚并恢复运行: $_cur_exact"
            else
                apm_err "回滚后仍无法启动, 请查看日志"
            fi
        else
            _snell_say "已回滚到旧二进制 (更新前未在运行)"
        fi
    else
        apm_err "恢复旧二进制失败, 备份保留在 $_old"
    fi
    return 1
}

# ---- uninstall ----

snell_uninstall() {
    local _purge _cu _cg _bk _f
    _purge=0
    while [ $# -gt 0 ]; do
        case $1 in
            --purge) _purge=1 ;;
            *) apm_err "未知参数: $1"; return 2 ;;
        esac
        shift
    done
    _snell_need_root || return 4
    _snell_lock || return 4
    trap '_snell_cleanup' EXIT
    core_discover snell
    if [ "$CF_INSTALLED" = no ] && [ "$CF_META_STATE" = none ] && [ -z "$CF_SERVICE" ]; then
        _snell_say "Snell 未安装, 无需卸载"
        return 0
    fi
    if [ "$CF_INSTALLED" = no ] && [ "$CF_META_STATE" = valid ] && [ "$(kv_get "$(core_meta_file snell)" managed)" = true ]; then
        _snell_say "二进制已不存在, 清理 Manager 记录的残留"
    else
        _snell_require_managed yes || return 4
    fi
    _cu=$(kv_get "$(core_meta_file snell)" created_user)
    _cg=$(kv_get "$(core_meta_file snell)" created_group)
    # 启用了 ShadowTLS 时先禁用 (恢复 Snell 原监听), 否则保留下来的配置会停留在内部回环监听
    if command -v stls_enabled >/dev/null 2>&1 && stls_enabled; then
        _snell_say "先禁用 ShadowTLS"
        _stls_disable_locked || { apm_err "禁用 ShadowTLS 失败, 卸载已中止, 没有删除任何文件"; return 1; }
    fi

    if [ "$CF_STATE" = running ] || [ "$CF_STATE" = crashed ] || [ "$CF_SERVICE_STATE" = started ] || [ -n "$CF_PID" ]; then
        _snell_rc stop >/dev/null 2>&1 || { apm_err "停止 Snell 失败, 卸载已中止, 没有删除任何文件"; return 1; }
        _snell_wait_stopped || { apm_err "Snell 没有停止, 卸载已中止, 没有删除任何文件"; return 1; }
    fi
    _snell_run rc-update del snell default >/dev/null 2>&1
    # 只删除带有 apm-managed 标记的服务脚本
    if [ -f "$(env_path "$SNELL_INIT")" ]; then
        if grep -q "^$SNELL_INIT_MARK" "$(env_path "$SNELL_INIT")"; then
            rm -f -- "$(env_path "$SNELL_INIT")"
        else
            apm_warn "$SNELL_INIT 没有 Manager 标记, 已保留"
        fi
    fi
    rm -f -- "$(env_path "$SNELL_BIN")" "$(env_path "$SNELL_BIN").old" "$(env_path "$SNELL_BIN").new"
    command -v snn_on_uninstall >/dev/null 2>&1 && snn_on_uninstall "$_purge"
    command -v stls_on_snell_uninstall >/dev/null 2>&1 && stls_on_snell_uninstall "$_purge"

    if [ "$_purge" = 1 ]; then
        rm -rf -- "$(env_path "$SNELL_CONF_DIR")" "$(env_path "$SNELL_LOG_DIR")"
        rm -f -- "$(state_etc)/snell-endpoint.conf"
        _bk=$(state_backup_dir)
        for _f in "$_bk"/snell-server.conf.bak.*; do
            [ -e "$_f" ] && rm -f -- "$_f"
        done
        if [ "$_cu" = yes ] && _snell_user_exists; then
            _snell_run deluser "$SNELL_USER" >/dev/null 2>&1 || apm_warn "删除用户 $SNELL_USER 失败, 已保留"
        fi
        # Alpine 的 deluser 会顺带删除同名的空用户组, 所以先确认用户组还在
        if [ "$_cg" = yes ] && _snell_group_exists; then
            _snell_run delgroup "$SNELL_GROUP" >/dev/null 2>&1 || apm_warn "删除用户组 $SNELL_GROUP 失败, 已保留"
        fi
    fi
    # 元数据的备份在元数据删除后没有意义, 两种卸载都清理
    for _f in "$(state_backup_dir)"/snell.meta.bak.*; do
        [ -e "$_f" ] && rm -f -- "$_f"
    done
    # 元数据最后删除, 前面失败时仍可证明归属
    rm -f -- "$(core_meta_file snell)"
    _snell_say "Snell 已卸载"
    if [ "$_purge" = 1 ]; then
        _snell_say "已删除: 服务, 二进制, 配置, 日志, 配置备份, 元数据 (以及由 Manager 创建的用户与用户组)"
    else
        _snell_say "已保留: 配置 $SNELL_CONF, 日志 $SNELL_LOG_DIR, 用户 $SNELL_USER (重新安装会沿用配置, snell uninstall --purge 才会删除)"
    fi
    _snell_say "未移除依赖包 ($SNELL_DEPS), 它们可能被其他程序使用"
}

# ---- CLI ----

snell_cli() {
    local _sub
    _sub=${1:-status}
    [ $# -eq 0 ] || shift
    case $_sub in
        status) report_snell_status ;;
        info) report_snell_info ;;
        log) report_snell_log "${1:-20}" ;;
        install) snell_install "$@" ;;
        start) snell_start ;;
        stop) snell_stop ;;
        restart) snell_restart ;;
        update) snell_update "$@" ;;
        endpoint) snell_endpoint "$@" ;;
        export) snell_export "$@" ;;
        uninstall) snell_uninstall "$@" ;;
        egress) snell_egress_cli "$@" ;;
        access) snell_access_cli "$@" ;;
        net-prepare) snn_prepare ;;
        shadowtls) snell_shadowtls_cli "$@" ;;
        compat-check) snell_compat_check ;;
        compat-migrate)
            if command -v snell_compat_migrate >/dev/null 2>&1; then snell_compat_migrate "$@"; else apm_err "compat-migrate 需要交互界面模块"; return 1; fi
            ;;
        config)
            case ${1:-show} in
                show) snell_config_show ;;
                set) shift; snell_config_set "$@" ;;
                *) apm_err "用法: snell config [show|set 键 值]"; return 2 ;;
            esac
            ;;
        reload|adopt|migrate)
            apm_err "Snell $_sub 尚未实现"
            return 3
            ;;
        *) apm_err "未知的 snell 子命令: $_sub"; return 2 ;;
    esac
}
