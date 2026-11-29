# shellcheck shell=sh
# Snell 可选前置层 ShadowTLS
#
# 定位 Snell Core 的可选功能, 不是第四个 Core, 也不改变 Snell 的 Core 定位
#   默认不安装 不启用 未启用时没有任何额外进程 文件 与内存
#   启用后 公网入口是 ShadowTLS, Snell 改为只监听 127.0.0.1 的内部端口 内部端口不会暴露到公网
#
#   客户端 --TLS 外观--> ShadowTLS 监听 (公网入口) --明文--> Snell 127.0.0.1:内部端口
#
# 进程与服务
#   独立 OpenRC 服务 snell-shadowtls, 依赖 net 与 snell, 由 supervise-daemon 监督, 与 Snell 是两个进程
#   不加入 Snell 的进程树 不使用 graftcp 追踪
# 密码
#   通过受保护的 JSON 配置文件传给 shadow-tls (shadow-tls config -c FILE), 进程命令行与环境变量里没有密码
#   事实来源是 /etc/alpine-proxy-manager/snell-shadowtls.conf (0600), JSON 由它生成 (root:snell 0640)
# 二进制
#   上游 ihciah/shadow-tls v0.2.25 官方 Release 的 musl 静态构建 (没有上游校验值 没有签名)
#   SHA256 是本项目于 2026-11-29 从上游 Release 下载后自行计算的固定值 它只能证明与当时下载的文件一致 不是上游签名 也不能证明发行来源真实性
#   下载地址是上游 GitHub Release 本身 不经过第三方镜像
# 协议 只支持 ShadowTLS v3 (严格模式默认开启 要求握手服务器支持 TLS 1.3)
#
# 测试接缝 APM_STLS_URL 覆盖下载地址 APM_STLS_SHA256 覆盖固定的校验和 APM_STLS_WAIT 覆盖等待秒数
#
# 退出码 0 成功 1 失败 2 用法错误 4 被拒绝

STLS_VER="v0.2.25"
STLS_URL_BASE="https://github.com/ihciah/shadow-tls/releases/download/$STLS_VER"
STLS_SHA256_X86_64="a173f5f2d57f45211b68e10ceeddc15b1791077b914fa89747bc705fddc71532"
STLS_SHA256_AARCH64="3295476b37f549a68906519d3eaecb74bf3b6eaf9094cebb16ee84f0151373c6"
STLS_BIN="/usr/local/lib/alpine-proxy-manager/ext/shadow-tls"
STLS_SVC="snell-shadowtls"
STLS_INIT="/etc/init.d/snell-shadowtls"
STLS_INIT_MARK="# apm-managed: snell-shadowtls"
STLS_JSON="/etc/snell/shadow-tls.json"
STLS_LOG="/var/log/snell/shadow-tls.log"

_stls_file() { printf '%s/snell-shadowtls.conf' "$(state_etc)"; }
_stls_rc() { _snell_run rc-service "$STLS_SVC" "$1"; }
_stls_wait_secs() { printf '%s' "${APM_STLS_WAIT:-15}"; }

# 是否已启用 (状态文件存在且 enabled=true)
stls_enabled() {
    local _f
    _f=$(_stls_file)
    [ -f "$_f" ] && [ "$(kv_get "$_f" enabled)" = true ]
}

_stls_get() { kv_get "$(_stls_file)" "$1"; }

# ---- 校验 ----

# 握手服务器主机名或 IPv4: 小写字母数字 连字符 点
_stls_valid_host() {
    printf '%s' "$1" | grep -Eq '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$' && [ ${#1} -le 253 ]
}

# 密码 12 到 64 位 字母数字 _ - : 必须能安全进入 JSON Surge 单行与 URL 不需要转义
_stls_valid_pw() { printf '%s' "$1" | grep -Eq '^[A-Za-z0-9_-]{12,64}$'; }

_stls_gen_pw() {
    local _p
    _p=$(tr -dc 'A-Za-z0-9' < /dev/urandom 2>/dev/null | head -c 32)
    [ "${#_p}" -eq 32 ] || return 1
    printf '%s' "$_p"
}

# 状态文件校验器, 供 txn_commit 使用
stls_check_state() { # FILE
    local _f _v
    _f=$1
    kv_check_syntax "$_f" || return 1
    _v=$(kv_get "$_f" enabled)
    case $_v in true|false) ;; *) apm_err "enabled 必须是 true 或 false"; return 1 ;; esac
    _v=$(kv_get "$_f" listen_family)
    case $_v in ipv4|dual) ;; *) apm_err "listen_family 必须是 ipv4 或 dual"; return 1 ;; esac
    _snell_valid_port "$(kv_get "$_f" listen_port)" || { apm_err "listen_port 无效 (1025 到 65535)"; return 1; }
    _snell_valid_port "$(kv_get "$_f" backend_port)" || { apm_err "backend_port 无效 (1025 到 65535)"; return 1; }
    [ "$(kv_get "$_f" listen_port)" != "$(kv_get "$_f" backend_port)" ] || { apm_err "公网入口端口与内部端口不能相同"; return 1; }
    _stls_valid_host "$(kv_get "$_f" handshake_host)" || { apm_err "handshake_host 无效"; return 1; }
    is_port "$(kv_get "$_f" handshake_port)" || { apm_err "handshake_port 无效"; return 1; }
    _stls_valid_pw "$(kv_get "$_f" password)" || { apm_err "password 无效 (12 到 64 位字母数字 _ -)"; return 1; }
    [ "$(kv_get "$_f" version)" = 3 ] || { apm_err "只支持 ShadowTLS v3"; return 1; }
    case $(kv_get "$_f" strict) in true|false) ;; *) apm_err "strict 必须是 true 或 false"; return 1 ;; esac
    _snell_valid_listen "$(kv_get "$_f" saved_listen)" || { apm_err "saved_listen 无效"; return 1; }
}

# ---- 生成 ----

_stls_front_listen() { # family port
    case $1 in
        ipv4) printf '0.0.0.0:%s' "$2" ;;
        dual) printf '[::]:%s' "$2" ;;
    esac
}

_stls_threads() {
    local _n
    _n=$(grep -c '^processor' "$(env_path /proc/cpuinfo)" 2>/dev/null)
    case $_n in ''|*[!0-9]*|0) _n=1 ;; esac
    [ "$_n" -le 2 ] || _n=2
    printf '%s' "$_n"
}

# 由状态文件生成 JSON, 结构来自 shadow-tls v0.2.25 src/main.rs 与 src/server.rs 的 serde 定义, 并已用官方二进制实测启动
# 注意 tls_addr 是对象 不是字符串
stls_gen_json() { # STATE_FILE
    local _f
    _f=$1
    printf '{"v3":true,"strict":%s,"threads":%s,"server":{"listen":"%s","server_addr":"127.0.0.1:%s","tls_addr":{"dispatch":{},"fallback":"%s:%s","wildcard_sni":"off"},"password":"%s"}}\n' \
        "$(kv_get "$_f" strict)" "$(_stls_threads)" \
        "$(_stls_front_listen "$(kv_get "$_f" listen_family)" "$(kv_get "$_f" listen_port)")" \
        "$(kv_get "$_f" backend_port)" "$(kv_get "$_f" handshake_host)" "$(kv_get "$_f" handshake_port)" "$(kv_get "$_f" password)"
}

_stls_write_init() {
    local _t
    _t=$(env_path "$STLS_INIT")
    mkdir -p -- "$(dirname "$_t")" || return 1
    cat > "$_t" <<'EOF'
#!/sbin/openrc-run
# apm-managed: snell-shadowtls
# 由 Alpine Proxy Manager 生成, 请使用 proxy-manager snell shadowtls 管理, 手工修改可能被覆盖

name="snell-shadowtls"
description="ShadowTLS front for Snell (managed by Alpine Proxy Manager)"
command="/usr/local/lib/alpine-proxy-manager/ext/shadow-tls"
command_args="config -c /etc/snell/shadow-tls.json"
command_user="snell:snell"
supervisor="supervise-daemon"
respawn_delay=5
respawn_max=5
respawn_period=60
pidfile="/run/${RC_SVCNAME}.pid"
output_log="/var/log/snell/shadow-tls.log"
error_log="/var/log/snell/shadow-tls.log"
required_files="/etc/snell/shadow-tls.json"
# 容器里 io_uring 常因 memlock 限制失败 (上游文档), 统一使用 epoll
export MONOIO_FORCE_LEGACY_DRIVER=1
# 只记录警告与错误 默认 INFO 会逐连接记录
export RUST_LOG=warn

depend() {
    need net snell
    after firewall
}

start_pre() {
    checkpath -d -m 0750 -o snell:snell /var/log/snell
    checkpath -f -m 0640 -o snell:snell /var/log/snell/shadow-tls.log
}
EOF
    chmod 755 -- "$_t"
}

# ---- 二进制 ----

_stls_asset() { # -> 资产名 与 校验和 (空格分隔)
    case ${APM_ARCH:-$(uname -m)} in
        x86_64) printf 'shadow-tls-x86_64-unknown-linux-musl %s' "${APM_STLS_SHA256:-$STLS_SHA256_X86_64}" ;;
        aarch64) printf 'shadow-tls-aarch64-unknown-linux-musl %s' "${APM_STLS_SHA256:-$STLS_SHA256_AARCH64}" ;;
        *) return 1 ;;
    esac
}

# 安装二进制 (已存在且校验和一致则不做任何事) 成功返回 0, 新装时 STLS_NEWBIN=1
_stls_ensure_bin() {
    local _a _asset _sha _url _tmp _dest
    STLS_NEWBIN=0
    _a=$(_stls_asset) || { apm_err "当前 CPU 架构没有 ShadowTLS 的固定构建 (支持 x86_64 aarch64)"; return 1; }
    _asset=${_a% *}
    _sha=${_a#* }
    _dest=$(env_path "$STLS_BIN")
    if [ -f "$_dest" ] && [ "$(sha256sum "$_dest" | awk '{ print $1 }')" = "$_sha" ]; then
        return 0
    fi
    _snell_ensure_staging || return 1
    _url=${APM_STLS_URL:-$STLS_URL_BASE/$_asset}
    _tmp=$SNELL_STAGING/shadow-tls
    _snell_say "下载 ShadowTLS $STLS_VER ($_url)"
    _snell_fetch "$_url" "$_tmp" || { apm_err "下载失败: $_url"; return 1; }
    [ "$(sha256sum "$_tmp" | awk '{ print $1 }')" = "$_sha" ] || { apm_err "SHA256 不匹配, 拒绝安装 (期望 $_sha) 本项目固定的校验和不是上游签名"; return 1; }
    [ "$(core_file_kind "$_tmp")" = elf ] || { apm_err "下载的文件不是 ELF"; return 1; }
    mkdir -p -- "$(dirname "$_dest")" || return 1
    chmod 755 -- "$_tmp"
    _snell_chown root:root "$_tmp" || return 1
    if ! { cp -- "$_tmp" "$_dest.new" && mv -f -- "$_dest.new" "$_dest"; }; then
        rm -f -- "$_dest.new"
        apm_err "安装 ShadowTLS 二进制失败"
        return 1
    fi
    STLS_NEWBIN=1
}

# dual 用一个 [::] 监听同时接受 IPv4 与 IPv6, 依赖内核 net.ipv6.bindv6only=0 (Alpine 与实测容器的默认值) 为 1 时 IPv4 客户端连不上
_stls_dual_ok() {
    local _f
    _f=$(env_path /proc/sys/net/ipv6/bindv6only)
    [ ! -r "$_f" ] || [ "$(cat "$_f" 2>/dev/null)" != 1 ]
}

# ---- 握手服务器检测 (只做 TCP 与可选 TLS 1.3 握手 不下载内容) ----

# 结果写入全局变量 (不能放进命令替换, 子 shell 里的赋值带不出来)
#   STLS_CHK ok | unreachable    STLS_TLS13 yes | no | unknown (只在有 openssl 时检测)
_stls_check_handshake() { # HOST PORT
    local _nc
    STLS_CHK=ok
    STLS_TLS13=unknown
    _nc=$(_snell_tool nc 2>/dev/null) || _nc=
    if [ -n "$_nc" ]; then
        "$_nc" -w 5 "$1" "$2" < /dev/null > /dev/null 2>&1 || { STLS_CHK=unreachable; return 0; }
    fi
    if _snell_tool openssl >/dev/null 2>&1; then
        if printf '' | _snell_run openssl s_client -tls1_3 -connect "$1:$2" -servername "$1" >/dev/null 2>&1; then STLS_TLS13=yes; else STLS_TLS13=no; fi
    fi
    return 0
}

# ---- 与 Snell 配置的联动 ----

# 把 Snell 配置里的 listen 改成给定值, 走既有事务 运行中则重启并验证
_stls_snell_set_listen() { # NEW_LISTEN
    local _cur _cand _was
    core_discover snell
    _cur=$(env_path "$CF_CONFIG")
    _cand=$(txn_new_candidate "$_cur") || return 1
    V=$1 awk '
        BEGIN { d = 0 }
        /^[[:space:]]*listen[[:space:]]*=/ { print "listen = " ENVIRON["V"]; d = 1; next }
        { print }
        END { if (!d) print "listen = " ENVIRON["V"] }' "$_cur" > "$_cand" || { rm -f -- "$_cand"; return 1; }
    _snell_chown "root:$SNELL_GROUP" "$_cand"
    chmod 640 -- "$_cand"
    _was=$CF_STATE
    APM_BACKUP_KEEP=${APM_BACKUP_KEEP:-2}
    export APM_BACKUP_KEEP
    STLS_NOHOOK=1
    if [ "$_was" = running ]; then
        txn_commit "$_cur" "$_cand" snell_validate_config _snell_reload_verify
    else
        txn_commit "$_cur" "$_cand" snell_validate_config
    fi
    _was=$?
    STLS_NOHOOK=0
    return "$_was"
}

# 前置层应当在运行时 (Snell 重启之后) 确认它也在运行, 由 snell 的启动 重启 更新 路径调用
stls_ensure_running() {
    # 启用与禁用的事务内部自己控制前置层的启停 不让 Snell 重启后的联动把它拉起来
    [ "${STLS_NOHOOK:-0}" != 1 ] || return 0
    stls_enabled || return 0
    _stls_service_running && return 0
    _stls_rc start >/dev/null 2>&1 || return 1
    _stls_wait_listen
}

_stls_service_running() {
    _stls_rc status 2>/dev/null | grep -q started
}

# 等待前置层的公网入口端口在监听
_stls_wait_listen() {
    local _t _max _p
    _max=$(_stls_wait_secs)
    _p=$(_stls_get listen_port)
    _t=0
    while [ "$_t" -le "$_max" ]; do
        _snell_port_in_use "$_p" && return 0
        [ "$_t" -lt "$_max" ] && sleep 1
        _t=$((_t + 1))
    done
    return 1
}

_stls_wait_stopped() {
    local _t _max
    _max=$(_stls_wait_secs)
    _t=0
    while [ "$_t" -le "$_max" ]; do
        _stls_service_running || return 0
        [ "$_t" -lt "$_max" ] && sleep 1
        _t=$((_t + 1))
    done
    return 1
}

# 写 JSON 与状态文件 (候选 校验 原子替换), 参数 状态候选文件
_stls_commit_files() { # STATE_CANDIDATE
    local _j _jc
    stls_check_state "$1" || { rm -f -- "$1"; return 1; }
    _j=$(env_path "$STLS_JSON")
    _jc=$(txn_new_candidate "$_j") || return 1
    stls_gen_json "$1" > "$_jc" || { rm -f -- "$_jc" "$1"; return 1; }
    _snell_chown "root:$SNELL_GROUP" "$_jc"
    chmod 640 -- "$_jc"
    mv -f -- "$_jc" "$_j" || { rm -f -- "$_jc" "$1"; return 1; }
    chmod 600 -- "$1"
    mv -f -- "$1" "$(_stls_file)"
}

# ---- 启用 ----

_stls_usage() {
    apm_err "用法: snell shadowtls status | enable [--port P] [--family ipv4|dual] [--handshake 主机[:端口]] [--password-stdin] [--no-strict] [--no-check] | disable | set port|family|handshake|password|strict 值"
}

# 构造状态候选文件内容, 变量由调用方设置
_stls_emit_state() { # ENABLED LISTEN_FAMILY LISTEN_PORT BACKEND_PORT HOST HPORT PASSWORD STRICT SAVED_LISTEN
    printf 'schema=1\nenabled=%s\nlisten_family=%s\nlisten_port=%s\nbackend_port=%s\nhandshake_host=%s\nhandshake_port=%s\npassword=%s\nversion=3\nstrict=%s\nsaved_listen=%s\n' "$@"
}

stls_enable() {
    local _port _family _hs _hhost _hport _pwmode _pw _strict _check _bp _saved _cur _sc _rc _def_family _chk
    _port=
    _family=
    _hs=
    _pwmode=generate
    _strict=true
    _check=yes
    while [ $# -gt 0 ]; do
        case $1 in
            --port) [ $# -ge 2 ] || { _stls_usage; return 2; }; _port=$2; shift ;;
            --family) [ $# -ge 2 ] || { _stls_usage; return 2; }; _family=$2; shift ;;
            --handshake) [ $# -ge 2 ] || { _stls_usage; return 2; }; _hs=$2; shift ;;
            --password-stdin) _pwmode=stdin ;;
            --no-strict) _strict=false ;;
            --no-check) _check=no ;;
            *) apm_err "未知参数: $1"; return 2 ;;
        esac
        shift
    done
    [ -n "$_hs" ] || { apm_err "必须用 --handshake 指定握手服务器 (没有默认值, 请选择一个低延迟 受信任 支持 TLS 1.3 的常用站点)"; return 2; }
    _hhost=${_hs%%:*}
    _hport=443
    case $_hs in *:*) _hport=${_hs#*:} ;; esac
    _hhost=$(printf '%s' "$_hhost" | tr '[:upper:]' '[:lower:]')
    _stls_valid_host "$_hhost" || { apm_err "握手服务器主机名无效: $_hs"; return 2; }
    is_port "$_hport" || { apm_err "握手服务器端口无效: $_hport"; return 2; }
    [ -z "$_port" ] || _snell_valid_port "$_port" || { apm_err "端口无效: $_port (需要 1025 到 65535)"; return 2; }
    case $_family in ''|ipv4|dual) ;; *) apm_err "--family 取值无效: $_family (ipv4 dual)"; return 2 ;; esac
    _snell_need_root || return 4
    _snell_lock || return 4
    trap '_snell_cleanup' EXIT
    _snell_require_managed no || return 4
    if stls_enabled; then
        apm_err "ShadowTLS 已启用, 请使用 snell shadowtls set 修改参数"
        return 4
    fi
    [ "$CF_CONFIG_READABLE" = yes ] || { apm_err "无法读取当前 Snell 配置"; return 1; }
    _cur=$(env_path "$CF_CONFIG")
    _saved=$CF_SNELL_LISTEN
    # 公网入口默认沿用 Snell 现有端口, 客户端的端口映射不变 (客户端本身必须改成 ShadowTLS 配置)
    [ -n "$_port" ] || _port=$(_snell_ports_of "$_saved" | tr ' ' '\n' | sort -un | head -n 1)
    if [ -z "$_family" ]; then
        case $_saved in *'['*) _family=dual ;; *) _family=ipv4 ;; esac
    fi
    case $_family in dual)
        _snell_ipv6_usable || { apm_err "未检测到可用的全局 IPv6 地址, 不会生成 IPv6 监听"; return 1; }
        _stls_dual_ok || { apm_err "net.ipv6.bindv6only=1: 单个 [::] 监听不会接受 IPv4 连接, 无法提供双栈入口, 请改用 --family ipv4"; return 1; }
        ;;
    esac
    # 内部端口: 随机, 绑定 127.0.0.1
    _bp=$(_snell_rand_port) || { apm_err "无法选出可用的内部端口"; return 1; }
    [ "$_bp" != "$_port" ] || _bp=$(_snell_rand_port) || return 1
    # 公网入口端口: 若与 Snell 现有端口相同, 它在 Snell 改为回环后才会空出, 所以只检查不同端口
    case " $(_snell_ports_of "$_saved") " in
        *" $_port "*) ;;
        *) ! _snell_port_in_use "$_port" || { apm_err "端口 $_port 已被占用"; return 1; } ;;
    esac
    if [ "$_pwmode" = stdin ]; then
        IFS= read -r _pw || :
        _stls_valid_pw "$_pw" || { apm_err "从标准输入读取的密码无效 (12 到 64 位字母数字 _ -)"; return 2; }
    else
        _pw=$(_stls_gen_pw) || { apm_err "生成密码失败"; return 1; }
    fi
    if [ "$_check" = yes ]; then
        _stls_check_handshake "$_hhost" "$_hport"
        [ "$STLS_CHK" = ok ] || { apm_err "握手服务器 $_hhost:$_hport 无法连接 (可用 --no-check 跳过检测)"; return 1; }
        if [ "$_strict" = true ] && [ "$STLS_TLS13" = no ]; then
            apm_err "握手服务器不支持 TLS 1.3, v3 严格模式要求 TLS 1.3 (可换一个站点 或用 --no-strict)"
            return 1
        fi
        [ "$STLS_TLS13" != unknown ] || _snell_say "提示：没有 openssl 无法检测握手服务器是否支持 TLS 1.3 严格模式下不支持 TLS 1.3 的站点会导致客户端连不上"
    fi

    R_BIN=0 R_FILES=0 R_INIT=0 R_RC=0 R_SNELL=0
    _snell_say "[1/5] ShadowTLS 二进制"
    _stls_ensure_bin || return 1
    R_BIN=$STLS_NEWBIN
    _snell_say "[2/5] 写入配置与服务"
    state_ensure_dirs || return 1
    _sc=$(txn_new_candidate "$(_stls_file)") || return 1
    _stls_emit_state true "$_family" "$_port" "$_bp" "$_hhost" "$_hport" "$_pw" "$_strict" "$_saved" > "$_sc" || { rm -f -- "$_sc"; return 1; }
    R_FILES=1
    _stls_commit_files "$_sc" || { _stls_enable_rollback "$_cur" "$_saved"; apm_err "写入配置失败"; return 1; }
    R_INIT=1
    _stls_write_init || { _stls_enable_rollback "$_cur" "$_saved"; apm_err "写入服务脚本失败"; return 1; }
    R_RC=1
    _snell_run rc-update add "$STLS_SVC" default >/dev/null 2>&1 || { _stls_enable_rollback "$_cur" "$_saved"; apm_err "rc-update add 失败"; return 1; }
    _snell_say "[3/5] Snell 改为只监听 127.0.0.1:$_bp"
    R_SNELL=1
    _stls_snell_set_listen "127.0.0.1:$_bp"
    _rc=$?
    if [ "$_rc" != 0 ]; then
        R_SNELL=0
        _stls_enable_rollback "$_cur" "$_saved"
        apm_err "Snell 在新监听下没有进入健康状态, 已整体回滚"
        return 1
    fi
    _snell_say "[4/5] 启动 ShadowTLS"
    if ! _stls_rc start >/dev/null 2>&1 || ! _stls_wait_listen; then
        _stls_show_failure
        _stls_enable_rollback "$_cur" "$_saved"
        apm_err "ShadowTLS 没有进入监听状态, 已整体回滚 (Snell 已恢复原监听)"
        return 1
    fi
    _snell_say "[5/5] 完成"
    _snell_say ""
    _snell_say "ShadowTLS 已启用并验证"
    _snell_say "  公网入口：$(_stls_front_listen "$_family" "$_port") (客户端连接这个端口 NAT 映射需自行配置)"
    _snell_say "  内部后端：Snell 127.0.0.1:$_bp (只监听回环 不暴露到公网)"
    _snell_say "  握手服务器：$_hhost:$_hport 协议 ShadowTLS v3 严格模式 $_strict"
    if [ "$_pwmode" = generate ]; then
        _snell_say "  ShadowTLS 密码：$_pw"
        _snell_say "  这是自动生成的密码 只在此处显示一次 之后需要时可用 snell export surge 查看 请自行保存"
    else
        _snell_say "  ShadowTLS 密码：已使用你提供的值"
    fi
    _snell_say "  客户端必须同时配置 Snell 与 ShadowTLS 参数 见 proxy-manager snell export surge"
    trap - EXIT
    _snell_cleanup
}

_stls_show_failure() {
    apm_err "ShadowTLS 服务状态: $(_stls_rc status 2>&1 | head -n 1)"
    if [ -f "$(env_path "$STLS_LOG")" ]; then
        apm_err "最近日志 ($STLS_LOG):"
        tail -n 8 "$(env_path "$STLS_LOG")" 2>/dev/null | sed 's/^/    /' >&2
    fi
}

# 回滚启用: 按相反顺序, 只处理对应标志位为 1 的步骤
_stls_enable_rollback() { # SNELL_CONF SAVED_LISTEN
    _snell_say "正在回滚 ShadowTLS 启用"
    _stls_rc stop >/dev/null 2>&1
    if [ "${R_SNELL:-0}" = 1 ]; then
        _stls_snell_set_listen "$2" >/dev/null 2>&1 || apm_err "恢复 Snell 原监听失败, 请检查 $SNELL_CONF"
    fi
    [ "${R_RC:-0}" = 1 ] && _snell_run rc-update del "$STLS_SVC" default >/dev/null 2>&1
    [ "${R_INIT:-0}" = 1 ] && rm -f -- "$(env_path "$STLS_INIT")"
    if [ "${R_FILES:-0}" = 1 ]; then
        rm -f -- "$(env_path "$STLS_JSON")" "$(_stls_file)"
    fi
    [ "${R_BIN:-0}" = 1 ] && rm -f -- "$(env_path "$STLS_BIN")"
    return 0
}

# ---- 禁用 ----

stls_disable() {
    local _saved _rc
    [ $# -eq 0 ] || { _stls_usage; return 2; }
    _snell_need_root || return 4
    _snell_lock || return 4
    trap '_snell_cleanup' EXIT
    _snell_require_managed yes || return 4
    stls_enabled || { _snell_say "ShadowTLS 未启用, 没有改动"; return 0; }
    _stls_disable_locked || return 1
    _snell_say "ShadowTLS 已禁用, Snell 恢复公网监听 $(_snell_conf_get "$(env_path "$SNELL_CONF")" listen)"
    _snell_say "二进制保留在 $STLS_BIN (卸载 Snell 并 --purge 时一并清理) 客户端需要改回不带 ShadowTLS 的配置"
}

# 持锁调用: 先停前置层再恢复 Snell 监听 失败时尽量回到启用状态
_stls_disable_locked() {
    local _saved _p
    _saved=$(_stls_get saved_listen)
    _stls_rc stop >/dev/null 2>&1
    _stls_wait_stopped || { apm_err "ShadowTLS 没有停止, 禁用已中止"; return 1; }
    # 原公网端口此时应该已经空闲
    for _p in $(_snell_ports_of "$_saved"); do
        if _snell_port_in_use "$_p"; then
            apm_err "原端口 $_p 已被占用, 无法恢复 Snell 原监听, 重新启动 ShadowTLS"
            _stls_rc start >/dev/null 2>&1
            return 1
        fi
    done
    core_discover snell
    if ! _stls_snell_set_listen "$_saved"; then
        apm_err "恢复 Snell 原监听失败 (已按事务回滚到回环监听), 重新启动 ShadowTLS"
        _stls_rc start >/dev/null 2>&1
        return 1
    fi
    _snell_run rc-update del "$STLS_SVC" default >/dev/null 2>&1
    if [ -f "$(env_path "$STLS_INIT")" ] && grep -q "^$STLS_INIT_MARK" "$(env_path "$STLS_INIT")"; then
        rm -f -- "$(env_path "$STLS_INIT")"
    fi
    rm -f -- "$(env_path "$STLS_JSON")" "$(_stls_file)"
}

# Snell 卸载时调用 (持锁): 启用中则先禁用 purge 时再清理前置层残留
stls_on_snell_uninstall() { # PURGE
    if stls_enabled; then
        _stls_disable_locked || return 1
    fi
    if [ "$1" = 1 ]; then
        rm -f -- "$(env_path "$STLS_BIN")" "$(env_path "$STLS_LOG")"
        # ext 目录可能还被 graftcp 使用, 只在空时移除
        rmdir "$(dirname "$(env_path "$STLS_BIN")")" 2>/dev/null
    fi
    return 0
}

# ---- 修改 ----

stls_set() { # KEY VALUE
    local _key _val _f _sc _old _bp _new_listen _rc _hhost _hport
    _key=${1:-}
    [ $# -ge 1 ] || { _stls_usage; return 2; }
    shift
    _val=
    case $_key in
        password)
            case ${1:-} in
                --stdin) IFS= read -r _val || : ;;
                --generate) _val=$(_stls_gen_pw) || { apm_err "生成密码失败"; return 1; }; GENERATED_STLS_PW=$_val ;;
                *) apm_err "密码不接受命令行明文参数, 请使用 --stdin 或 --generate"; return 2 ;;
            esac
            _stls_valid_pw "$_val" || { apm_err "密码无效 (12 到 64 位字母数字 _ -)"; return 2; }
            ;;
        port) _val=${1:-}; _snell_valid_port "$_val" || { apm_err "端口无效 (1025 到 65535)"; return 2; } ;;
        family) _val=${1:-}; case $_val in ipv4|dual) ;; *) apm_err "family 取值无效 (ipv4 dual)"; return 2 ;; esac ;;
        strict) _val=${1:-}; case $_val in true|false) ;; *) apm_err "strict 取值无效 (true false)"; return 2 ;; esac ;;
        handshake)
            _val=${1:-}
            _hhost=${_val%%:*}; _hport=443
            case $_val in *:*) _hport=${_val#*:} ;; esac
            _hhost=$(printf '%s' "$_hhost" | tr '[:upper:]' '[:lower:]')
            if ! { _stls_valid_host "$_hhost" && is_port "$_hport"; }; then apm_err "握手服务器无效: $_val"; return 2; fi
            ;;
        *) apm_err "不支持的键: $_key (port family handshake password strict)"; return 2 ;;
    esac
    GENERATED_STLS_PW=${GENERATED_STLS_PW:-}
    _snell_need_root || return 4
    _snell_lock || return 4
    trap '_snell_cleanup' EXIT
    _snell_require_managed no || return 4
    stls_enabled || { apm_err "ShadowTLS 未启用"; return 4; }
    _f=$(_stls_file)
    _old=$(txn_new_candidate "$_f") || return 1
    cp -p -- "$_f" "$_old" || { rm -f -- "$_old"; return 1; }
    _sc=$(txn_new_candidate "$_f") || return 1
    case $_key in
        port)
            case " $(_snell_ports_of "$(_stls_get listen_port)") " in *" $_val "*) ;; *) ! _snell_port_in_use "$_val" || { rm -f -- "$_sc" "$_old"; apm_err "端口 $_val 已被占用"; return 1; } ;; esac
            [ "$_val" != "$(_stls_get backend_port)" ] || { rm -f -- "$_sc" "$_old"; apm_err "不能与内部端口相同"; return 1; }
            ;;
        family)
            [ "$_val" = ipv4 ] || _snell_ipv6_usable || { rm -f -- "$_sc" "$_old"; apm_err "未检测到可用的全局 IPv6 地址"; return 1; }
            [ "$_val" = ipv4 ] || _stls_dual_ok || { rm -f -- "$_sc" "$_old"; apm_err "net.ipv6.bindv6only=1: 无法提供双栈入口"; return 1; }
            ;;
    esac
    awk -v k="$(case $_key in port) echo listen_port ;; family) echo listen_family ;; handshake) echo handshake_host ;; *) echo "$_key" ;; esac)" -v v="${_hhost:-$_val}" -v hp="${_hport:-}" -v isH="$([ "$_key" = handshake ] && echo 1 || echo 0)" '
        isH == "1" && /^handshake_port=/ { print "handshake_port=" hp; next }
        $0 ~ "^" k "=" { print k "=" v; next }
        { print }' "$_f" > "$_sc" || { rm -f -- "$_sc" "$_old"; return 1; }
    _stls_commit_files "$_sc" || { rm -f -- "$_old"; apm_err "配置校验失败, 当前配置未改动"; return 1; }
    if _stls_service_running; then
        if ! _stls_rc restart >/dev/null 2>&1 || ! _stls_wait_listen; then
            _stls_show_failure
            apm_err "新配置下 ShadowTLS 没有进入监听状态, 恢复旧配置"
            mv -f -- "$_old" "$_f"
            stls_gen_json "$_f" > "$(env_path "$STLS_JSON").new" && mv -f -- "$(env_path "$STLS_JSON").new" "$(env_path "$STLS_JSON")"
            _snell_chown "root:$SNELL_GROUP" "$(env_path "$STLS_JSON")"; chmod 640 -- "$(env_path "$STLS_JSON")"
            _stls_rc restart >/dev/null 2>&1
            if _stls_wait_listen; then _snell_say "已恢复旧配置并验证 ShadowTLS 正常运行"; else apm_err "恢复旧配置后 ShadowTLS 仍不健康, 请查看日志"; fi
            rm -f --
            return 1
        fi
    fi
    rm -f -- "$_old"
    if [ "$_key" = password ]; then
        _snell_say "ShadowTLS 密码已更新"
        [ -z "$GENERATED_STLS_PW" ] || { _snell_say "  新密码：$GENERATED_STLS_PW"; _snell_say "  这是自动生成的密码 只在此处显示一次 请自行保存"; }
    else
        _snell_say "$_key 已更新为 $_val"
    fi
    _snell_say "客户端需要同步更新 ShadowTLS 参数 (proxy-manager snell export surge)"
}

# ---- 只读 ----

# 状态 (不含密码), 供 CLI 与 TUI 共用
stls_status() {
    local _f
    if ! stls_enabled; then
        printf 'ShadowTLS：未启用\n'
        return 0
    fi
    _f=$(_stls_file)
    printf 'ShadowTLS：已启用 (v3)\n'
    printf '  服务：%s\n' "$(_stls_rc status 2>/dev/null | sed 's/.*status: //' | head -n 1)"
    printf '  公网入口：%s\n' "$(_stls_front_listen "$(kv_get "$_f" listen_family)" "$(kv_get "$_f" listen_port)")"
    printf '  内部后端：Snell 127.0.0.1:%s\n' "$(kv_get "$_f" backend_port)"
    printf '  握手服务器：%s:%s\n' "$(kv_get "$_f" handshake_host)" "$(kv_get "$_f" handshake_port)"
    printf '  严格模式：%s\n' "$(kv_get "$_f" strict)"
    printf '  密码：已配置\n'
    if _snell_port_in_use "$(kv_get "$_f" listen_port)"; then
        printf '  入口监听：正常\n'
    else
        printf '  入口监听：! 没有检测到 %s 在监听\n' "$(kv_get "$_f" listen_port)"
    fi
}

snell_shadowtls_cli() {
    local _sub
    _sub=${1:-status}
    [ $# -eq 0 ] || shift
    case $_sub in
        status) stls_status ;;
        enable) stls_enable "$@" ;;
        disable) stls_disable "$@" ;;
        set) stls_set "$@" ;;
        *) _stls_usage; return 2 ;;
    esac
}
