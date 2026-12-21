#!/bin/sh
# shellcheck shell=sh
# sing-box SOCKS5 上游主动健康监控后台进程
# 由 OpenRC 服务 apm-sbhealth 在 monitor_engine=active 时通过 proxy-manager sing-box health run 启动
# 特点:
#   - 独立于真实代理业务流量与 TUI 会话, 周期经回环 Clash API 对 apm-socks-<name> 执行真实延迟探测
#   - 严格只读观察: 不修改 selector, 不触发未经授权的 DIRECT 回退
#   - 密钥仅通过 stdin 管道传给 nc, 不出现在进程命令行
#   - 与被动监控 (sbhealth-daemon.sh) 严格互斥, 不会同时运行
set -u

R=${APM_SYSROOT:-}
SBH_RUN=$R/run/apm-sbhealth
SB_CONF=$R/etc/sing-box/config.json
SBH_API_HOST=127.0.0.1
SBH_HIST_DIR=$R/var/lib/sing-box/apm-health
SBH_ACTIVE_INTERVAL=${APM_SBH_ACTIVE_INTERVAL:-60}
SBH_ACTIVE_TIMEOUT=${APM_SBH_ACTIVE_TIMEOUT:-5000}
SBH_ACTIVE_FAIL_THRESH=${APM_SBH_ACTIVE_FAIL_THRESH:-2}
SBH_DEFAULT_PROBE_URL="https://www.gstatic.com/generate_204"

mkdir -p -- "$SBH_RUN" "$SBH_HIST_DIR" 2>/dev/null

_sbh_act_url_enc() {
    printf '%s' "$1" | od -An -v -tx1 | LC_ALL=C awk '
        BEGIN { hex = "0123456789abcdef" }
        function hv(c, p) { p = index(hex, tolower(c)); return p > 0 ? p - 1 : -1 }
        {
            for (i = 1; i <= NF; i++) {
                h = $i
                c = hv(substr(h, 1, 1)) * 16 + hv(substr(h, 2, 1))
                if (c < 0) continue
                if ((c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 45 || c == 46 || c == 95 || c == 126) {
                    printf "%c", c
                } else {
                    printf "%%%s", toupper(h)
                }
            }
        }' 2>/dev/null || printf '%s' "$1"
}

_sbh_act_probe_once() { # port secret tag url timeout_ms -> stdout HTTP response
    local _p _s _t _u _to _eu _wsec
    _p=$1; _s=$2; _t=$3; _u=$4; _to=$5
    _eu=$(_sbh_act_url_enc "$_u")
    if [ -n "${APM_SBH_ACTIVE_HTTP_CMD:-}" ]; then
        "$APM_SBH_ACTIVE_HTTP_CMD" "$_p" "$_t" "$_u" "$_to"
        return $?
    fi
    _wsec=$(( (_to + 999) / 1000 + 2 ))
    [ "$_wsec" -ge 5 ] || _wsec=5
    printf 'GET /proxies/%s/delay?url=%s&timeout=%s HTTP/1.1\r\nHost: %s\r\nAuthorization: Bearer %s\r\nConnection: close\r\n\r\n' \
        "$_t" "$_eu" "$_to" "$SBH_API_HOST" "$_s" | nc -w "$_wsec" "$SBH_API_HOST" "$_p" 2>/dev/null
}

_sbh_act_write_state() { # tag state reason fails ts [exit_mode]
    local _f _tmp _ex
    _f=$SBH_RUN/$1.state
    _ex=${6:-socks}
    _tmp=$_f.tmp.$$
    {
        printf 'state=%s\n' "$2"
        printf 'reason=%s\n' "$3"
        printf 'fails=%s\n' "$4"
        printf 'ts=%s\n' "$5"
        printf 'exit=%s\n' "$_ex"
        printf 'engine=active\n'
    } > "$_tmp" && mv -f -- "$_tmp" "$_f"
}

_sbh_act_fo_on() { # profile_name -> 0 if explicitly authorized for failover
    [ -r "$SBH_RUN/profiles" ] || return 1
    awk -v n="$1" '$1==n && $2=="on" && $4=="fo" { found=1 } END { exit found ? 0 : 1 }' "$SBH_RUN/profiles" 2>/dev/null
}

_sbh_act_failover() { # switch|reset port secret tag -> 0 on success
    local _cmd _p _s _t _fo_sh
    _cmd=$1; _p=$2; _s=$3; _t=$4
    if [ -n "${APM_SBH_ACTIVE_FAILOVER_CMD:-}" ]; then
        "$APM_SBH_ACTIVE_FAILOVER_CMD" "$_cmd" "$_t"
        return $?
    fi
    _fo_sh=${APM_HOME:-/usr/local/lib/alpine-proxy-manager/current}/lib/sbhealth-failover.sh
    [ -r "$_fo_sh" ] || return 1
    SBH_API_PORT=$_p SBH_API_SECRET=$_s SBH_DIR=$SBH_RUN sh "$_fo_sh" "$_cmd" "$_t"
}

_sbh_act_update_hist() { # name kind ts (fault|recovery)
    local _hf _tmp _fault _rec
    _hf=$SBH_HIST_DIR/$1.hist
    _fault=$(sed -n 's/^last_fault=//p' "$_hf" 2>/dev/null | head -n 1)
    _rec=$(sed -n 's/^last_recovery=//p' "$_hf" 2>/dev/null | head -n 1)
    if [ "$2" = fault ]; then _fault=$3; else _rec=$3; fi
    _tmp=$_hf.tmp.$$
    printf 'schema=1\nlast_fault=%s\nlast_recovery=%s\n' "${_fault:-}" "${_rec:-}" > "$_tmp" && mv -f -- "$_tmp" "$_hf"
}

_sbh_act_tags() { # config.json -> list of profile names (excluding off entries in profiles)
    local _tags _off _n
    _tags=$(sed -n 's/.*"tag": *"apm-socks-\([^"]*\)".*/\1/p' "$SB_CONF" 2>/dev/null | sort -u)
    _off=$(awk '$2=="off"{print $1}' "$SBH_RUN/profiles" 2>/dev/null)
    for _n in $_tags; do
        case " $_off " in *" $_n "*) continue ;; esac
        printf '%s\n' "$_n"
    done
}

sbh_active_sweep() { # 单轮主动探测 (供常驻循环与测试直接复用)
    local _port _sec _url _n _tag _resp _now _sf _prev _fails _newst _reason
    _port=$(sed -n 's/.*"external_controller": *"127\.0\.0\.1:\([0-9][0-9]*\)".*/\1/p' "$SB_CONF" 2>/dev/null | head -n 1)
    _sec=$(sed -n 's/.*"secret": *"\([0-9a-f]*\)".*/\1/p' "$SB_CONF" 2>/dev/null | head -n 1)
    if [ -z "$_port" ] || [ -z "$_sec" ]; then
        return 1
    fi
    _url=$(head -n 1 "$SBH_RUN/probe_url" 2>/dev/null)
    [ -n "$_url" ] || _url=$SBH_DEFAULT_PROBE_URL
    _now=$(date +%s)
    printf '%s\n' "$_now" > "$SBH_RUN/connected"
    printf 'active\n' > "$SBH_RUN/engine"
    for _n in $(_sbh_act_tags); do
        _tag="apm-socks-$_n"
        _sf=$SBH_RUN/$_tag.state
        _prev=$(sed -n 's/^state=//p' "$_sf" 2>/dev/null | head -n 1)
        _fails=$(sed -n 's/^fails=//p' "$_sf" 2>/dev/null | head -n 1)
        _exit=$(sed -n 's/^exit=//p' "$_sf" 2>/dev/null | head -n 1)
        [ -n "${_exit:-}" ] || _exit=socks
        case ${_fails:-} in ''|*[!0-9]*) _fails=0 ;; esac
        _resp=$(_sbh_act_probe_once "$_port" "$_sec" "$_tag" "$_url" "$SBH_ACTIVE_TIMEOUT")
        if printf '%s' "$_resp" | head -n 1 | grep -q ' 200 ' && printf '%s' "$_resp" | grep -Eq '"delay":[[:space:]]*[0-9]+'; then
            if [ "$_exit" = direct ]; then
                if _sbh_act_failover reset "$_port" "$_sec" "$_tag"; then
                    _exit=socks
                fi
            fi
            if [ "$_prev" = unhealthy ] || [ "$_prev" = degraded ]; then
                _sbh_act_update_hist "$_n" recovery "$_now"
            fi
            _sbh_act_write_state "$_tag" healthy ok 0 "$_now" "$_exit"
        else
            _fails=$((_fails + 1))
            if [ "$_fails" -ge "$SBH_ACTIVE_FAIL_THRESH" ]; then
                _newst=unhealthy
                _reason=probe_failed
                if [ "$_prev" != unhealthy ]; then
                    _sbh_act_update_hist "$_n" fault "$_now"
                fi
                if [ "$_exit" != direct ] && _sbh_act_fo_on "$_n"; then
                    if _sbh_act_failover switch "$_port" "$_sec" "$_tag"; then
                        _exit=direct
                    fi
                fi
            else
                _newst=degraded
                _reason=probe_failed
            fi
            _sbh_act_write_state "$_tag" "$_newst" "$_reason" "$_fails" "$_now" "$_exit"
        fi
    done
    return 0
}

sbh_active_reset_all() {
    local _port _sec _sf _tag _ex
    _port=$(sed -n 's/.*"external_controller": *"127\.0\.0\.1:\([0-9][0-9]*\)".*/\1/p' "$SB_CONF" 2>/dev/null | head -n 1)
    _sec=$(sed -n 's/.*"secret": *"\([0-9a-f]*\)".*/\1/p' "$SB_CONF" 2>/dev/null | head -n 1)
    [ -n "$_port" ] && [ -n "$_sec" ] || return 0
    for _sf in "$SBH_RUN"/apm-socks-*.state; do
        [ -f "$_sf" ] || continue
        _ex=$(sed -n 's/^exit=//p' "$_sf" 2>/dev/null | head -n 1)
        if [ "$_ex" = direct ]; then
            _tag=${_sf##*/}; _tag=${_tag%.state}
            _sbh_act_failover reset "$_port" "$_sec" "$_tag" >/dev/null 2>&1 || :
        fi
    done
}

sbh_active_run() {
    _sbh_spid=
    trap '[ -z "${_sbh_spid:-}" ] || kill "$_sbh_spid" 2>/dev/null || :; sbh_active_reset_all || :; rm -f -- "$SBH_RUN/daemon.pid" "$SBH_RUN/connected" "$SBH_RUN/engine"; exit 0' TERM INT EXIT
    printf '%s\n' "$$" > "$SBH_RUN/daemon.pid" || { printf "无法写入 %s\n" "$SBH_RUN" >&2; exit 1; }
    printf 'active\n' > "$SBH_RUN/engine"
    while :; do
        sbh_active_sweep || :
        sleep "$SBH_ACTIVE_INTERVAL" &
        _sbh_spid=$!
        wait "$_sbh_spid" 2>/dev/null || :
        _sbh_spid=
    done
}

# 允许测试通过环境变量 APM_SBH_ACTIVE_ONCE=1 执行单轮探测后退出
if [ "${APM_SBH_ACTIVE_ONCE:-0}" = 1 ]; then
    sbh_active_sweep
    exit $?
fi

sbh_active_run
