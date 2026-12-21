# shellcheck shell=sh
# 只读报告: doctor, core list, status
# 本文件中的函数不得修改系统

_rpt_mib() { printf '%s MiB' "$(apm_mib "$1")"; }

# doctor 以 FAIL 计数决定退出码, WARN 不影响
report_doctor() {
    local _fails _lsrc _k
    _fails=0

    if env_is_alpine; then
        printf 'Alpine Linux：正常 (%s)\n' "$(env_alpine_version)"
    else
        printf 'Alpine Linux：失败 (本项目仅支持 Alpine Linux)\n'
        _fails=$((_fails + 1))
    fi

    if env_has_openrc; then
        printf 'OpenRC：正常\n'
    else
        printf 'OpenRC：失败 (未找到 /sbin/openrc)\n'
        _fails=$((_fails + 1))
    fi

    if env_is_root; then
        printf 'root：正常\n'
    else
        printf 'root：警告 (当前 uid=%s, 安装与管理操作需要 root)\n' "$(env_euid)"
    fi

    if env_arch_known; then
        printf '架构：%s\n' "$(env_arch)"
    else
        printf '架构：%s (警告, 未验证的架构)\n' "$(env_arch)"
    fi

    env_probe_memory
    case $ENV_MEM_LIMIT_SRC in
        cgroup-v2) _lsrc="cgroup v2" ;;
        cgroup-v1) _lsrc="cgroup v1" ;;
        *)
            if [ "$ENV_CG_VER" = none ]; then
                _lsrc="/proc/meminfo, 未找到 cgroup 内存控制器"
            elif [ -n "$ENV_CG_LIMIT" ]; then
                _lsrc="/proc/meminfo, cgroup 限制 $(_rpt_mib "$ENV_CG_LIMIT") 更宽松"
            else
                _lsrc="/proc/meminfo, cgroup 无数值上限"
            fi
            ;;
    esac
    printf '内存上限：%s (%s)\n' "$(_rpt_mib "$ENV_MEM_LIMIT")" "$_lsrc"
    if [ "$ENV_MEM_CUR_SRC" = meminfo ]; then
        printf '当前内存：%s (/proc/meminfo 已用, 不含可回收缓存)\n' "$(_rpt_mib "$ENV_MEM_CUR")"
    elif [ "$ENV_CG_VER" = v1 ]; then
        printf '当前内存：%s (cgroup v1 memory.usage_in_bytes, 含页缓存)\n' "$(_rpt_mib "$ENV_MEM_CUR")"
    else
        printf '当前内存：%s (cgroup memory.current, 含页缓存)\n' "$(_rpt_mib "$ENV_MEM_CUR")"
    fi
    if [ -n "${ENV_MEM_WORKSET:-}" ]; then
        printf '估算工作集：%s (current - inactive_file)\n' "$(_rpt_mib "$ENV_MEM_WORKSET")"
    fi
    if [ -n "$ENV_MEM_ANON" ]; then
        printf '其中匿名内存：%s\n' "$(_rpt_mib "$ENV_MEM_ANON")"
    fi
    if [ -n "${ENV_SWAP_CUR:-}" ]; then
        printf 'cgroup Swap：%s / %s\n' "$(_rpt_mib "$ENV_SWAP_CUR")" "$([ -n "${ENV_SWAP_CG_MAX:-}" ] && _rpt_mib "$ENV_SWAP_CG_MAX" || printf '无限额')"
    fi
    if [ "$ENV_SWAP_TOTAL" -eq 0 ]; then
        if [ "$ENV_SWAP_SRC" = cgroup-v2 ] && [ "$ENV_SWAP_CG_MAX" = 0 ]; then
            printf 'swap：未启用 (cgroup memory.swap.max 为 0)\n'
        else
            printf 'swap：未启用\n'
        fi
    else
        printf 'swap：%s / %s (空闲 / 总计, %s)\n' "$(_rpt_mib "$ENV_SWAP_FREE")" "$(_rpt_mib "$ENV_SWAP_TOTAL")" "$ENV_SWAP_SRC"
    fi
    if [ "$ENV_MEM_LIMIT" -lt $((64 * 1048576)) ]; then
        printf '64 MiB 基线：警告 (有效内存上限低于 64 MiB)\n'
    else
        printf '64 MiB 基线：正常\n'
    fi

    for _k in $CORE_KEYS; do
        core_discover "$_k"
        case $CF_INSTALLED in
            yes) printf '%s：已安装 (%s)\n' "$CF_NAME" "$(core_deployment_label "$CF_DEPLOYMENT")" ;;
            unverified) printf '%s：未确认 (%s 不是已确认的 ELF, 未执行)\n' "$CF_NAME" "$CF_BINARY" ;;
            *) printf '%s：未安装\n' "$CF_NAME" ;;
        esac
        if [ "$CF_INSTALLED" = yes ]; then
            printf '%s 版本：%s\n' "$CF_NAME" "${CF_VERSION_REPORTED:-未知}"
            _rpt_bin_owner
        else
            printf '%s 版本：-\n' "$CF_NAME"
        fi
    done

    _rpt_instance_problems
    _rpt_config_drift
    _rpt_reality_diag

    [ "$_fails" -eq 0 ]
}

# 实例问题 (只读): 配置无效 或 与其他实例端口冲突 doctor 与 sing-box status 共用 _sb_instance_problems
_rpt_instance_problems() { # [status 时缩进两格]
    local _p _ind
    core_discover singbox
    [ "$CF_INSTALLED" = yes ] && [ "$CF_MANAGED" = yes ] || return 0
    _p=$(_sb_instance_problems)
    [ -n "$_p" ] || return 0
    _ind=
    [ "${1:-}" != status ] || _ind='  '
    printf '%s\n' "$_p" | awk -F'\t' -v ind="$_ind" '{ print ind "实例问题：警告 实例 " $1 " " $2 }'
    printf '%s实例问题：这些实例会让 sing-box 在重启或更新时无法启动 请先修复 (sing-box set / delete) 再重启或更新\n' "$_ind"
}

# 运行配置与实例不一致 (只读): 已启用实例没有对应的入站, 典型成因是旧版 APM 降级后重新生成配置丢弃了不认识的实例
_rpt_config_drift() {
    local _d
    core_discover singbox
    [ "$CF_INSTALLED" = yes ] && [ "$CF_MANAGED" = yes ] || return 0
    _d=$(_sb_config_drift)
    [ -n "$_d" ] || return 0
    printf '运行配置：警告 (已启用的实例 %s 在 config.json 里没有入站, 服务没有为它们监听; 可能是旧版 APM 降级后重新生成配置丢弃了它们, 或配置被手工改过; 实例文件还在, 执行 proxy-manager sing-box sync 重新生成)\n' "$(printf '%s' "$_d" | tr '\n' ' ' | sed 's/ $//')"
}

# REALITY 握手目标诊断 (只对 APM 管理的 sing-box 里启用的 vless 实例)
# 区分三件事: Core 是否在监听 (Core 运行正常), 服务端到握手目标的链路 (DNS TCP TLS 1.3 加 X25519 与 SNI), 协议是否真的可用
# 诊断只检查服务端自己到握手目标这一段 不能代替真实客户端连接验收 结果只作警告 不改变 doctor 的退出码
# 每一步有超时 没有对应工具时写未检查 不自动安装任何东西 不修改系统
_rpt_reality_diag() {
    local _f _id _hs _hp _sni _any _bin _out _rc _ip _ssl
    core_discover singbox
    [ "$CF_INSTALLED" = yes ] && [ "$CF_MANAGED" = yes ] || return 0
    _any=0
    for _f in $(state_list_confs "$(state_instances_dir)"); do
        [ "$(kv_get "$_f" type)" = vless ] || continue
        [ "$(kv_get "$_f" enabled)" = true ] || continue
        _id=$(kv_get "$_f" id)
        _hs=$(kv_get "$_f" tls.handshake_server)
        _hp=$(kv_get "$_f" tls.handshake_port)
        _sni=$(kv_get "$_f" tls.server_name)
        [ "$_any" = 1 ] || printf 'REALITY 握手目标诊断：\n'
        _any=1
        if _sb_inst_listening "$_f"; then
            printf '  %s Core 监听：正常 (端口 %s)\n' "$_id" "$(kv_get "$_f" listen_port)"
        else
            printf '  %s Core 监听：警告 (端口 %s 没有监听)\n' "$_id" "$(kv_get "$_f" listen_port)"
        fi
        printf '  %s 握手目标：%s 端口 %s (服务名 %s)\n' "$_id" "$_hs" "$_hp" "$_sni"
        # DNS
        if is_ipv4 "$_hs"; then
            printf '  %s DNS：无需解析 (IPv4 地址)\n' "$_id"
        else
            _ip=
            if _out=$(_snell_tool getent 2>/dev/null) && [ -n "$_out" ]; then
                _ip=$(_client_timeout 5 "$_out" ahosts "$_hs" 2>/dev/null | awk 'NR == 1 { print $1 }')
                if [ -n "$_ip" ]; then printf '  %s DNS：正常 (%s)\n' "$_id" "$_ip"; else printf '  %s DNS：警告 (无法解析 %s, 服务端运行时也无法连接握手目标)\n' "$_id" "$_hs"; fi
            else
                printf '  %s DNS：未检查 (没有 getent)\n' "$_id"
            fi
        fi
        # TCP 用官方 sing-box 的 tools connect 建立连接, 超时退出 124 表示连接已建立并保持
        if _bin=$(core_trusted_binary singbox 2>/dev/null) && command -v timeout >/dev/null 2>&1; then
            # 花括号包住: busybox 的 shell 会为被超时终止的子进程打印 Terminated 到自己的标准错误
            { _out=$(timeout 5 "$_bin" tools connect "$_hs:$_hp" < /dev/null 2>&1); _rc=$?; } 2>/dev/null
            case $_rc in
                # coreutils 的 timeout 超时返回 124 busybox 返回 143 都表示连接已建立并保持
                124|143|0) printf '  %s TCP：正常\n' "$_id" ;;
                *) printf '  %s TCP：警告 (无法连接 %s:%s %s)\n' "$_id" "$_hs" "$_hp" "$(printf '%s' "$_out" | sed 's/\x1b\[[0-9;]*m//g' | tail -n 1 | cut -c1-100)" ;;
            esac
        else
            printf '  %s TCP：未检查 (没有已确认的 sing-box 或 timeout)\n' "$_id"
        fi
        # TLS 1.3 加 X25519 加 SNI: REALITY 要求握手目标支持 TLS 1.3 与 X25519 openssl 不在时不检查
        if _ssl=$(_snell_tool openssl 2>/dev/null) && [ -n "$_ssl" ] && command -v timeout >/dev/null 2>&1; then
            _out=$(printf '' | timeout 8 "$_ssl" s_client -connect "$_hs:$_hp" -servername "$_sni" -tls1_3 -groups X25519 2>&1)
            if printf '%s' "$_out" | grep -q 'TLSv1.3'; then
                printf '  %s TLS：正常 (TLS 1.3 加 X25519, SNI %s)\n' "$_id" "$_sni"
            else
                printf '  %s TLS：警告 (与 %s:%s 的 TLS 1.3 加 X25519 握手失败, SNI %s, REALITY 需要握手目标支持它们)\n' "$_id" "$_hs" "$_hp" "$_sni"
            fi
        else
            printf '  %s TLS：未检查 (没有 openssl, doctor 不自动安装)\n' "$_id"
        fi
        printf '  %s 协议可用性：未验证 (以上只检查服务端到握手目标的链路, 不能代替真实客户端连接验收)\n' "$_id"
    done
    return 0
}

# 一个 Core 的摘要块, 消费 core_discover 已填好的 CF_* 事实
_rpt_core_block() {
    printf '%s\n' "$CF_NAME"
    printf '  状态：%s\n' "$(core_state_label "$CF_STATE")"
    if [ "$CF_INSTALLED" = yes ]; then
        if [ -n "$CF_VERSION_REPORTED" ]; then
            printf '  版本：%s (二进制自报)\n' "$CF_VERSION_REPORTED"
        else
            printf '  版本：未知\n'
        fi
        printf '  来源：%s\n' "$(core_deployment_label "$CF_DEPLOYMENT")"
        printf '  管理状态：%s\n' "$(core_managed_label)"
        _rpt_bin_owner
    fi
}

# Manager 部署的二进制应属于 root, 属主修复之前安装的 sing-box 保留了上游压缩包里的 uid
# 只告警, 不修改: 修复方法是 sing-box update --force
_rpt_bin_owner() {
    local _u _cmd
    [ "$CF_DEPLOYMENT" = managed ] || return 0
    [ -n "$CF_BINARY_REAL" ] || return 0
    _u=$(stat -c %u "$(env_path "$CF_BINARY_REAL")" 2>/dev/null) || return 0
    case $_u in ''|*[!0-9]*|0) return 0 ;; esac
    _cmd=$CF_KEY
    [ "$_cmd" != singbox ] || _cmd=sing-box
    printf '  警告：二进制属主是 uid %s 而不是 root, 同 uid 的用户可以替换它, 请执行 proxy-manager %s update --force 修复\n' "$_u" "$_cmd"
}

report_core_list() {
    local _k
    for _k in $CORE_KEYS; do
        core_discover "$_k"
        _rpt_core_block
        _rpt_notes
    done
}

# 提示行, 每行缩进显示
_rpt_notes() {
    [ -n "$CF_NOTES" ] || return 0
    printf '%s' "$CF_NOTES" | sed 's/^/  注意：/'
}

report_status() {
    local _k _extra
    printf '%s\n\n' "$APM_NAME"
    printf '服务\n────────────────\n'
    for _k in $CORE_KEYS; do
        core_discover "$_k"
        _extra=
        if [ "$CF_INSTALLED" = yes ]; then
            _extra=" ($(core_deployment_label "$CF_DEPLOYMENT"), $(core_managed_label))"
        fi
        printf '  %s：%s%s\n' "$CF_NAME" "$(core_state_label "$CF_STATE")" "$_extra"
        _rpt_notes
    done
    printf '\n功能\n────────────────\n'
    printf '  SOCKS5 出口：%s\n' "$(state_socks_summary)"
    printf '  目标访问限制：%s\n' "$(state_relay_summary)"
    printf '  网络与进程保护：%s\n' "$(lowmem_summary)"
}

# ---- 展示用的公共函数: 把底层的 /proc 与 OpenRC 事实翻译成管理员能直接读懂的中文 ----
# 分四类, 不混在一起: 配置 (配置文件里声明的) 运行 (实际检测到的进程与监听) 公网连接信息 (客户端该连的地址) 未确认 (条件不足不下结论)

_rpt_yn() { case $1 in yes) printf '是' ;; no) printf '否' ;; *) printf '%s' "$1" ;; esac; }

# OpenRC 服务状态
_rpt_svc_state() {
    case $1 in
        started) printf '运行中' ;;
        stopped) printf '已停止' ;;
        crashed) printf '异常退出' ;;
        starting) printf '启动中' ;;
        stopping) printf '停止中' ;;
        none|'') printf '未找到' ;;
        *) printf '%s' "$1" ;;
    esac
}

# 秒数 -> 简短的时长, 例如 2 天 3 小时
_rpt_dur() {
    local _s
    _s=$1
    if [ "$_s" -ge 86400 ]; then printf '%s 天 %s 小时' $((_s / 86400)) $((_s % 86400 / 3600))
    elif [ "$_s" -ge 3600 ]; then printf '%s 小时 %s 分钟' $((_s / 3600)) $((_s % 3600 / 60))
    elif [ "$_s" -ge 60 ]; then printf '%s 分钟' $((_s / 60))
    else printf '%s 秒' "$_s"; fi
}

# 进程已运行多久, 读 /proc, 读不到就不显示 (不编造)
_rpt_proc_age() { # PID
    local _st _up
    [ -r "$(env_path "/proc/$1/stat")" ] && [ -r "$(env_path /proc/uptime)" ] || return 0
    _st=$(sed 's/^.*) //' "$(env_path "/proc/$1/stat")" 2>/dev/null | awk '{ print $20 }')
    _up=$(awk '{ print int($1) }' "$(env_path /proc/uptime)" 2>/dev/null)
    case $_st$_up in *[!0-9]*|'') return 0 ;; esac
    [ $((_up - _st / 100)) -ge 0 ] || return 0
    _rpt_dur $((_up - _st / 100))
}

# 地址 -> 监听范围 (准确区分 [::] 0.0.0.0 127.0.0.1)
_rpt_scope() {
    case $1 in
        '[::]') printf '所有 IPv6 地址' ;;
        0.0.0.0) printf '所有 IPv4 地址' ;;
        127.*) printf '仅本机 (IPv4)' ;;
        '[::1]') printf '仅本机 (IPv6)' ;;
        '['*) printf '指定 IPv6 地址 %s' "$1" ;;
        *) printf '指定 IPv4 地址 %s' "$1" ;;
    esac
}

# 只监听 [::] 时, IPv4 能不能连是个需要说明依据的问题: 系统默认双栈, 但进程可以单独关闭, 读不到每个 socket 的设置, 所以只能说明依据不下结论
_rpt_v4_hint() {
    local _v
    _v=$(cat "$(env_path /proc/sys/net/ipv6/bindv6only)" 2>/dev/null)
    case $_v in
        0) printf '系统默认同时接受 IPv4, 进程可单独关闭, 未逐项确认' ;;
        1) printf '系统设置为 IPv6 套接字仅接受 IPv6, 除非进程另行设置, IPv4 连不上' ;;
        *) printf '是否接受 IPv4 未确认' ;;
    esac
}

# 端口的用途: 关联到具体的服务或线路, 找不到就不写, 不猜测
_rpt_port_purpose() { # 端口
    local _f _id _t
    case $CF_KEY in
        anytlsgw)
            command -v _agw_state >/dev/null 2>&1 || return 0
            _f=$(_agw_state)
            [ -r "$_f" ] || return 0
            for _id in $(_agw_ids "$_f" 2>/dev/null); do
                [ "$(_agw_get "$_f" "$_id" listen | sed 's/.*://')" != "$1" ] || { printf 'AnyTLS 转发线路 %s' "$_id"; return 0; }
            done
            ;;
        singbox)
            command -v state_list_confs >/dev/null 2>&1 || return 0
            for _f in $(state_list_confs "$(state_instances_dir)" 2>/dev/null); do
                [ "$(kv_get "$_f" listen_port)" != "$1" ] || { _t=$(kv_get "$_f" type); printf '实例 %s (%s)' "$(kv_get "$_f" id)" "$_t"; return 0; }
            done
            ;;
        snell)
            printf '%s\n' "$CF_SNELL_LISTEN" | tr ',' '\n' | grep -q ":$1[[:space:]]*$" && printf 'Snell 服务'
            ;;
    esac
    return 0
}

# 监听信息: 每个端口一行, 说明协议 监听范围 用途; 最后一行只说一次依据与边界
# CF_LISTEN 每行是 协议 地址:端口 inode, 来自 /proc/net 而不是外部网络工具; 服务没有运行时不会把配置里的端口当成正在监听
_rpt_listeners() {
    local _lines
    if [ -z "$CF_LISTEN" ]; then
        if [ "${CF_LISTEN_ATTRIB:-}" = denied ]; then printf '  监听：需要 root 才能确认 (当前用户无权读取服务进程的 socket)\n'
        elif [ "$CF_STATE" = running ]; then printf '  监听：服务在运行, 但没有检测到监听端口\n'; else printf '  监听：无 (服务没有运行)\n'; fi
        return 0
    fi
    printf '  监听 (服务器内部, 不等于公网映射端口)：\n'
    printf '%s\n' "$CF_LISTEN" | awk '{ n = split($2, a, ":"); port = a[n]; addr = substr($2, 1, length($2) - length(port) - 1); print toupper($1), port, addr }' | sort -k2,2n -k1,1 | while read -r _proto _port _addr; do
        _lines=
        case $_addr in
            '[::]')
                if printf '%s\n' "$CF_LISTEN" | awk -v p=":$_port" -v t="$(printf '%s' "$_proto" | tr '[:upper:]' '[:lower:]')" '$1 == t && index($2, "0.0.0.0" p) == 1 { f = 1 } END { exit !f }'; then
                    _lines="IPv4 与 IPv6 都已监听"
                else
                    _lines=$(_rpt_v4_hint)
                fi
                printf '    %s %s  %s (%s)' "$_port" "$_proto" "$(_rpt_scope "$_addr")" "$_lines"
                ;;
            *) printf '    %s %s  %s' "$_port" "$_proto" "$(_rpt_scope "$_addr")" ;;
        esac
        _lines=$(_rpt_port_purpose "$_port")
        if [ -n "$_lines" ]; then printf '  %s\n' "$_lines"; else printf '\n'; fi
    done
    case $CF_LISTEN_ATTRIB in
        pid) printf '    归属：已按进程 %s 的 socket 确认\n' "$CF_PID" ;;
        *) printf '    归属：仅按配置的端口匹配, 未确认是该服务的进程占用\n' ;;
    esac
}

# Snell: 配置要求的监听项没有对应的实际监听时单独写一行 (只在运行中且读到了监听信息时判断), 地址与端口都比对
_rpt_snell_listen_gap() {
    local _m
    [ "$CF_STATE" = running ] && [ -n "$CF_LISTEN" ] && [ -n "$CF_SNELL_LISTEN" ] || return 0
    for _m in $(_snell_listen_missing "$CF_SNELL_LISTEN" "$CF_LISTEN"); do
        case $_m in
            \[*) printf '  ! 配置异常: IPv6 监听缺失 %s 没有在监听, 可能需要重启, 或系统没有可用的 IPv6\n' "$_m" ;;
            *) printf '  ! 配置异常: IPv4 监听缺失 %s 没有在监听, 可能需要重启\n' "$_m" ;;
        esac
    done
}

# 配置文件一行: 路径 权限 (没有找到就说没有找到)
_rpt_config_line() {
    if [ -z "$CF_CONFIG" ]; then printf '  配置：未找到\n'; return 0; fi
    if [ "$CF_CONFIG_EXISTS" = denied ]; then printf '  配置：%s (当前用户无权读取, 需要 root)\n' "$CF_CONFIG"; return 0; fi
    if [ "$CF_CONFIG_EXISTS" != yes ]; then printf '  配置：%s (文件不存在)\n' "$CF_CONFIG"; return 0; fi
    printf '  配置：%s%s\n' "$CF_CONFIG" "${CF_CONFIG_PERM:+ (权限 $CF_CONFIG_PERM)}"
}

_rpt_log_meta() {
    if [ -z "$2" ]; then
        printf '  %s日志：未声明\n' "$1"
    elif [ "$3" = yes ]; then
        printf '  %s日志：%s (%s 字节)\n' "$1" "$2" "$4"
    else
        printf '  %s日志：%s (文件不存在)\n' "$1" "$2"
    fi
}

# 状态行: 运行中时带上 PID 与已运行时长
_rpt_state_line() {
    local _age
    printf '  状态：%s' "$(core_state_label "$CF_STATE")"
    if [ "$CF_STATE" = running ] && [ -n "$CF_PID" ]; then
        _age=$(_rpt_proc_age "$CF_PID")
        printf ' (PID %s%s)' "$CF_PID" "${_age:+, 已运行 $_age}"
    fi
    printf '\n'
}

# 日常界面取实际二进制的自报版本 发布标签与推荐版本由更新入口说明
_rpt_singbox_version_line() { # INDENT
    local _v
    _v=${CF_VERSION_REPORTED:-}
    if ! printf '%s\n' "$_v" | grep -Eq '^v?[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.+-]+)?$'; then
        _v=未知
    fi
    printf '%s版本：%s\n' "$1" "$_v"
}

# 资源档位提示 (按有效内存上限 只读命令里自己探测)
_rpt_singbox_mem_note() {
    local _n
    env_probe_memory 2>/dev/null
    _n=$(core_singbox_mem_note "${ENV_MEM_LIMIT:-0}")
    [ -z "$_n" ] || printf '  %s\n' "$_n"
}

# 上次更新被打断的痕迹: 旧二进制备份 .old 只在更新进行中存在, 验证通过后会删除
# 只读命令只提示 不处理 恢复由 sing-box update 执行
_rpt_singbox_interrupted() {
    [ -n "${CF_BINARY:-}" ] || return 0
    [ -e "$(env_path "$CF_BINARY").old" ] || [ -L "$(env_path "$CF_BINARY").old" ] || return 0
    printf '  警告：发现 %s.old, 上次更新可能被打断, 执行 sing-box update 会先自动判断并恢复或清理\n' "$CF_BINARY"
}

# 版本行: 二进制自报的版本 发布名不同时再附上
_rpt_version_line() {
    printf '  版本：%s (二进制自报' "${CF_VERSION_REPORTED:-未知}"
    if [ -n "$CF_VERSION_EXACT" ] && [ "$CF_VERSION_EXACT" != unknown ] && [ "${CF_VERSION_EXACT#v}" != "${CF_VERSION_REPORTED#v}" ]; then printf '; 发布 %s' "$CF_VERSION_EXACT"; fi
    printf ')\n'
}

# 服务行: OpenRC 服务名 状态 托管方式 运行用户
_rpt_service_line() {
    if [ -z "$CF_SERVICE" ]; then
        printf '  服务：未找到服务脚本, 运行状态按进程命令行判断\n'
        return 0
    fi
    printf '  服务：%s (OpenRC, %s' "$CF_SERVICE" "$(_rpt_svc_state "$CF_SERVICE_STATE")"
    [ -z "$CF_SUPERVISOR" ] || printf '; 由 %s 托管' "$CF_SUPERVISOR"
    [ -z "$CF_SERVICE_USER" ] || printf '; 运行用户 %s' "$CF_SERVICE_USER"
    printf ')\n'
}

report_snell_status() {
    core_discover snell
    printf 'Snell\n'
    _rpt_state_line
    if [ "$CF_INSTALLED" != yes ]; then
        _rpt_notes
        return 0
    fi
    _rpt_version_line
    printf '  部署：%s, %s\n' "$(core_deployment_label "$CF_DEPLOYMENT")" "$(core_managed_label)"
    _rpt_service_line
    _rpt_snell_net
    _rpt_listeners
    _rpt_snell_listen_gap
    _rpt_notes
}

# 启用 SOCKS5 出口 或 目标访问限制 时显示, 并检查辅助进程是否都在; 未启用时不输出任何内容
_rpt_snell_net() {
    local _m
    command -v snn_mode >/dev/null 2>&1 || return 0
    _m=$(snn_mode)
    case $_m in
        egress|access)
            printf '  网络功能：%s' "$(snn_mode_label "$_m")"
            if [ "$CF_STATE" = running ]; then
                if snn_runtime_ok "$_m"; then printf ' (辅助进程正常)\n'; else printf ' (辅助进程异常, 业务连接会失败而不是直连)\n'; fi
            else
                printf '\n'
            fi
            ;;
        conflict) printf '  网络功能：配置冲突, 两个功能都被标记为启用, 请先禁用其中一个\n' ;;
    esac
}

# 二进制与文件位置 (低频, 放在详情的最后)
_rpt_files_block() {
    [ -z "$CF_BINARY" ] || printf '  二进制：%s%s\n' "$CF_BINARY" "$([ "$CF_BINARY_LINK" != yes ] || printf ' (符号链接, 实际 %s)' "$CF_BINARY_REAL")"
    _rpt_config_line
    [ -z "$CF_PIDFILE" ] || printf '  PID 文件：%s\n' "$CF_PIDFILE"
    _rpt_log_meta "访问/输出" "$CF_LOG_OUT" "$CF_LOG_OUT_EXISTS" "$CF_LOG_OUT_SIZE"
    _rpt_log_meta "错误" "$CF_LOG_ERR" "$CF_LOG_ERR_EXISTS" "$CF_LOG_ERR_SIZE"
}

# Snell 协议参数: 区分配置文件里写了的值 官方默认值 与运行状态
# 配置文件在服务进程启动之后被修改过时, 磁盘上的值不一定是运行中生效的值 不把它说成生效配置
_rpt_snell_params() {
    local _c _r _src _ps _cm
    [ "$CF_CONFIG_READABLE" = yes ] || return 0
    _c=$(env_path "$CF_CONFIG")
    [ -f "$_c" ] || return 0
    _r=$(snell_effective_mode "$_c"); _src=${_r#* }
    printf '  协议模式：%s (%s)\n' "${_r% *}" "$([ "$_src" = config ] && printf '配置文件' || printf '官方默认值 配置文件未写')"
    _r=$(snell_effective_dnspref "$_c"); _src=${_r#* }
    printf '  DNS 地址族偏好：%s (%s)\n' "${_r% *}" "$(case $_src in config) printf '配置文件' ;; alias) printf '配置文件 ipv-preference 别名' ;; deprecated-ipv6) printf '由已弃用的 ipv6 键推导' ;; *) printf '官方默认值 配置文件未写' ;; esac)"
    _r=$(_snell_conf_get "$_c" dns); [ -z "$_r" ] || printf '  自定义 DNS：%s\n' "$_r"
    _r=$(_snell_conf_get "$_c" egress-interface); [ -z "$_r" ] || printf '  出口网卡：%s\n' "$_r"
    _r=$(snell_compat_problems "$_c" | grep -c .)
    if [ "${_r:-0}" -gt 0 ]; then
        printf '  配置校验：! 有 %s 项与当前规范不兼容 管理操作 (修改 导出) 会被拒绝 运行 proxy-manager snell compat-check 查看 proxy-manager snell compat-migrate 修复\n' "$_r"
    fi
    _r=$(kv_get "$(core_meta_file snell)" instance_name); printf '  实例名称：%s\n' "${_r:-Snell (默认)}"
    if [ "$CF_STATE" = running ] && [ -n "$CF_PID" ] && [ -e "$(env_path "/proc/$CF_PID")" ]; then
        _ps=$(stat -c %Y "$(env_path "/proc/$CF_PID")" 2>/dev/null)
        _cm=$(stat -c %Y "$_c" 2>/dev/null)
        if [ -n "$_ps" ] && [ -n "$_cm" ] && [ "$_cm" -gt "$_ps" ]; then
            printf '  注意：配置文件在服务启动之后被修改过 上面的值来自磁盘 运行中实际生效的值可能不同 需要重启后才能确认\n'
        fi
    fi
    if command -v stls_enabled >/dev/null 2>&1 && stls_enabled; then
        stls_status | sed 's/^/  /'
    else
        printf '  ShadowTLS：未启用\n'
    fi
}

report_snell_info() {
    core_discover snell
    printf 'Snell\n'
    _rpt_state_line
    if [ "$CF_INSTALLED" != yes ]; then
        [ -z "$CF_BINARY" ] || printf '  二进制：%s (类型 %s)\n' "$CF_BINARY" "$CF_BINARY_KIND"
        _rpt_notes
        return 0
    fi
    _rpt_version_line
    printf '  部署：%s, %s\n' "$(core_deployment_label "$CF_DEPLOYMENT")" "$(core_managed_label)"
    _rpt_service_line
    if [ "$CF_CONFIG_READABLE" = yes ]; then
        printf '  配置内容：监听地址 %s, 运行模式 %s, PSK %s\n' "${CF_SNELL_LISTEN:--}" "${CF_SNELL_MODE:--}" "$(case $CF_PSK in configured) printf '已配置' ;; missing) printf '未配置' ;; *) printf '未确认' ;; esac)"
    fi
    [ "$CF_KEY" != snell ] || _rpt_snell_params
    [ "$CF_KEY" != snell ] || _rpt_snell_net
    _rpt_listeners
    [ "$CF_KEY" != snell ] || _rpt_snell_listen_gap
    _rpt_files_block
    _rpt_notes
}

# Core 日志 [N], 只读取末尾 N 行 默认 20 最多 200 优先 error 日志
_report_core_log() {
    local _n _f _fs _key
    _key=$1
    shift
    _n=${1:-20}
    case $_n in ''|*[!0-9]*) apm_err "行数必须是正整数"; return 2 ;; esac
    [ "$_n" -ge 1 ] || { apm_err "行数必须是正整数"; return 2; }
    [ "$_n" -le 200 ] || _n=200
    core_discover "$_key"
    if [ "$CF_INSTALLED" != yes ]; then
        apm_err "未检测到已确认的 $(core_name "$_key")"
        return 1
    fi
    _f=$CF_LOG_ERR
    [ -n "$_f" ] || _f=$CF_LOG_OUT
    if [ -z "$_f" ]; then
        apm_err "服务脚本没有声明日志路径"
        return 1
    fi
    _fs=$(env_path "$_f")
    if [ ! -f "$_fs" ]; then
        apm_err "日志文件不存在: $_f"
        return 1
    fi
    if ! _core_can_read "$_fs"; then
        apm_err "没有读取权限: $_f"
        return 1
    fi
    printf '%s 最后 %s 行 (日志可能包含访问的目标域名, 注意不要公开)\n' "$_f" "$_n"
    tail -n "$_n" "$_fs"
}

report_snell_log() { _report_core_log snell "$@"; }
report_singbox_log() { _report_core_log singbox "$@"; }

# ---- sing-box 报告 ----

report_singbox_status() {
    core_discover singbox
    printf 'sing-box\n'
    _rpt_state_line
    if [ "$CF_INSTALLED" != yes ]; then
        _rpt_notes
        return 0
    fi
    _rpt_singbox_version_line "  "
    _rpt_singbox_interrupted
    printf '  部署：%s, %s\n' "$(core_deployment_label "$CF_DEPLOYMENT")" "$(core_managed_label)"
    _rpt_service_line
    _rpt_listeners
    _rpt_instance_problems status
    _rpt_notes
}

report_singbox_info() {
    core_discover singbox
    printf 'sing-box\n'
    _rpt_state_line
    if [ "$CF_INSTALLED" != yes ]; then
        [ -z "$CF_BINARY" ] || printf '  二进制：%s (类型 %s)\n' "$CF_BINARY" "$CF_BINARY_KIND"
        _rpt_notes
        return 0
    fi
    _rpt_singbox_version_line "  "
    _rpt_singbox_interrupted
    _rpt_singbox_mem_note
    printf '  部署：%s, %s\n' "$(core_deployment_label "$CF_DEPLOYMENT")" "$(core_managed_label)"
    _rpt_service_line
    _rpt_listeners
    _rpt_files_block
    _rpt_notes
}
