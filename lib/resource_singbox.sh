# shellcheck shell=sh
# 资源管理的 sing-box 适配层 只提供事实与说明 不调用公共层的启用与关闭
# 数据来源 research/SINGBOX_CORE_VERSION_STRATEGY.md 第 11 到 16 节 (cgroup 整机模拟 不含内核 socket 内存 真实机器未验证)
# 这些数据只用于 sing-box 不得套用到其他 Core

resource_adapter_singbox_present() {
    core_discover singbox
    [ "$CF_INSTALLED" = yes ] && [ "$CF_MANAGED" = yes ]
}

resource_adapter_singbox_note() { # TIER
    case $1 in
        64) printf 'sing-box 64 MiB 档: 基础功能可用 (模拟) 并发与大流量受限 真实容量待验证 不提供连接数建议 持续传输每条连接内存是空闲持有的数倍 低内存保护见 资源管理 (proxy-manager resource)' ;;
        128) printf 'sing-box 128 MiB 档: 最新稳定 Core 在模拟中可运行 余量约 20 MiB 模拟通过点不是建议连接数 尚无真实 VPS 验证' ;;
        256|512|1024) printf 'sing-box 该档位不预设连接数上限 设计方向 没有实测' ;;
    esac
}

# ---- 静态模式 (固定比例) sing-box 的 GOMEMLIMIT ----
# 机制 /etc/conf.d/sing-box 里 APM 自己的带标记块 export GOMEMLIMIT=NMiB OpenRC 启动服务时读取 (沙盒真实 OpenRC 已验证传给 supervise-daemon 的子进程)
# 软限制 只约束 Go 堆 不约束内核 socket 内存 文件映射 页表 不会终止进程 sing-box 下次启动才生效 APM 不重启它
# 比例来自 P8 与 P10 的单次模拟点 (64 MiB 62.5 percent 128 MiB 70 percent) 实验性参数 不是最佳值或安全上限 其他档位没有数据 不设

_rsb_confd() { env_path /etc/conf.d/sing-box; }
_rsb_record() { printf '%s/resource-singbox.fixed' "$(state_var)"; }
RSB_BEGIN='# apm-resource begin (managed by Alpine Proxy Manager, do not edit)'
RSB_END='# apm-resource end'

resource_adapter_singbox_fixed_mib() { # TIER LIMIT_BYTES  (TIER 为 below 表示低于验证过的内存范围 不给参数)
    case $1 in
        64) printf '%s' $(($2 * 625 / 1000 / 1048576)) ;;
        128) printf '%s' $(($2 * 70 / 100 / 1048576)) ;;
    esac
}

resource_adapter_singbox_fixed_plan() { # MIB
    printf '  sing-box 内存封顶 (实验性 软限制 只约束 Go 堆)：在 /etc/conf.d/sing-box 写入带标记块 export GOMEMLIMIT=%sMiB\n' "$1"
    printf '    只在 sing-box 下次启动时生效 APM 不会重启它 不修改 sing-box 的配置与连接 管理员已设置 GOMEMLIMIT 时不覆盖\n'
}

# 文件里块外是否已有 GOMEMLIMIT (管理员自己设置的)
_rsb_admin_set() { # 文件
    awk -v b="$RSB_BEGIN" -v e="$RSB_END" '
        $0 == b { skip = 1; next }
        $0 == e { skip = 0; next }
        !skip && $0 !~ /^[[:space:]]*#/ && /GOMEMLIMIT/ { found = 1 }
        END { exit found ? 0 : 1 }' "$1"
}

resource_adapter_singbox_fixed_apply() { # MIB
    local _f _c _had
    _f=$(_rsb_confd)
    if [ -f "$_f" ] && _rsb_admin_set "$_f"; then
        apm_err "$_f 里已有管理员设置的 GOMEMLIMIT APM 不覆盖 静态模式没有应用"
        return 1
    fi
    mkdir -p -- "$(dirname "$_f")" || return 1
    _c=$(txn_new_candidate "$_f") || return 1
    {
        if [ -f "$_f" ]; then
            awk -v b="$RSB_BEGIN" -v e="$RSB_END" '$0 == b { skip = 1; next } $0 == e { skip = 0; next } !skip { print }' "$_f"
        fi
        printf '%s\nexport GOMEMLIMIT=%sMiB\n%s\n' "$RSB_BEGIN" "$1" "$RSB_END"
    } > "$_c" || { rm -f -- "$_c"; return 1; }
    chmod 644 "$_c"
    mv -f -- "$_c" "$_f" || { rm -f -- "$_c"; return 1; }
    # 记录写入的值 移除时只认仍然等于它的块 (管理员改过的块不动)
    mkdir -p -- "$(state_var)" && printf '%s\n' "$1" > "$(_rsb_record)" && chmod 600 "$(_rsb_record)"
    printf '已写入 %s GOMEMLIMIT=%sMiB (sing-box 下次启动时生效)\n' "${_f#"${APM_SYSROOT:-}"}" "$1"
}

# 只移除 APM 自己写入且仍然未被改动的块 块里被管理员改过就不动并说明
resource_adapter_singbox_fixed_remove() {
    local _f _c _inner _want
    _f=$(_rsb_confd)
    [ -f "$_f" ] || return 0
    grep -qxF "$RSB_BEGIN" "$_f" || return 0
    _inner=$(awk -v b="$RSB_BEGIN" -v e="$RSB_END" '$0 == b { inb = 1; next } $0 == e { inb = 0; next } inb { print }' "$_f")
    _want=
    [ ! -f "$(_rsb_record)" ] || _want=$(head -n 1 "$(_rsb_record)")
    case $_inner in
        "export GOMEMLIMIT=${_want}MiB") ;;
        *)
            apm_warn "${_f#"${APM_SYSROOT:-}"} 里 APM 的块已被修改 没有移除 请管理员自行处理"
            return 1 ;;
    esac
    _c=$(txn_new_candidate "$_f") || return 1
    awk -v b="$RSB_BEGIN" -v e="$RSB_END" '$0 == b { skip = 1; next } $0 == e { skip = 0; next } !skip { print }' "$_f" > "$_c" || { rm -f -- "$_c"; return 1; }
    if grep -q '[^[:space:]]' "$_c"; then
        chmod 644 "$_c"
        mv -f -- "$_c" "$_f" || { rm -f -- "$_c"; return 1; }
    else
        rm -f -- "$_c" "$_f"
    fi
    rm -f -- "$(_rsb_record)"
    printf '已移除 APM 写入的 GOMEMLIMIT\n'
}

resource_adapter_singbox_fixed_state() {
    local _f _v _env
    _f=$(_rsb_confd)
    if ! { [ -f "$_f" ] && grep -qxF "$RSB_BEGIN" "$_f"; }; then printf 'sing-box 内存封顶：没有写入\n'; return 0; fi
    _v=$(sed -n 's/^export GOMEMLIMIT=//p' "$_f" | head -n 1)
    core_discover singbox
    if [ -n "${CF_PID:-}" ] && [ -r "$(env_path "/proc/$CF_PID/environ")" ]; then
        _env=$(tr '\0' '\n' < "$(env_path "/proc/$CF_PID/environ")" 2>/dev/null | sed -n 's/^GOMEMLIMIT=//p' | head -n 1)
        if [ "$_env" = "$_v" ]; then printf 'sing-box 内存封顶：GOMEMLIMIT=%s 已在运行中的 sing-box 生效\n' "$_v"
        else printf 'sing-box 内存封顶：GOMEMLIMIT=%s 已写入 运行中的 sing-box 还没有 (下次启动生效 APM 不自动重启)\n' "$_v"; fi
    else
        printf 'sing-box 内存封顶：GOMEMLIMIT=%s 已写入 (sing-box 下次启动生效)\n' "$_v"
    fi
}
