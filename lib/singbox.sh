# shellcheck shell=sh
# sing-box Managed Core 与 Protocol Instance (AnyTLS, Hysteria2)
#
# 与 Snell Managed Core 使用同一套已验证的模式 (归属元数据, 事务, 回滚, 卸载与 purge),
# 复用 lib/snell.sh 里的通用工具 (_snell_tool _snell_run _snell_chown _snell_lock _snell_fetch ...)
#
# 分层
#   Core            二进制, 版本, OpenRC, 配置根, 生命周期, 更新, 日志, 归属, check
#   Protocol Instance  /etc/alpine-proxy-manager/instances/<id>.conf 是实例的唯一来源,
#                      /etc/sing-box/config.json 由实例生成, 不手工编辑
#
# 安全原则 (与 Snell 一致)
#   - 只管理自己安装的 sing-box, External 与归属不明的部署一律拒绝写操作, 不执行 233boy 管理脚本
#   - 元数据最后写入, 之前失败完整回滚, 元数据与发现输出不含密码
#   - 配置变更: 生成候选, 官方 sing-box check, 备份, 原子替换, 重启并验证, 失败恢复
#   - 更新前必须用新二进制对当前配置执行 check, 不兼容就拒绝升级
#
# 退出码: 0 成功, 1 失败, 2 用法错误, 3 未实现, 4 被拒绝

# 默认 release 的单一来源
# 默认 Core 按首次安装时的实际有效内存分档 (D176 维护者 2026-12-02 决定)
#   有效内存低于 120 MiB (按字节比较 125829120) 默认 v1.13.21
#   有效内存达到 120 MiB 及以上 默认 v1.14.6
#   阈值取 120 MiB 而不是 128 MiB 是为了容纳商家十进制 MB 与系统二进制 MiB 的差异 标称 128 MB 的机器实际约 122 MiB 应使用 v1.14.6
#   这个阈值只决定 Core 的默认版本 与资源管理的自动启用策略 (60 MiB 以上 128 MiB 以下) 是两个独立的定义 不共用常量
#   无法确定有效内存时按低档处理 (v1.13.21) 并在输出里说明
# 只在首次安装 (sing-box install 没有 --release) 时使用 任何档位都可以用 --release 手动选择其他兼容版本
# sing-box update 不带版本号时保持当前 release (只刷新) 绝不按内存档位自动替换已有 Core APM 自身更新也不触碰 Core
# Core 版本选择与资源管理模式选择相互独立 互不影响
SINGBOX_DEFAULT_RELEASE_LOW="v1.13.21"
SINGBOX_DEFAULT_RELEASE_HIGH="v1.14.6"
SINGBOX_DEFAULT_TIER_BYTES=125829120
SINGBOX_DL_BASE_DEFAULT="https://github.com/SagerNet/sing-box/releases/download"
SINGBOX_API_BASE_DEFAULT="https://api.github.com/repos/SagerNet/sing-box/releases/tags"
SB_USER="sing-box"
SB_GROUP="sing-box"
SB_INIT_MARK="# apm-managed: sing-box"
SB_DEFAULT_SNI="apm.local"
# 磁盘空间下限 (KiB): 压缩包, 解压后的二进制与安装后的二进制最多同时存在
SB_MIN_FREE_KIB=262144

SB_BIN=/usr/local/bin/sing-box
SB_ETC=/etc/sing-box
SB_CONF=/etc/sing-box/config.json
SB_TLS_DIR=/etc/sing-box/tls
SB_INIT=/etc/init.d/sing-box
SB_LOG_DIR=/var/log/sing-box
SB_WORK_DIR=/var/lib/sing-box
SB_MARK_FILE=/etc/sing-box/.apm-managed

SB_HEALTH_DIR=

_sb_say() { printf '%s\n' "$*"; }

# 启用或禁用会重新加载整个 sing-box: 还有其他已启用实例时, 在结果里说明它们的连接可能短暂中断 (不是确认步骤)
_sb_reload_note() { # ID 操作前的 Core 状态
    local _c
    [ "$2" = running ] || return 0
    for _c in $(state_list_confs "$(state_instances_dir)"); do
        [ "$(kv_get "$_c" id)" != "$1" ] || continue
        [ "$(kv_get "$_c" enabled)" = true ] || continue
        printf '，sing-box 已重新加载，其他实例的连接可能短暂中断'
        return 0
    done
}

_sb_rc() { _snell_run rc-service sing-box "$1"; }
_sb_user_exists() { grep -q "^$SB_USER:" "$(env_path /etc/passwd)" 2>/dev/null; }
_sb_group_exists() { grep -q "^$SB_GROUP:" "$(env_path /etc/group)" 2>/dev/null; }

# ---- 发布, 校验和 ----

_sb_norm_release() {
    case $1 in
        v*) printf '%s' "$1" ;;
        *) printf 'v%s' "$1" ;;
    esac
}

_sb_valid_release() { printf '%s' "$1" | grep -Eq '^v1\.[0-9]+\.[0-9]+([-.][0-9A-Za-z.]+)?$'; }

_sb_asset_arch() {
    case ${APM_ARCH:-$(uname -m)} in
        x86_64) printf 'amd64' ;;
        aarch64) printf 'arm64' ;;
        *) return 1 ;;
    esac
}

# 已核对过的 release 的 sha256, 来自 GitHub 发布页对应资产的 digest
_sb_known_sha256() {
    case "$1/$2" in
        v1.13.14/amd64) printf 'd5b46de6498427bccfeb87dbafcde4dbefdfe35680020d07d286ad915f0bfb34' ;;
        v1.13.14/arm64) printf 'edec18488af35a93cf8b362063146fdd7b557ef9862710ee77a1f4adb5c70118' ;;
        v1.14.2/amd64) printf '8f6cb4bcf94d2b33c65d52e0d5b142db29a938336f1ff7267f397ac3758fc297' ;;
        v1.14.2/arm64) printf '675297394f9430cebb72b3c48ba8bce0d6f7c750a9d68a8f7f88c515c8255cd1' ;;
        v1.14.6/amd64) printf '002ddb6a750f9de0b4d3b6bfc57e4df1e94a14462754e9f3475ed3d2df95f0ab' ;;
        v1.14.6/arm64) printf '60c04cc75eabc33a5fa4ca48ec2a73b6276be7e2d295615cc16f516efaec0f8a' ;;
        v1.13.21/amd64) printf '8864abb3b72a6b404445a8c25183c79cfa44a80def0d775ac79578e74fb980e7' ;;
        v1.13.21/arm64) printf '5cf4d77d21101a6f20ada0debb8a137dbb380e2c1e503abc33e1d307216fa9c1' ;;
    esac
}

# 期望的 sha256: 环境变量 APM_SB_SHA256, 其次内置表, 最后查询 GitHub 发布页的资产 digest
# 都拿不到时返回失败, 不在没有校验的情况下安装
_sb_expected_sha256() { # TAG ARCH ASSET
    local _h _json
    if [ -n "${APM_SB_SHA256:-}" ]; then
        printf '%s' "$APM_SB_SHA256"
        return 0
    fi
    _h=$(_sb_known_sha256 "$1" "$2")
    if [ -n "$_h" ]; then
        printf '%s' "$_h"
        return 0
    fi
    _snell_ensure_staging || return 1
    _json=$SNELL_STAGING/release.json
    _snell_fetch "${APM_SB_API_BASE:-$SINGBOX_API_BASE_DEFAULT}/$1" "$_json" || return 1
    _h=$(awk -v a="$3" '
        /"name":/ { n = $0; sub(/.*"name": *"/, "", n); sub(/".*/, "", n) }
        /"digest":/ && n == a { d = $0; sub(/.*"digest": *"sha256:/, "", d); sub(/".*/, "", d); print d; exit }' "$_json")
    printf '%s' "$_h" | grep -Eq '^[0-9a-f]{64}$' || return 1
    printf '%s' "$_h"
}

# 磁盘空间: 数据放在磁盘上的 staging, 检查 /var/tmp 与二进制所在目录, df 解析不了时放行
_sb_check_disk() {
    local _d _avail
    for _d in "$(env_path /var/tmp)" "$(dirname "$(env_path "$SB_BIN")")"; do
        while [ ! -d "$_d" ] && [ "$_d" != / ]; do _d=${_d%/*}; [ -n "$_d" ] || _d=/; done
        _avail=$(df -Pk "$_d" 2>/dev/null | awk 'NR == 2 { print $4 }')
        case $_avail in ''|*[!0-9]*) continue ;; esac
        if [ "$_avail" -lt "${APM_SB_MIN_FREE_KIB:-$SB_MIN_FREE_KIB}" ]; then
            apm_err "磁盘空间不足: $_d 可用 ${_avail} KiB, sing-box 安装至少需要 ${APM_SB_MIN_FREE_KIB:-$SB_MIN_FREE_KIB} KiB"
            return 1
        fi
    done
    return 0
}

# 下载, 校验 sha256, 只解压 sing-box 一个文件并立即删除压缩包, 设置 SB_NEW_BIN SB_NEW_REPORTED
_sb_stage_release() {
    local _tag _arch _asset _dir _url _exp _got _member _out
    _tag=$1
    _arch=$(_sb_asset_arch) || { apm_err "当前 CPU 架构没有 sing-box 官方 musl 构建 (支持 amd64, arm64)"; return 1; }
    _snell_ensure_staging || return 1
    _sb_check_disk || return 1
    _asset="sing-box-${_tag#v}-linux-$_arch-musl.tar.gz"
    _dir="sing-box-${_tag#v}-linux-$_arch-musl"
    _url="${APM_SB_DL_BASE:-$SINGBOX_DL_BASE_DEFAULT}/$_tag/$_asset"
    _exp=$(_sb_expected_sha256 "$_tag" "$_arch" "$_asset") || { apm_err "无法确定 $_asset 的 sha256, 拒绝安装 (可设置 APM_SB_SHA256)"; return 1; }
    _snell_say "下载 $_url"
    _snell_fetch "$_url" "$SNELL_STAGING/sb.tar.gz" || { apm_err "下载失败: $_url"; return 1; }
    _got=$(sha256sum "$SNELL_STAGING/sb.tar.gz" | awk '{ print $1 }')
    if [ "$_got" != "$_exp" ]; then
        rm -f -- "$SNELL_STAGING/sb.tar.gz"
        apm_err "sha256 不匹配: 期望 $_exp, 实际 $_got"
        return 1
    fi
    mkdir -p -- "$SNELL_STAGING/x"
    _member="$_dir/sing-box"
    tar -xzf "$SNELL_STAGING/sb.tar.gz" -C "$SNELL_STAGING/x" "$_member" >/dev/null 2>&1
    # 无论成败都立即删除压缩包, 不让它和解压后的二进制同时占用磁盘
    rm -f -- "$SNELL_STAGING/sb.tar.gz"
    SB_NEW_BIN=$SNELL_STAGING/x/$_member
    [ -f "$SB_NEW_BIN" ] || { apm_err "压缩包内没有 $_member 或解压失败"; return 1; }
    [ "$(core_file_kind "$SB_NEW_BIN")" = elf ] || { apm_err "解压出的 sing-box 不是 ELF, 拒绝运行"; return 1; }
    chmod 755 -- "$SB_NEW_BIN"
    # 上游压缩包里记录的 uid 会被 root 解压原样保留 (实测 1001), 必须改为 root, 否则同 uid 的普通用户可以替换 root 会执行的二进制
    _snell_chown root:root "$SB_NEW_BIN" || { apm_err "设置 sing-box 二进制属主失败"; return 1; }
    _out=$(_core_timeout "$SB_NEW_BIN" version 2>&1 | head -n 3)
    SB_NEW_REPORTED=$(printf '%s\n' "$_out" | sed -n 's/^sing-box version \([^ ]*\).*/\1/p' | head -n 1)
    [ -n "$SB_NEW_REPORTED" ] || { apm_err "新的 sing-box 无法执行或没有给出版本"; return 1; }
    if [ "$SB_NEW_REPORTED" != "${_tag#v}" ]; then
        apm_err "二进制自报版本 $SB_NEW_REPORTED 与请求的 release $_tag 不一致"
        return 1
    fi
}

# ---- 实例 (Protocol Instance) ----

_sb_json_safe() { printf '%s' "$1" | grep -Eq '^[][A-Za-z0-9_./:@-]*$'; }

_sb_valid_sni() { printf '%s' "$1" | grep -Eq '^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$'; }

# 支持的协议类型, 内部统一使用规范化的小写名, 不接受别名
# 每个协议在这里登记 传输层 是否需要 TLS 与凭据规格, 再提供校验与 inbound 生成
SB_TYPES="anytls hysteria2 tuic shadowsocks vless"

# VLESS 只支持一种组合: 原生 TCP 加 REALITY 加 xtls-rprx-vision (D196), 不增加其他传输与 flow
# REALITY 不使用证书, 握手目标是一个真实的 TLS 1.3 站点, 默认值只是一个可用的取值, 不是推荐, 可用 --handshake-server 指定
# 握手目标是否可达只在运行时才知道, 添加实例时不联网检查
SB_VLESS_FLOW="xtls-rprx-vision"
SB_REALITY_DEFAULT_HS="www.cloudflare.com"

# Shadowsocks 只支持官方当前版本 (1.13.x 与 1.14.x) 都确认可用且值得支持的现代 AEAD 方法
# 2022 系列要求 base64 编码的固定长度密钥, 传统 AEAD 方法使用普通密码
# 不支持 none rc4-md5 等已不安全或官方不支持的方法, 也不支持 aes-192 与 xchacha 等小众方法
SB_SS_METHODS="2022-blake3-aes-128-gcm 2022-blake3-aes-256-gcm 2022-blake3-chacha20-poly1305 aes-128-gcm aes-256-gcm chacha20-ietf-poly1305"
SB_SS_DEFAULT_METHOD="2022-blake3-aes-128-gcm"
# TUIC 的拥塞控制, 官方确认的取值, 其他值 sing-box 会拒绝
SB_TUIC_CC="cubic new_reno bbr"

_sb_type_valid() {
    local _t
    for _t in $SB_TYPES; do
        [ "$1" = "$_t" ] && return 0
    done
    return 1
}

# 实例 ID 前缀与用户界面显示名
_sb_type_prefix() {
    case $1 in
        anytls) printf 'AnyTLS' ;;
        hysteria2) printf 'Hysteria2' ;;
        tuic) printf 'TUIC' ;;
        shadowsocks) printf 'Shadowsocks' ;;
        vless) printf 'VLESS' ;;
    esac
}

# 协议实际监听的传输层列表, Shadowsocks 的 inbound 同时监听 TCP 与 UDP
# 端口冲突与健康检查对列表里的每个协议分别判断, 纯 TCP 与纯 UDP 的同号端口互不冲突
_sb_type_protos() {
    case $1 in
        anytls|vless) printf 'tcp' ;;
        hysteria2|tuic) printf 'udp' ;;
        shadowsocks) printf 'tcp udp' ;;
    esac
}

# 写进实例文件与界面的传输层名称
_sb_type_transport() {
    case $1 in
        anytls|vless) printf 'tcp' ;;
        hysteria2|tuic) printf 'udp' ;;
        shadowsocks) printf 'tcp+udp' ;;
    esac
}

_sb_type_has_proto() { # TYPE PROTO
    local _p
    for _p in $(_sb_type_protos "$1"); do
        [ "$_p" = "$2" ] && return 0
    done
    return 1
}

# 协议是否需要 TLS, Shadowsocks 不需要, 也就不生成证书
_sb_type_tls() {
    case $1 in
        anytls|hysteria2|tuic) return 0 ;;
        *) return 1 ;;
    esac
}

# VLESS 使用 REALITY, 没有证书, 它的 TLS 参数是握手目标与密钥对, 不走 _sb_type_tls
_sb_type_reality() { [ "$1" = vless ]; }

_sb_proto_label() { case $1 in tcp) printf 'TCP' ;; udp) printf 'UDP' ;; esac; }

_sb_valid_uuid() { printf '%s' "$1" | grep -Eq '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'; }

# 生成标准的 UUID v4: 16 个随机字节, 版本位固定为 4, 变体位取 8 9 a b, 不依赖 uuidgen
_sb_gen_uuid() {
    local _h _v
    _h=$(od -An -N16 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')
    [ "${#_h}" -eq 32 ] || return 1
    case $(printf '%s' "$_h" | cut -c17) in
        0|4|8|c) _v=8 ;;
        1|5|9|d) _v=9 ;;
        2|6|a|e) _v=a ;;
        *) _v=b ;;
    esac
    printf '%s-%s-4%s-%s%s-%s' "$(printf '%s' "$_h" | cut -c1-8)" "$(printf '%s' "$_h" | cut -c9-12)" \
        "$(printf '%s' "$_h" | cut -c14-16)" "$_v" "$(printf '%s' "$_h" | cut -c18-20)" "$(printf '%s' "$_h" | cut -c21-32)"
}

_sb_ss_method_valid() {
    local _m
    for _m in $SB_SS_METHODS; do
        [ "$1" = "$_m" ] && return 0
    done
    return 1
}

_sb_tuic_cc_valid() {
    local _c
    for _c in $SB_TUIC_CC; do
        [ "$1" = "$_c" ] && return 0
    done
    return 1
}

# sing-box 的 psk 规则 (沿用 1.0.0 之前 Snell 与 sing-box 共用的校验 Snell 自己的 PSK 规则在 1.0.0 改为官方 12 到 255 字节 与这里无关)
_sb_valid_psk() { printf '%s' "$1" | grep -Eq '^[A-Za-z0-9_-]{16,128}$'; }

# REALITY 的密钥是 X25519 的 32 字节, 采用无填充的 base64url, 43 个字符, 与官方 generate reality-keypair 的输出一致
_sb_valid_reality_key() { printf '%s' "$1" | grep -Eq '^[A-Za-z0-9_-]{43}$'; }

# short id 是 2 到 16 位偶数长度的小写十六进制 (官方文档允许 0 到 8 字节, 空值表示不校验, APM 不使用空值)
_sb_valid_short_id() { printf '%s' "$1" | grep -Eq '^([0-9a-f]{2}){1,8}$'; }

_sb_gen_short_id() { # 8 字节随机, 16 个十六进制字符
    local _h
    _h=$(od -An -N8 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')
    _sb_valid_short_id "$_h" || return 1
    printf '%s' "$_h"
}

# 握手目标: 主机名或 IPv4 (不接受 IPv6 与带端口的写法, 端口单独设置)
_sb_valid_hs_host() { printf '%s' "$1" | grep -Eq '^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$'; }

# 通过已确认为 ELF 的 sing-box 生成 REALITY 密钥对, 成功时输出两行 私钥 与 公钥 (不经过日志, 不写文件)
_sb_gen_reality_keypair() {
    local _bin _out _priv _pub
    _bin=$(core_trusted_binary singbox) || { apm_err "没有已确认的 sing-box 可用于生成 REALITY 密钥"; return 1; }
    _out=$("$_bin" generate reality-keypair 2>/dev/null) || { apm_err "生成 REALITY 密钥失败"; return 1; }
    _priv=$(printf '%s\n' "$_out" | sed -n 's/^PrivateKey: //p' | head -n 1)
    _pub=$(printf '%s\n' "$_out" | sed -n 's/^PublicKey: //p' | head -n 1)
    if ! { _sb_valid_reality_key "$_priv" && _sb_valid_reality_key "$_pub"; }; then
        apm_err "sing-box 输出的 REALITY 密钥格式不符合预期"
        return 1
    fi
    printf '%s\n%s\n' "$_priv" "$_pub"
}

# 用官方 sing-box 离线核对 REALITY 私钥与公钥是否配对, 不自己实现任何密码学 (官方没有推导公钥的命令)
# 做法: 临时起一个 sing-box (REALITY 服务端 用待核对的私钥 加一个本机 TLS 1.3 握手目标 加一个接收端口),
#       再用 sing-box tools connect 以待核对的公钥作为客户端发起一次真实的 REALITY 握手, 全部在 127.0.0.1, 几秒钟, 不联网
# 配对错误时客户端在握手阶段就失败 (x509 certificate signed by unknown authority)
# 返回 0 配对 1 不配对 2 无法核对 (原因写到标准输出)
# 额外进程会临时占用内存 (两个 sing-box), 可用内存低于阈值 (默认 96 MiB APM_SB_PAIR_MINAVAIL_KIB 可调) 时不做 返回 2 绝不为了核对把小内存机器逼到 OOM
_sb_reality_pair_check() { # PRIVATE PUBLIC
    local _bin _w _a _p1 _p2 _p3 _try _uu _srv _rc _out _need
    # 仅测试用: 模拟的 Core 不能真的握手, APM_SB_PAIR_FORCE=ok 或 mismatch 直接给出结果 生产环境不设置
    case ${APM_SB_PAIR_FORCE:-} in ok) return 0 ;; mismatch) return 1 ;; unverified) printf '测试: 不核对'; return 2 ;; esac
    _bin=$(core_trusted_binary singbox 2>/dev/null) || { printf '没有已确认的 sing-box 可用于核对'; return 2; }
    _need=${APM_SB_PAIR_MINAVAIL_KIB:-98304}
    if [ "$_need" -gt 0 ]; then
        _a=$(awk '/^MemAvailable:/ { print $2; exit }' "$(env_path /proc/meminfo)" 2>/dev/null)
        if [ -z "$_a" ] || [ "$_a" -lt "$_need" ]; then
            printf '可用内存不足 (需要至少 %s KiB, 当前 %s KiB), 为避免内存压力没有做核对' "$_need" "${_a:-未知}"
            return 2
        fi
    fi
    _snell_ensure_staging || { printf '无法创建临时目录'; return 2; }
    _w=$SNELL_STAGING/pair
    if ! { mkdir -p -- "$_w" && chmod 700 -- "$_w"; }; then printf '无法创建临时目录'; return 2; fi
    _try=0
    while [ "$_try" -lt 20 ]; do
        _p1=$((41000 + $(od -An -N2 -tu2 /dev/urandom | tr -d ' \n') % 18000))
        _p2=$((_p1 + 1))
        _p3=$((_p1 + 2))
        if ! _sb_port_busy tcp "$_p1" 127.0.0.1 && ! _sb_port_busy tcp "$_p2" 127.0.0.1 && ! _sb_port_busy tcp "$_p3" 127.0.0.1; then break; fi
        _try=$((_try + 1))
    done
    [ "$_try" -lt 20 ] || { printf '找不到空闲的临时端口'; return 2; }
    ( umask 077; "$_bin" generate tls-keypair pair.local -m 1 > "$_w/kp.pem" 2>/dev/null ) || { printf '生成临时证书失败'; return 2; }
    awk '/BEGIN PRIVATE KEY/,/END PRIVATE KEY/' "$_w/kp.pem" > "$_w/t.key"
    awk '/BEGIN CERTIFICATE/,/END CERTIFICATE/' "$_w/kp.pem" > "$_w/t.crt"
    _uu=$(_sb_gen_uuid) || { printf '生成临时 UUID 失败'; return 2; }
    ( umask 077
      printf '{"log":{"level":"error"},"inbounds":[{"type":"vless","tag":"v","listen":"127.0.0.1","listen_port":%s,"users":[{"uuid":"%s","flow":"xtls-rprx-vision"}],"tls":{"enabled":true,"server_name":"pair.local","reality":{"enabled":true,"handshake":{"server":"127.0.0.1","server_port":%s},"private_key":"%s","short_id":["0123abcd"]}}},{"type":"trojan","tag":"t","listen":"127.0.0.1","listen_port":%s,"users":[{"password":"pairpairpair0000"}],"tls":{"enabled":true,"certificate_path":"%s","key_path":"%s","server_name":"pair.local"}},{"type":"direct","tag":"sink","listen":"127.0.0.1","listen_port":%s}],"outbounds":[{"type":"direct","tag":"direct"},{"type":"vless","tag":"probe","server":"127.0.0.1","server_port":%s,"uuid":"%s","flow":"xtls-rprx-vision","tls":{"enabled":true,"server_name":"pair.local","utls":{"enabled":true,"fingerprint":"chrome"},"reality":{"enabled":true,"public_key":"%s","short_id":"0123abcd"}}}]}\n' \
          "$_p1" "$_uu" "$_p2" "$1" "$_p2" "$_w/t.crt" "$_w/t.key" "$_p3" "$_p1" "$_uu" "$2" > "$_w/pair.json" ) || { printf '写临时配置失败'; return 2; }
    "$_bin" run -c "$_w/pair.json" > "$_w/srv.log" 2>&1 &
    _srv=$!
    _try=0
    while [ "$_try" -lt 25 ]; do
        _sb_port_busy tcp "$_p1" 127.0.0.1 && break
        kill -0 "$_srv" 2>/dev/null || break
        sleep 0.2
        _try=$((_try + 1))
    done
    if ! _sb_port_busy tcp "$_p1" 127.0.0.1; then
        kill "$_srv" 2>/dev/null
        wait "$_srv" 2>/dev/null
        rm -rf -- "$_w"
        printf '临时的 sing-box 没有启动 (%s)' "$(tail -n 1 "$_w/srv.log" 2>/dev/null | cut -c1-120)"
        return 2
    fi
    # 5 秒内握手成功后连接会一直保持, 超时退出码 124 就是配对成功 握手失败会立刻以 1 退出
    { _out=$(timeout 5 "$_bin" tools connect "127.0.0.1:$_p3" -c "$_w/pair.json" -o probe < /dev/null 2>&1); _rc=$?; } 2>/dev/null
    kill "$_srv" 2>/dev/null
    wait "$_srv" 2>/dev/null
    rm -rf -- "$_w"
    case $_rc in
        # 超时终止 coreutils 的 timeout 返回 124 Alpine 的 busybox timeout 返回 143 (128 加 SIGTERM) 都表示握手成功后连接一直保持
        124|143|0) return 0 ;;
        *)
            if printf '%s' "$_out" | grep -q 'unknown authority'; then return 1; fi
            printf '核对没有得到明确结果 (退出码 %s)' "$_rc"
            return 2
            ;;
    esac
}

# 凭据规格: psk 为 16 到 128 位字母数字或 _ -, b64:N 为 base64 编码的 N 字节密钥
# 只有 Shadowsocks 的 2022 方法使用 b64, 规格取决于协议与 method, 不同 method 的密钥格式不通用
_sb_secret_kind() { # TYPE METHOD
    case $1 in
        shadowsocks)
            case $2 in
                2022-blake3-aes-128-gcm) printf 'b64:16' ;;
                2022-*) printf 'b64:32' ;;
                *) printf 'psk' ;;
            esac
            ;;
        *) printf 'psk' ;;
    esac
}

# base64 密钥必须是带填充的标准编码, 长度精确, 解码后字节数精确
_sb_valid_b64key() { # VALUE BYTES
    local _len
    _len=$(( (($2 + 2) / 3) * 4 ))
    printf '%s' "$1" | grep -Eq '^[A-Za-z0-9+/]+={0,2}$' || return 1
    [ "${#1}" -eq "$_len" ] || return 1
    [ "$(printf '%s' "$1" | base64 -d 2>/dev/null | wc -c | tr -d ' ')" = "$2" ]
}

_sb_valid_secret() { # KIND VALUE
    case $1 in
        psk) _sb_valid_psk "$2" ;;
        b64:*) _sb_valid_b64key "$2" "${1#b64:}" ;;
        *) return 1 ;;
    esac
}

_sb_gen_secret() { # KIND
    local _k
    case $1 in
        psk) _snell_gen_psk ;;
        b64:*)
            _k=$(head -c "${1#b64:}" /dev/urandom 2>/dev/null | base64 | tr -d '\n')
            _sb_valid_b64key "$_k" "${1#b64:}" || return 1
            printf '%s' "$_k"
            ;;
        *) return 1 ;;
    esac
}

_sb_secret_hint() { # KIND
    case $1 in
        psk) printf '16 到 128 位字母数字或 _ -' ;;
        b64:16) printf 'base64 编码的 16 字节密钥, 24 个字符' ;;
        b64:32) printf 'base64 编码的 32 字节密钥, 44 个字符' ;;
    esac
}

# 实例校验: 通用模型校验加协议专有字段, 各协议的凭据字段由自己定义
# anytls 与 hysteria2 是 password, tuic 是 uuid 加 password, shadowsocks 是 method 加按 method 决定格式的密钥
sb_instance_validate() {
    local _f _rc _v _t _m
    _f=$1
    _rc=0
    instance_validate "$_f" || _rc=1
    _t=$(kv_get "$_f" type)
    if ! _sb_type_valid "$_t"; then
        apm_err "$_f: sing-box 目前只支持 $SB_TYPES 实例"
        return 1
    fi
    _v=$(kv_get "$_f" listen_port)
    _snell_valid_port "$_v" || { apm_err "$_f: listen_port 需要 1025 到 65535"; _rc=1; }
    if _sb_type_tls "$_t"; then
        _v=$(kv_get "$_f" tls.server_name)
        _sb_valid_sni "$_v" || { apm_err "$_f: tls.server_name 无效"; _rc=1; }
        for _v in tls.certificate_path tls.key_path; do
            case $(kv_get "$_f" "$_v") in
                /*) _sb_json_safe "$(kv_get "$_f" "$_v")" || { apm_err "$_f: $_v 含有不允许的字符"; _rc=1; } ;;
                *) apm_err "$_f: $_v 必须是绝对路径"; _rc=1 ;;
            esac
        done
    fi
    case $_t in
        anytls|hysteria2)
            _sb_valid_psk "$(kv_get "$_f" credential.password)" || { apm_err "$_f: credential.password 无效 ($(_sb_secret_hint psk))"; _rc=1; }
            ;;
        tuic)
            _sb_valid_uuid "$(kv_get "$_f" credential.uuid)" || { apm_err "$_f: credential.uuid 不是有效的 UUID"; _rc=1; }
            _sb_valid_psk "$(kv_get "$_f" credential.password)" || { apm_err "$_f: credential.password 无效 ($(_sb_secret_hint psk))"; _rc=1; }
            _v=$(kv_get "$_f" transport.congestion_control)
            if [ -n "$_v" ]; then
                _sb_tuic_cc_valid "$_v" || { apm_err "$_f: transport.congestion_control 不在允许的取值内 ($SB_TUIC_CC)"; _rc=1; }
            fi
            ;;
        vless)
            _sb_valid_uuid "$(kv_get "$_f" credential.uuid)" || { apm_err "$_f: credential.uuid 不是有效的 UUID"; _rc=1; }
            _sb_valid_reality_key "$(kv_get "$_f" credential.private_key)" || { apm_err "$_f: credential.private_key 无效 (需要 43 个字符的 base64url)"; _rc=1; }
            _sb_valid_reality_key "$(kv_get "$_f" tls.reality_public_key)" || { apm_err "$_f: tls.reality_public_key 无效 (需要 43 个字符的 base64url)"; _rc=1; }
            _sb_valid_short_id "$(kv_get "$_f" tls.reality_short_id)" || { apm_err "$_f: tls.reality_short_id 无效 (需要 2 到 16 位偶数长度的小写十六进制)"; _rc=1; }
            _sb_valid_hs_host "$(kv_get "$_f" tls.handshake_server)" || { apm_err "$_f: tls.handshake_server 无效"; _rc=1; }
            is_port "$(kv_get "$_f" tls.handshake_port)" || { apm_err "$_f: tls.handshake_port 无效"; _rc=1; }
            _sb_valid_sni "$(kv_get "$_f" tls.server_name)" || { apm_err "$_f: tls.server_name 无效"; _rc=1; }
            [ "$(kv_get "$_f" transport.flow)" = "$SB_VLESS_FLOW" ] || { apm_err "$_f: transport.flow 只能是 $SB_VLESS_FLOW"; _rc=1; }
            [ "$(kv_get "$_f" tls.mode)" = reality ] || { apm_err "$_f: tls.mode 必须是 reality"; _rc=1; }
            kv_keys "$_f" | grep -qx public.sni && { apm_err "$_f: vless 的客户端 TLS 服务名必须与服务端一致, 不允许 public.sni"; _rc=1; }
            ;;
        shadowsocks)
            _m=$(kv_get "$_f" credential.method)
            if _sb_ss_method_valid "$_m"; then
                _sb_valid_secret "$(_sb_secret_kind shadowsocks "$_m")" "$(kv_get "$_f" credential.password)" \
                    || { apm_err "$_f: credential.password 不符合 method $_m 的要求 ($(_sb_secret_hint "$(_sb_secret_kind shadowsocks "$_m")"))"; _rc=1; }
            else
                apm_err "$_f: credential.method 不在允许的取值内 ($SB_SS_METHODS)"
                _rc=1
            fi
            ;;
    esac
    _sb_policy_check "$_f" || _rc=1
    client_endpoint_check "$_f" || _rc=1
    if kv_keys "$_f" | grep -qx egress_socks && [ -z "$(kv_get "$_f" egress_socks)" ]; then
        apm_err "$_f: egress_socks 为空"
        _rc=1
    fi
    return "$_rc"
}

# 一个 inbound 的 JSON, 各协议自己的结构, 已有协议的输出保持逐字节不变
# anytls 与 hysteria2: users 里一个 password, tls 里证书与私钥路径, Hysteria2 的带宽与 masquerade 可选 v1 不配置
# tuic: users 里 uuid 加 password, 可选 congestion_control, tls
# shadowsocks: method 与 password 直接在 inbound 上, 同时监听 TCP 与 UDP, 没有 tls
# vless: users 里 uuid 加 flow, tls 里 REALITY (握手目标 私钥 short_id), 没有证书
_sb_inbound() { # FILE
    local _t
    _t=$(kv_get "$1" type)
    case $_t in
        anytls|hysteria2)
            printf '\n    {\n      "type": "%s",\n      "tag": "%s",\n      "listen": "%s",\n      "listen_port": %s,\n      "users": [\n        {\n          "password": "%s"\n        }\n      ],\n      "tls": {\n        "enabled": true,\n        "certificate_path": "%s",\n        "key_path": "%s"\n      }\n    }' \
                "$_t" "$(kv_get "$1" id)" "$(kv_get "$1" listen)" "$(kv_get "$1" listen_port)" "$(kv_get "$1" credential.password)" \
                "$(kv_get "$1" tls.certificate_path)" "$(kv_get "$1" tls.key_path)"
            ;;
        tuic)
            printf '\n    {\n      "type": "tuic",\n      "tag": "%s",\n      "listen": "%s",\n      "listen_port": %s,\n      "users": [\n        {\n          "uuid": "%s",\n          "password": "%s"\n        }\n      ],\n' \
                "$(kv_get "$1" id)" "$(kv_get "$1" listen)" "$(kv_get "$1" listen_port)" "$(kv_get "$1" credential.uuid)" "$(kv_get "$1" credential.password)"
            if [ -n "$(kv_get "$1" transport.congestion_control)" ]; then
                printf '      "congestion_control": "%s",\n' "$(kv_get "$1" transport.congestion_control)"
            fi
            printf '      "tls": {\n        "enabled": true,\n        "certificate_path": "%s",\n        "key_path": "%s"\n      }\n    }' \
                "$(kv_get "$1" tls.certificate_path)" "$(kv_get "$1" tls.key_path)"
            ;;
        vless)
            printf '\n    {\n      "type": "vless",\n      "tag": "%s",\n      "listen": "%s",\n      "listen_port": %s,\n      "users": [\n        {\n          "uuid": "%s",\n          "flow": "%s"\n        }\n      ],\n      "tls": {\n        "enabled": true,\n        "server_name": "%s",\n        "reality": {\n          "enabled": true,\n          "handshake": {\n            "server": "%s",\n            "server_port": %s\n          },\n          "private_key": "%s",\n          "short_id": ["%s"]\n        }\n      }\n    }' \
                "$(kv_get "$1" id)" "$(kv_get "$1" listen)" "$(kv_get "$1" listen_port)" "$(kv_get "$1" credential.uuid)" "$(kv_get "$1" transport.flow)" \
                "$(kv_get "$1" tls.server_name)" "$(kv_get "$1" tls.handshake_server)" "$(kv_get "$1" tls.handshake_port)" \
                "$(kv_get "$1" credential.private_key)" "$(kv_get "$1" tls.reality_short_id)"
            ;;
        shadowsocks)
            printf '\n    {\n      "type": "shadowsocks",\n      "tag": "%s",\n      "listen": "%s",\n      "listen_port": %s,\n      "method": "%s",\n      "password": "%s"\n    }' \
                "$(kv_get "$1" id)" "$(kv_get "$1" listen)" "$(kv_get "$1" listen_port)" "$(kv_get "$1" credential.method)" "$(kv_get "$1" credential.password)"
            ;;
    esac
}

# ---- 目标访问限制 (Relay Access Policy) ----
# 内部模型沿用 policy.sh 的 relay_access.* 键, 没有任何键就是不限制, 旧实例无需迁移
# 第一版只支持 IPv4 与 [IPv6] 加端口, 不支持域名, 不支持 CIDR 与端口范围

_sb_valid_ipv4_dest() {
    is_ipv4 "$1" || return 1
    ! printf '%s' "$1" | grep -Eq '(^|\.)0[0-9]'
}

# 不带方括号的 IPv6, 小写十六进制, 至多一个 ::, 不接受内嵌 IPv4 与区域标识
_sb_valid_ipv6_dest() {
    awk -v a="$1" 'BEGIN {
        if (a !~ /^[0-9a-f:]+$/ || a ~ /:::/) exit 1
        b = a; c = gsub(/::/, "X", b)
        if (c > 1) exit 1
        if (a ~ /^:/ && a !~ /^::/) exit 1
        if (a ~ /:$/ && a !~ /::$/) exit 1
        k = split(a, g, ":"); ne = 0
        for (i = 1; i <= k; i++) { if (g[i] != "") { ne++; if (length(g[i]) > 4) exit 1 } }
        if (c == 0 && ne != 8) exit 1
        if (c == 1 && ne > 7) exit 1
        exit 0 }'
}

# 把用户输入的 HOST PORT 规范化为 host:port 形式, IPv6 带方括号并转小写
# 成功时在标准输出给出规范形式并返回 0, 失败时在标准输出给出原因并返回 1
# 调用方通常在命令替换里使用, 所以原因必须走标准输出, 不能依赖全局变量
_sb_dest_normalize() { # HOST PORT
    local _h _b
    _h=$1
    is_port "$2" || { printf '端口无效: %s (需要 1 到 65535)' "$2"; return 1; }
    _b=no
    case $_h in
        \[*\]) _h=${_h#\[}; _h=${_h%\]}; _b=yes ;;
    esac
    case $_h in
        *:*)
            _h=$(printf '%s' "$_h" | tr 'A-F' 'a-f')
            _sb_valid_ipv6_dest "$_h" || { printf 'IPv6 地址无效: %s' "$1"; return 1; }
            printf '[%s]:%s' "$_h" "$2"
            ;;
        '') printf '地址为空'; return 1 ;;
        *)
            if [ "$_b" = yes ]; then
                printf '方括号只用于 IPv6 地址: %s' "$1"
                return 1
            elif printf '%s' "$_h" | grep -Eq '^[0-9.]+$'; then
                _sb_valid_ipv4_dest "$_h" || { printf 'IPv4 地址无效: %s' "$1"; return 1; }
                printf '%s:%s' "$_h" "$2"
            else
                printf '目标访问限制第一版只支持 IP 地址, 不支持域名: %s' "$1"
                return 1
            fi
            ;;
    esac
}

# 已存储的 host:port 是否是规范化的 IP 目标
_sb_dest_stored_ok() { # host:port
    local _n
    _n=$(_sb_dest_normalize "${1%:*}" "${1##*:}") || return 1
    [ "$_n" = "$1" ]
}

# SOCKS 服务器地址: IPv4, [IPv6] 或主机名 (域名), 成功时在标准输出给出规范的 host:port, 失败时给出原因
# 这只用于 SOCKS Profile, 目标访问限制仍然只接受 IP 地址
# 主机名由 sing-box 在建立到 SOCKS 服务器的连接时解析, 解析失败连接就失败, 不会回落 DIRECT
# 业务目标的域名不在这里解析, 原样交给 SOCKS 服务器, 由上游解析
_sb_socks_host_normalize() { # HOST PORT
    local _h _l
    _h=$1
    case $_h in
        \[*\]|*:*) _sb_dest_normalize "$1" "$2"; return $? ;;
    esac
    # 只由数字和点组成的一律按 IPv4 校验, 不允许 999.1.1.1 这类数字串被当成主机名
    if printf '%s' "$_h" | grep -Eq '^[0-9.]+$'; then _sb_dest_normalize "$1" "$2"; return $?; fi
    is_port "$2" || { printf '端口无效: %s (需要 1 到 65535)' "$2"; return 1; }
    _l=$(printf '%s' "$_h" | tr '[:upper:]' '[:lower:]')
    # 总长不超过 253, 每段 1 到 63 个字符, 只含字母数字和连字符, 不以连字符开头或结尾, 不接受结尾的点, 末段不能全是数字
    if [ "${#_l}" -gt 253 ] || ! printf '%s' "$_l" | grep -Eq '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$'; then
        printf '主机名无效: %s' "$1"
        return 1
    fi
    if printf '%s' "${_l##*.}" | grep -Eq '^[0-9]+$'; then
        printf '主机名无效 (末段不能是纯数字): %s' "$1"
        return 1
    fi
    printf '%s:%s' "$_l" "$2"
}

# 实例的目标列表, 每行 host:port, 按地址再按端口排序且去重前保持原样 以便校验发现重复
_sb_policy_dests() { # FILE
    policy_destinations "$1" | LC_ALL=C sort -k1,1 -k2,2n | while read -r _h _p; do printf '%s:%s\n' "$_h" "$_p"; done
}

# 实例是否带有任何 relay_access 键, 带有键就必须显式声明 enabled, 否则不能静默当作不限制
_sb_policy_present() { kv_keys "$1" | grep -q '^relay_access\.'; }

# 目标访问限制是否生效 (fail-closed 校验见 _sb_policy_check)
_sb_policy_on() { policy_enabled "$1"; }

# 校验实例的目标访问限制, 任何问题都返回 1, 调用方必须拒绝而不是当作不限制
_sb_policy_check() { # FILE
    local _f _rc _en _d _seen
    _f=$1
    _rc=0
    _sb_policy_present "$_f" || return 0
    policy_validate "$_f" >/dev/null 2>&1 || { policy_validate "$_f" 2>&1 | sed 's/^/  /' >&2; _rc=1; }
    _en=$(kv_get "$_f" relay_access.enabled)
    if [ "$_en" != true ] && [ "$_en" != false ]; then
        apm_err "$_f: 存在 relay_access 配置但 relay_access.enabled 没有显式设为 true 或 false"
        _rc=1
    fi
    _seen=
    for _d in $(_sb_policy_dests "$_f"); do
        if ! _sb_dest_stored_ok "$_d"; then
            apm_err "$_f: relay_access 的目标不是有效的规范化 IP 目标: $_d"
            _rc=1
            continue
        fi
        case " $_seen " in *" $_d "*) apm_err "$_f: relay_access 目标重复: $_d"; _rc=1 ;; esac
        _seen="$_seen $_d"
    done
    return "$_rc"
}

# 一个目标的 route 规则: 命中该实例入站且目标是这个 IP 与端口就走该实例的出口 (direct 或 SOCKS Profile 的出站)
_sb_route_allow_rule() { # TAG host:port [OUTBOUND]
    local _h _p _cidr
    _h=${2%:*}
    _p=${2##*:}
    case $_h in
        \[*\]) _h=${_h#\[}; _h=${_h%\]}; _cidr=$_h/128 ;;
        *) _cidr=$_h/32 ;;
    esac
    printf '\n      {\n        "inbound": ["%s"],\n        "ip_cidr": ["%s"],\n        "port": [%s],\n        "action": "route",\n        "outbound": "%s"\n      }' "$1" "$_cidr" "$_p" "${3:-direct}"
}

# ---- Server SOCKS Egress ----
# SOCKS Profile 是独立对象, 存放在 socks 目录, 一个 Profile 可以被多个实例共享
# 实例用 egress_socks=NAME 显式绑定, 没有这个键就是 DIRECT, 不会自动选择, 不会故障转移, 不会回落 DIRECT
# 与目标访问限制 (relay_access) 互相独立, 组合规则: 先判断目标是否允许, 允许之后走实例自己的出口

SB_SOCKS_TAG_PREFIX=apm-socks-

# SOCKS 用户名与密码: 可打印 ASCII, 首尾不是空格, 1 到 255 字节, 写入 JSON 时转义反斜杠与双引号
_sb_socks_secret_ok() { # VALUE
    [ -n "$1" ] || return 1
    [ "${#1}" -le 255 ] || return 1
    if printf '%s' "$1" | LC_ALL=C grep -q '[^ -~]'; then return 1; fi
    case $1 in ' '*|*' ') return 1 ;; esac
    return 0
}

_sb_jesc() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }

# 实例对应的 SOCKS Profile 目录, 提案目录与正式目录的约定: X/instances 对应 X/socks, X/instances.orig 对应 X/socks.orig
# 其他目录 (测试) 对应 目录.socks, 都不存在时使用正式目录
_sb_socks_for() { # INSTANCES_DIR
    local _s
    case $1 in
        */instances.orig) _s=${1%/instances.orig}/socks.orig ;;
        */instances) _s=${1%/instances}/socks ;;
        *) _s=$1.socks ;;
    esac
    if [ -d "$_s" ]; then printf '%s' "$_s"; else state_socks_dir; fi
}

# SOCKS Profile 校验: 通用模型校验加 sing-box 层的收紧, 接受 IPv4, [IPv6] 地址或主机名 (规范小写)
_sb_socks_check() { # FILE
    local _f _rc _h _p _n _u _w
    _f=$1
    _rc=0
    socks_validate "$_f" || return 1
    _h=$(kv_get "$_f" host)
    _p=$(kv_get "$_f" port)
    _n=$(_sb_socks_host_normalize "$_h" "$_p") || { apm_err "$_f: host 必须是规范的 IPv4, [IPv6] 地址或主机名: $_n"; return 1; }
    [ "${_n%:*}" = "$_h" ] || { apm_err "$_f: host 不是规范形式 (应为 ${_n%:*})"; _rc=1; }
    _u=$(kv_get "$_f" username)
    _w=$(kv_get "$_f" password)
    if [ -n "$_u" ]; then
        _sb_socks_secret_ok "$_u" || { apm_err "$_f: username 无效 (可打印 ASCII, 首尾不是空格, 最长 255 字节)"; _rc=1; }
        _sb_socks_secret_ok "$_w" || { apm_err "$_f: password 无效 (可打印 ASCII, 首尾不是空格, 最长 255 字节)"; _rc=1; }
    fi
    return "$_rc"
}

# 实例的有效出口: 输出 direct, socks:NAME 或 reject, 返回 1 表示绑定异常 (调用方必须整体拒绝, 绝不当作 direct)
#   没有 egress_socks 键 direct
#   指向存在且有效且启用的 Profile socks:NAME
#   指向存在且有效但被禁用的 Profile reject, 保留绑定, 重新启用后自动恢复
#   键存在但为空, Profile 不存在或无效 返回 1
_sb_egress_effective() { # INSTANCE_FILE SOCKS_DIR
    local _n _pf
    kv_keys "$1" | grep -qx egress_socks || { printf 'direct'; return 0; }
    _n=$(kv_get "$1" egress_socks)
    is_ident "$_n" || return 1
    _pf=$2/$_n.conf
    [ -f "$_pf" ] || return 1
    _sb_socks_check "$_pf" >/dev/null 2>&1 || return 1
    if [ "$(kv_get "$_pf" enabled)" = true ]; then printf 'socks:%s' "$_n"; else printf 'reject'; fi
}

# 全部启用实例的 route.rules 内容, 没有则输出为空
# 每个实例按 (目标访问限制, 出口) 组合生成, 规则只按入站 tag 匹配, 实例之间互不影响:
#   不限制加 direct  不生成规则
#   allowlist 加 direct  允许目标 direct, 再一条该入站的 reject
#   不限制加 SOCKS  一条该入站走 SOCKS 出站的规则
#   allowlist 加 SOCKS  允许目标走 SOCKS 出站, 再一条该入站的 reject
#   绑定的 Profile 被禁用  只有一条该入站的 reject, 绝不 direct
# 任何实例的限制或绑定异常都返回 1
_sb_route_rules() { # INSTANCES_DIR
    local _f _tag _d _first _sd _eff _out _pol
    _first=1
    _sd=$(_sb_socks_for "$1")
    for _f in $(state_list_confs "$1"); do
        [ "$(kv_get "$_f" enabled)" = true ] || continue
        _sb_type_valid "$(kv_get "$_f" type)" || continue
        _tag=$(kv_get "$_f" id)
        _eff=$(_sb_egress_effective "$_f" "$_sd") || { apm_err "$_f: egress_socks 指向的 SOCKS Profile 不存在或配置异常, 拒绝生成配置"; return 1; }
        _pol=0
        if _sb_policy_present "$_f"; then
            _sb_policy_check "$_f" || return 1
            _sb_policy_on "$_f" && _pol=1
        fi
        case $_eff in
            reject)
                [ "$_first" = 1 ] || printf ','
                _first=0
                printf '\n      {\n        "inbound": ["%s"],\n        "action": "reject"\n      }' "$_tag"
                continue
                ;;
            socks:*)
                # 已授权自动故障切换且监控生效的 Profile 走 selector (默认 SOCKS5, 只有确认故障后才临时切到 direct), 其余保持直接走 SOCKS5 出站
                if sbh_failover_effective "${_eff#socks:}"; then _out=apm-sel-${_eff#socks:}; else _out=$SB_SOCKS_TAG_PREFIX${_eff#socks:}; fi
                ;;
            *) _out=direct ;;
        esac
        if [ "$_pol" = 1 ]; then
            for _d in $(_sb_policy_dests "$_f"); do
                [ "$_first" = 1 ] || printf ','
                _first=0
                _sb_route_allow_rule "$_tag" "$_d" "$_out"
            done
            [ "$_first" = 1 ] || printf ','
            _first=0
            printf '\n      {\n        "inbound": ["%s"],\n        "action": "reject"\n      }' "$_tag"
        elif [ "$_out" != direct ]; then
            [ "$_first" = 1 ] || printf ','
            _first=0
            printf '\n      {\n        "inbound": ["%s"],\n        "action": "route",\n        "outbound": "%s"\n      }' "$_tag" "$_out"
        fi
    done
}

# 被启用实例使用且自身启用的 SOCKS Profile 的出站, 每个 Profile 只生成一次, 按名称排序, 没有则输出为空
# 没有被使用的 Profile 不进入运行配置, 创建与修改它们不影响 sing-box
_sb_socks_outbounds() { # INSTANCES_DIR
    local _f _sd _eff _n _pf _h _u _names
    _sd=$(_sb_socks_for "$1")
    _names=
    for _f in $(state_list_confs "$1"); do
        [ "$(kv_get "$_f" enabled)" = true ] || continue
        _sb_type_valid "$(kv_get "$_f" type)" || continue
        _eff=$(_sb_egress_effective "$_f" "$_sd") || return 1
        case $_eff in socks:*) _names="$_names
${_eff#socks:}" ;; esac
    done
    for _n in $(printf '%s\n' "$_names" | LC_ALL=C sort -u); do
        _pf=$_sd/$_n.conf
        _h=$(kv_get "$_pf" host)
        _h=${_h#\[}
        _h=${_h%\]}
        printf ',\n    {\n      "type": "socks",\n      "tag": "%s%s",\n      "server": "%s",\n      "server_port": %s,\n      "version": "5"' "$SB_SOCKS_TAG_PREFIX" "$_n" "$_h" "$(kv_get "$_pf" port)"
        _u=$(kv_get "$_pf" username)
        if [ -n "$_u" ]; then
            printf ',\n      "username": "%s",\n      "password": "%s"' "$(_sb_jesc "$_u")" "$(_sb_jesc "$(kv_get "$_pf" password)")"
        fi
        printf '\n    }'
        if sbh_failover_effective "$_n"; then
            printf ',\n    {\n      "type": "selector",\n      "tag": "apm-sel-%s",\n      "outbounds": ["%s%s", "direct"],\n      "default": "%s%s",\n      "interrupt_exist_connections": false\n    }' "$_n" "$SB_SOCKS_TAG_PREFIX" "$_n" "$SB_SOCKS_TAG_PREFIX" "$_n"
        fi
    done
}

# 降级保护: 实例目录里有本版本不认识的类型 (例如更新的 APM 创建的新协议实例) 时 拒绝一切会重新生成配置的写操作
# 否则 重新生成的 config.json 会静默丢弃这些入站 实例文件还在 服务却已经不再监听 (旧版本实测 见技术文档仓库)
# 出路 升级 APM 到认识该类型的版本 或者用 sing-box delete 实例ID 删除这些实例 (删到没有不认识的类型后写操作恢复)
_sb_unknown_types() { # INSTANCES_DIR  输出 实例ID:类型 每行一个
    local _f _t
    for _f in $(state_list_confs "$1"); do
        _t=$(kv_get "$_f" type)
        _sb_type_valid "$_t" && continue
        printf '%s:%s\n' "$(kv_get "$_f" id)" "${_t:-空}"
    done
}
_sb_refuse_unknown_types() { # INSTANCES_DIR
    local _u
    _u=$(_sb_unknown_types "$1")
    [ -z "$_u" ] && return 0
    apm_err "拒绝写入 sing-box 配置: 存在本版本 ($(apm_version)) 不认识的实例类型, 重新生成配置会静默丢弃它们"
    printf '%s\n' "$_u" | sed 's/^/  实例 /; s/:/ 类型 /' >&2
    apm_err "请升级 APM 到认识这些类型的版本, 或用 sing-box delete 实例ID 删除这些实例"
    return 1
}

# experimental 段 clash_api (SOCKS5 健康监控) 与 debug (资源管理 GC 辅助 只绑定回环 用户启用后才有) 合并到同一个对象
# 两者都没有时输出为空 配置与没有这些功能时逐字节相同
_sb_experimental() { # SOCKS_OUTBOUNDS_TEXT
    local _c _d _tail
    _c=$(_sbh_experimental "$1")
    _d=
    if command -v resource_debug_listen >/dev/null 2>&1; then _d=$(resource_debug_listen 2>/dev/null) || _d=; fi
    if [ -z "$_d" ]; then printf '%s' "$_c"; return 0; fi
    if [ -z "$_c" ]; then
        printf ',\n  "experimental": {\n    "debug": {\n      "listen": "%s"\n    }\n  }' "$_d"
        return 0
    fi
    _tail=$(printf '\n  }')
    printf '%s,\n    "debug": {\n      "listen": "%s"\n    }%s' "${_c%"$_tail"}" "$_d" "$_tail"
}

# 由当前实例重新生成配置并写入 官方 check 通过才替换 不重启也不重新加载 sing-box (下次启动时生效)
sb_write_config_norestart() {
    [ -f "$(env_path "$SB_CONF")" ] || return 0
    _sb_commit_instances "$(state_instances_dir)" stopped
}

# 由实例目录生成完整的 sing-box 配置到标准输出, 只包含启用的实例, 按实例 ID 排序, 输出稳定
# 没有任何实例开启目标访问限制且没有任何实例绑定 SOCKS 出口时不输出 route 与额外出站, 配置与没有这些功能时逐字节相同
# 任何实例的限制或出口绑定无效都整体失败, 绝不退回不限制或 direct
sb_generate_config() { # INSTANCES_DIR
    local _f _first _rules _obs _exp
    _sb_refuse_unknown_types "$1" || return 1
    _rules=$(_sb_route_rules "$1") || return 1
    _obs=$(_sb_socks_outbounds "$1") || return 1
    _exp=$(_sb_experimental "$_obs")
    printf '{\n  "log": {\n    "level": "warn",\n    "timestamp": true\n  }%s,\n  "inbounds": [' "$_exp"
    _first=1
    for _f in $(state_list_confs "$1"); do
        [ "$(kv_get "$_f" enabled)" = true ] || continue
        _sb_type_valid "$(kv_get "$_f" type)" || continue
        [ "$_first" = 1 ] || printf ','
        _first=0
        _sb_inbound "$_f"
    done
    [ "$_first" = 1 ] || printf '\n  '
    printf '],\n  "outbounds": [\n    {\n      "type": "direct",\n      "tag": "direct"\n    }%s\n  ]' "$_obs"
    if [ -n "$_rules" ]; then
        printf ',\n  "route": {\n    "rules": [%s\n    ]\n  }' "$_rules"
    fi
    printf '\n}\n'
}

# 启用实例的监听, 形如 tcp:20443 udp:20443, 空格分隔, 实例要求几种传输层就有几项
_sb_expected_ports() {
    local _f _r _pr
    _r=
    for _f in $(state_list_confs "$1"); do
        [ "$(kv_get "$_f" enabled)" = true ] || continue
        for _pr in $(_sb_type_protos "$(kv_get "$_f" type)"); do
            _r="$_r $_pr:$(kv_get "$_f" listen_port)"
        done
    done
    printf '%s' "${_r# }"
}

# 两个监听地址是否重叠: 相同, 或任一方是通配地址
_sb_addr_overlap() {
    [ "$1" = "$2" ] && return 0
    case $1 in ::|0.0.0.0) return 0 ;; esac
    case $2 in ::|0.0.0.0) return 0 ;; esac
    return 1
}

# 实例间冲突: 全部实例 (启用或禁用) 里是否已有 同协议同端口且地址重叠 的实例
_sb_port_taken_by_instance() { # DIR PROTO PORT LISTEN [EXCEPT_ID]
    local _f
    for _f in $(state_list_confs "$1"); do
        [ "$(kv_get "$_f" id)" != "${5:-}" ] || continue
        _sb_type_has_proto "$(kv_get "$_f" type)" "$2" || continue
        [ "$(kv_get "$_f" listen_port)" = "$3" ] || continue
        _sb_addr_overlap "$(kv_get "$_f" listen)" "$4" && return 0
    done
    return 1
}

# 系统冲突: /proc/net 里是否已有 同协议同端口且地址重叠 的监听, tcp 与 udp 分开判断
_sb_port_busy() { # PROTO PORT LISTEN
    local _pr _ad _ino _a
    _core_proc_listeners "" " $2 " | while read -r _pr _ad _ino; do
        [ "$_pr" = "$1" ] || continue
        _a=${_ad%:*}
        _a=${_a#[}
        _a=${_a%]}
        _sb_addr_overlap "$_a" "$3" && echo busy
    done | grep -q busy
}

# 一个实例类型的所有传输层上, 端口是否都可用: 先查实例间冲突, 再查系统监听, 任何一个协议冲突整体拒绝
# 第 6 个参数 no 时不查系统监听, 用于只更换监听地址而端口不变的场景
_sb_check_ports() { # DIR TYPE PORT LISTEN [EXCEPT_ID] [CHECK_SYSTEM]
    local _pr
    for _pr in $(_sb_type_protos "$2"); do
        if _sb_port_taken_by_instance "$1" "$_pr" "$3" "$4" "${5:-}"; then
            apm_err "$_pr 端口 $3 已被其他实例使用"
            return 1
        fi
        if [ "${6:-yes}" = yes ] && _sb_port_busy "$_pr" "$3" "$4"; then
            apm_err "$_pr 端口 $3 已被占用"
            return 1
        fi
    done
    return 0
}

# 实例当前是否在它要求的每个传输层上都有自己的监听
_sb_inst_listening() { # FILE
    local _pr
    for _pr in $(_sb_type_protos "$(kv_get "$1" type)"); do
        _sb_listening "$_pr" "$(kv_get "$1" listen_port)" || return 1
    done
}

# 当前发现到的监听里是否有 PROTO 与 PORT, 依据 CF_LISTEN 即服务进程自己的 socket
_sb_listening() { # PROTO PORT
    printf '%s\n' "$CF_LISTEN" | awk -v p="$1" -v t=":$2" '
        $1 == p { n = length($2); if (substr($2, n - length(t) + 1) == t) f = 1 }
        END { exit !f }'
}

_sb_next_id() { # DIR TYPE_PREFIX
    local _n _id
    _n=1
    while [ "$_n" -le 99 ]; do
        _id=$(printf '%s-%02d' "$2" "$_n")
        [ -e "$1/$_id.conf" ] || { printf '%s' "$_id"; return 0; }
        _n=$((_n + 1))
    done
    return 1
}

# 修改实例文件里的一个键, 不存在则追加
_sb_inst_set() { # FILE KEY VALUE  -> 结果写回 FILE
    local _tmp
    _tmp=$1.new
    V=$3 awk -v k="$2" '
        BEGIN { done = 0 }
        index($0, k "=") == 1 { print k "=" ENVIRON["V"]; done = 1; next }
        { print }
        END { if (!done) print k "=" ENVIRON["V"] }' "$1" > "$_tmp" || { rm -f -- "$_tmp"; return 1; }
    chmod 600 -- "$_tmp"
    mv -f -- "$_tmp" "$1"
}

# 删除精确键或某个前缀下的全部键 (前缀以点结尾)
_sb_inst_unset() { # FILE KEY | FILE PREFIX.
    local _tmp
    _tmp=$1.new
    awk -v k="$2" '
        k ~ /\.$/ { if (index($0, k) == 1) next; print; next }
        index($0, k "=") == 1 { next }
        { print }' "$1" > "$_tmp" || { rm -f -- "$_tmp"; return 1; }
    chmod 600 -- "$_tmp"
    mv -f -- "$_tmp" "$1"
}

# ---- 健康检查 ----

_sb_wait_secs() { printf '%s' "${APM_SB_WAIT:-${APM_SNELL_WAIT:-20}}"; }

# running, 有服务进程, 启用实例的每个端口都在监听, 没有实例时只要求运行与进程
_sb_wait_healthy() {
    local _t _max _p _ok _dir
    _max=$(_sb_wait_secs)
    _t=0
    while [ "$_t" -le "$_max" ]; do
        core_discover singbox
        _dir=${SB_HEALTH_DIR:-$(state_instances_dir)}
        if [ "$CF_STATE" = running ] && [ -n "$CF_PID" ]; then
            _ok=1
            for _p in $(_sb_expected_ports "$_dir"); do
                _sb_listening "${_p%%:*}" "${_p#*:}" || _ok=0
            done
            [ "$_ok" = 1 ] && return 0
        fi
        [ "$_t" -lt "$_max" ] && sleep 1
        _t=$((_t + 1))
    done
    return 1
}

_sb_wait_stopped() {
    local _t _max
    _max=$(_sb_wait_secs)
    _t=0
    while [ "$_t" -le "$_max" ]; do
        core_discover singbox
        if [ "$CF_SERVICE_STATE" = stopped ] && [ -z "$CF_PID" ]; then
            return 0
        fi
        [ "$_t" -lt "$_max" ] && sleep 1
        _t=$((_t + 1))
    done
    return 1
}

_sb_show_failure() {
    apm_err "服务状态: ${CF_SERVICE_STATE:-未知}"
    if [ -n "${CF_LOG_ERR:-}" ] && [ -f "$(env_path "$CF_LOG_ERR")" ]; then
        apm_err "最近日志 ($CF_LOG_ERR, 可能含目标域名):"
        tail -n 10 "$(env_path "$CF_LOG_ERR")" 2>/dev/null | sed 's/^/    /' >&2
    fi
}

_sb_reload_verify() {
    _sb_rc restart >/dev/null 2>&1 || return 1
    _sb_wait_healthy
}

# ---- 归属检查 ----

_sb_require_managed() { # allow_broken
    core_discover singbox
    if [ "$CF_INSTALLED" = no ]; then
        apm_err "未检测到 sing-box"
        return 4
    fi
    if [ "$CF_INSTALLED" = unverified ]; then
        apm_err "检测到 sing-box 命名入口但它不是已确认的 ELF, 拒绝执行写操作"
        return 4
    fi
    if [ "$CF_META_STATE" = invalid ]; then
        apm_err "Manager 元数据异常, 无法证明这是由 Alpine Proxy Manager 管理的 sing-box, 拒绝执行写操作"
        return 4
    fi
    if [ "$CF_MANAGED" != yes ]; then
        apm_err "检测到现有 sing-box 部署, 但该实例不是由 Alpine Proxy Manager 管理"
        apm_err "拒绝执行写操作, 不会覆盖或接管"
        return 4
    fi
    if [ "$CF_STATE" = broken ] && [ "${1:-no}" != yes ]; then
        apm_err "sing-box 处于异常状态 (二进制无法给出版本), 请先执行 sing-box update --force 或 sing-box uninstall"
        return 4
    fi
    return 0
}

# ---- 元数据 ----

_sb_write_meta() { # EXACT REPORTED CREATED_USER CREATED_GROUP
    local _f _c
    _f=$(core_meta_file singbox)
    state_ensure_dirs || return 1
    _c=$(txn_new_candidate "$_f") || return 1
    {
        printf 'schema=1\nmanaged=true\ncore=singbox\n'
        printf 'exact_release=%s\nreported_version=%s\n' "$1" "$2"
        printf 'binary_path=%s\nconfig_path=%s\nconfig_root=%s\nservice_name=sing-box\nlog_dir=%s\n' "$SB_BIN" "$SB_CONF" "$SB_ETC" "$SB_LOG_DIR"
        printf 'installed_at=%s\ncreated_user=%s\ncreated_group=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$3" "$4"
    } > "$_c" || { rm -f -- "$_c"; return 1; }
    txn_commit "$_f" "$_c" kv_check_syntax
}

_sb_update_meta() { # EXACT REPORTED
    local _f _c
    _f=$(core_meta_file singbox)
    _c=$(txn_new_candidate "$_f") || return 1
    awk -v e="$1" -v r="$2" '
        /^exact_release=/ { print "exact_release=" e; next }
        /^reported_version=/ { print "reported_version=" r; next }
        { print }' "$_f" > "$_c" || { rm -f -- "$_c"; return 1; }
    txn_commit "$_f" "$_c" kv_check_syntax
}

# ---- OpenRC 脚本 ----

_sb_write_init() {
    local _t
    _t=$(env_path "$SB_INIT")
    mkdir -p -- "$(dirname "$_t")" || return 1
    cat > "$_t" <<'EOF'
#!/sbin/openrc-run
# apm-managed: sing-box
# 由 Alpine Proxy Manager 生成, 请使用 proxy-manager sing-box 管理, 手工修改可能被覆盖

name="sing-box"
description="sing-box service (managed by Alpine Proxy Manager)"
command="/usr/local/bin/sing-box"
command_args="run --disable-color -D /var/lib/sing-box -c /etc/sing-box/config.json"
command_user="sing-box:sing-box"
supervisor="supervise-daemon"
respawn_delay=5
respawn_max=5
respawn_period=60
pidfile="/run/${RC_SVCNAME}.pid"
output_log="/var/log/sing-box/access.log"
error_log="/var/log/sing-box/error.log"
required_files="/etc/sing-box/config.json"

depend() {
    need net
    after firewall
}

start_pre() {
    # 降权运行的进程必须能写日志与工作目录
    checkpath -d -m 0750 -o sing-box:sing-box /var/log/sing-box
    checkpath -f -m 0640 -o sing-box:sing-box /var/log/sing-box/access.log
    checkpath -f -m 0640 -o sing-box:sing-box /var/log/sing-box/error.log
    checkpath -d -m 0750 -o sing-box:sing-box /var/lib/sing-box
    # 启动前先用官方 check 验证配置, 配置有问题时不要启动一个注定失败的服务
    /usr/local/bin/sing-box check -c /etc/sing-box/config.json
}
EOF
    chmod 755 -- "$_t"
}

# ---- install ----

_sb_install_rollback() {
    [ "${R_STARTED:-0}" = 1 ] && _sb_rc stop >/dev/null 2>&1
    [ "${R_RCUPDATE:-0}" = 1 ] && _snell_run rc-update del sing-box default >/dev/null 2>&1
    [ "${R_INIT:-0}" = 1 ] && rm -f -- "$(env_path "$SB_INIT")"
    [ "${R_BIN:-0}" = 1 ] && rm -f -- "$(env_path "$SB_BIN")" "$(env_path "$SB_BIN").new"
    if [ "${R_CONF:-0}" = 1 ]; then
        rm -f -- "$(env_path "$SB_CONF")"
        rm -f -- "$(env_path "$SB_ETC")"/.config.json.cand.* 2>/dev/null
    fi
    [ "${R_LOGDIR:-0}" = 1 ] && rm -rf -- "$(env_path "$SB_LOG_DIR")"
    [ "${R_WORKDIR:-0}" = 1 ] && rm -rf -- "$(env_path "$SB_WORK_DIR")"
    [ "${R_TLSDIR:-0}" = 1 ] && rmdir "$(env_path "$SB_TLS_DIR")" 2>/dev/null
    [ "${R_MARK_USER:-0}" = 1 ] && rm -f -- "$(env_path "$SB_ETC")/.apm-created-user"
    [ "${R_MARK_GROUP:-0}" = 1 ] && rm -f -- "$(env_path "$SB_ETC")/.apm-created-group"
    [ "${R_MARK:-0}" = 1 ] && rm -f -- "$(env_path "$SB_MARK_FILE")"
    [ "${R_ETC:-0}" = 1 ] && rmdir "$(env_path "$SB_ETC")" 2>/dev/null
    [ "${R_USER:-0}" = 1 ] && _snell_run deluser "$SB_USER" >/dev/null 2>&1
    if [ "${R_GROUP:-0}" = 1 ] && _sb_group_exists; then
        _snell_run delgroup "$SB_GROUP" >/dev/null 2>&1
    fi
    rm -f -- "$(core_meta_file singbox)"
    return 0
}

_sb_install_fail() {
    apm_err "$1"
    _sb_say "正在回滚本次安装"
    _sb_install_rollback
    return 1
}

# 按有效内存字节数选默认 release (纯函数 只看字节数 不看显示值) 输出 release
_sb_pick_default_release_bytes() { # BYTES
    local _b
    _b=${1:-0}
    case $_b in ''|*[!0-9]*) _b=0 ;; esac
    if [ "$_b" -lt "$SINGBOX_DEFAULT_TIER_BYTES" ]; then printf '%s' "$SINGBOX_DEFAULT_RELEASE_LOW"; else printf '%s' "$SINGBOX_DEFAULT_RELEASE_HIGH"; fi
}

# 首次安装与 sing-box update 的推荐版本及依据 成功时 SB_DEFAULT_TAG 是 release SB_DEFAULT_WHY 是给用户看的依据
_sb_pick_default_release() {
    local _b
    env_probe_memory
    _b=${ENV_MEM_LIMIT:-0}
    case $_b in ''|*[!0-9]*) _b=0 ;; esac
    SB_DEFAULT_TAG=$(_sb_pick_default_release_bytes "$_b")
    if [ "$_b" -le 0 ]; then
        SB_DEFAULT_WHY="无法确定有效内存 按低档处理"
    elif [ "$_b" -lt "$SINGBOX_DEFAULT_TIER_BYTES" ]; then
        SB_DEFAULT_WHY="有效内存 $(apm_mib "$_b") MiB 低于 120 MiB"
    else
        SB_DEFAULT_WHY="有效内存 $(apm_mib "$_b") MiB 达到 120 MiB 及以上"
    fi
}

singbox_install() {
    local _release _tag _a _cmark _gmark _ports _p _auto
    _release=
    _auto=
    while [ $# -gt 0 ]; do
        case $1 in
            --release) [ $# -ge 2 ] || { apm_err "--release 需要参数"; return 2; }; _release=$2; shift ;;
            *) apm_err "未知参数: $1"; return 2 ;;
        esac
        shift
    done
    if [ -z "$_release" ]; then
        _sb_pick_default_release
        _release=$SB_DEFAULT_TAG
        _auto=$SB_DEFAULT_WHY
    fi
    _tag=$(_sb_norm_release "$_release")
    _sb_valid_release "$_tag" || { apm_err "release 格式无效: $_release (示例 v1.13.14)"; return 2; }
    _snell_need_root || return 4

    core_discover singbox
    if [ "$CF_INSTALLED" != no ] || [ -n "$CF_SERVICE" ]; then
        if [ "$CF_MANAGED" = yes ]; then
            apm_err "sing-box 已经由 Alpine Proxy Manager 安装, 如需升级请使用 sing-box update"
        elif [ "$CF_META_STATE" = invalid ]; then
            apm_err "检测到 sing-box 相关文件且 Manager 元数据异常, 归属不明, 拒绝安装"
        else
            apm_err "发现现有 sing-box 部署, 当前不会覆盖或接管"
        fi
        return 4
    fi
    for _a in "$SB_BIN" "$SB_INIT"; do
        if [ -e "$(env_path "$_a")" ] || [ -L "$(env_path "$_a")" ]; then
            apm_err "检测到残留文件 $_a, 为避免覆盖已停止安装"
            return 4
        fi
    done
    if [ -e "$(core_meta_file singbox)" ]; then
        apm_err "检测到残留的 Manager 元数据 $(core_meta_file singbox), 归属不明, 为避免覆盖已停止安装"
        return 4
    fi
    # /etc/sing-box 已存在但没有 Manager 标记: 是别的部署 (例如 233boy 或 apk), 不碰
    if [ -d "$(env_path "$SB_ETC")" ] && [ ! -f "$(env_path "$SB_MARK_FILE")" ]; then
        apm_err "发现 $SB_ETC 已存在且不是由 Manager 创建的, 拒绝安装, 不会覆盖或接管"
        return 4
    fi
    _snell_lock || return 4
    trap '_snell_cleanup' EXIT

    # 沿用卸载时保留的实例: 先校验, 并确认端口空闲
    if [ -d "$(state_instances_dir)" ]; then
        for _a in $(state_list_confs "$(state_instances_dir)"); do
            sb_instance_validate "$_a" >/dev/null 2>&1 || { apm_err "已保留的实例 $_a 无效, 请先处理后再安装"; return 4; }
        done
        _ports=$(_sb_expected_ports "$(state_instances_dir)")
        for _p in $_ports; do
            if _sb_port_busy "${_p%%:*}" "${_p#*:}" "::"; then
                apm_err "已保留的实例使用的 ${_p%%:*} 端口 ${_p#*:} 已被占用"
                return 1
            fi
        done
    fi

    _sb_say "[1/7] 下载并校验 sing-box $_tag"
    _sb_stage_release "$_tag" || return 1

    R_STARTED=0 R_RCUPDATE=0 R_INIT=0 R_BIN=0 R_CONF=0 R_LOGDIR=0 R_WORKDIR=0 R_TLSDIR=0 R_MARK=0 R_MARK_USER=0 R_MARK_GROUP=0 R_ETC=0 R_USER=0 R_GROUP=0
    _cmark=no
    _gmark=no
    _sb_say "[2/7] 用户与目录"
    if _sb_group_exists; then
        [ ! -f "$(env_path "$SB_ETC")/.apm-created-group" ] || _gmark=yes
    else
        _snell_run addgroup -S "$SB_GROUP" >/dev/null 2>&1 || { _sb_install_fail "创建用户组 $SB_GROUP 失败"; return 1; }
        R_GROUP=1
        _gmark=yes
    fi
    if _sb_user_exists; then
        [ ! -f "$(env_path "$SB_ETC")/.apm-created-user" ] || _cmark=yes
    else
        _snell_run adduser -S -D -H -h /var/empty -s /sbin/nologin -G "$SB_GROUP" "$SB_USER" >/dev/null 2>&1 || { _sb_install_fail "创建用户 $SB_USER 失败"; return 1; }
        R_USER=1
        _cmark=yes
    fi
    if [ ! -d "$(env_path "$SB_ETC")" ]; then
        mkdir -p -- "$(env_path "$SB_ETC")" || { _sb_install_fail "创建 $SB_ETC 失败"; return 1; }
        R_ETC=1
    fi
    chmod 750 -- "$(env_path "$SB_ETC")"
    _snell_chown "root:$SB_GROUP" "$(env_path "$SB_ETC")" || { _sb_install_fail "设置 $SB_ETC 属主失败"; return 1; }
    if [ ! -f "$(env_path "$SB_MARK_FILE")" ]; then
        : > "$(env_path "$SB_MARK_FILE")" && R_MARK=1
    fi
    if [ "$_cmark" = yes ] && [ ! -f "$(env_path "$SB_ETC")/.apm-created-user" ]; then
        : > "$(env_path "$SB_ETC")/.apm-created-user" && R_MARK_USER=1
    fi
    if [ "$_gmark" = yes ] && [ ! -f "$(env_path "$SB_ETC")/.apm-created-group" ]; then
        : > "$(env_path "$SB_ETC")/.apm-created-group" && R_MARK_GROUP=1
    fi
    if [ ! -d "$(env_path "$SB_TLS_DIR")" ]; then
        mkdir -p -- "$(env_path "$SB_TLS_DIR")" && R_TLSDIR=1
        chmod 750 -- "$(env_path "$SB_TLS_DIR")"
        _snell_chown "root:$SB_GROUP" "$(env_path "$SB_TLS_DIR")"
    fi
    if [ ! -d "$(env_path "$SB_LOG_DIR")" ]; then
        mkdir -p -- "$(env_path "$SB_LOG_DIR")" || { _sb_install_fail "创建 $SB_LOG_DIR 失败"; return 1; }
        R_LOGDIR=1
    fi
    chmod 750 -- "$(env_path "$SB_LOG_DIR")"
    _snell_chown "$SB_USER:$SB_GROUP" "$(env_path "$SB_LOG_DIR")" || { _sb_install_fail "设置 $SB_LOG_DIR 属主失败"; return 1; }
    if [ ! -d "$(env_path "$SB_WORK_DIR")" ]; then
        mkdir -p -- "$(env_path "$SB_WORK_DIR")" || { _sb_install_fail "创建 $SB_WORK_DIR 失败"; return 1; }
        R_WORKDIR=1
    fi
    chmod 750 -- "$(env_path "$SB_WORK_DIR")"
    _snell_chown "$SB_USER:$SB_GROUP" "$(env_path "$SB_WORK_DIR")" || { _sb_install_fail "设置 $SB_WORK_DIR 属主失败"; return 1; }

    _sb_say "[3/7] 安装二进制"
    mkdir -p -- "$(dirname "$(env_path "$SB_BIN")")"
    R_BIN=1
    # 同一文件系统上 mv 是 rename, 不会再复制一份大二进制
    { chmod 755 -- "$SB_NEW_BIN" && mv -f -- "$SB_NEW_BIN" "$(env_path "$SB_BIN").new" \
        && mv -f -- "$(env_path "$SB_BIN").new" "$(env_path "$SB_BIN")"; } || { _sb_install_fail "安装 $SB_BIN 失败"; return 1; }

    _sb_say "[4/7] 生成配置并用官方 check 校验"
    _a=$(txn_new_candidate "$(env_path "$SB_CONF")") || { _sb_install_fail "无法创建候选配置"; return 1; }
    sb_generate_config "$(state_instances_dir)" > "$_a" || { rm -f -- "$_a"; _sb_install_fail "生成配置失败"; return 1; }
    _snell_chown "root:$SB_GROUP" "$_a"
    chmod 640 -- "$_a"
    R_CONF=1
    TXN_NEW_MODE=640 txn_commit "$(env_path "$SB_CONF")" "$_a" core_singbox_check_config || { _sb_install_fail "配置未通过 sing-box check"; return 1; }

    _sb_say "[5/7] OpenRC 服务"
    R_INIT=1
    _sb_write_init || { _sb_install_fail "写入 $SB_INIT 失败"; return 1; }
    R_RCUPDATE=1
    _snell_run rc-update add sing-box default >/dev/null 2>&1 || { _sb_install_fail "rc-update add sing-box default 失败"; return 1; }

    _sb_say "[6/7] 启动并验证"
    R_STARTED=1
    if ! _sb_rc start >/dev/null 2>&1; then
        core_discover singbox
        _sb_show_failure
        _sb_install_fail "rc-service sing-box start 失败"
        return 1
    fi
    if ! _sb_wait_healthy; then
        _sb_show_failure
        _sb_install_fail "sing-box 没有在 $(_sb_wait_secs) 秒内进入健康状态 (运行中, 有服务进程, 实例端口监听)"
        return 1
    fi

    _sb_say "[7/7] 写入 Manager 元数据"
    _sb_write_meta "$_tag" "$SB_NEW_REPORTED" "$_cmark" "$_gmark" || { _sb_install_fail "写入元数据失败"; return 1; }

    _sb_say ""
    _sb_say "sing-box 安装完成并已验证"
    _sb_say "  release：$_tag (二进制自报 $SB_NEW_REPORTED)"
    [ -z "$_auto" ] || _sb_say "  默认版本：首次安装按有效内存选择 ($_auto) 可用 sing-box install --release 标签 选择其他兼容版本 之后 sing-box update 会给出按内存档位的推荐版本 升级需要确认 不会静默降级 APM 自身的更新不会更换 Core"
    _sb_say "  配置：$SB_CONF (由实例生成, 请用 proxy-manager sing-box add 管理, 不要手工编辑)"
    _sb_say "  日志：$SB_LOG_DIR"
    _sb_say "  添加实例：proxy-manager sing-box add anytls hysteria2 tuic shadowsocks 或 vless"
    env_probe_memory 2>/dev/null
    _a=$(core_singbox_mem_note "${ENV_MEM_LIMIT:-0}")
    [ -z "$_a" ] || _sb_say "$_a"
    trap - EXIT
    _snell_cleanup
}

# ---- 启停 ----

singbox_start() {
    _snell_need_root || return 4
    _snell_lock || return 4
    trap '_snell_cleanup' EXIT
    _sb_require_managed no || return 4
    if [ "$CF_STATE" = running ]; then
        _sb_say "sing-box 已经在运行"
        return 0
    fi
    _sb_update_precheck_instances 启动 || return 1
    if ! _sb_rc start >/dev/null 2>&1; then
        core_discover singbox
        _sb_show_failure
        apm_err "rc-service sing-box start 失败"
        return 1
    fi
    _sb_wait_healthy || { _sb_show_failure; apm_err "sing-box 没有进入健康状态"; return 1; }
    _sb_say "sing-box 已启动并验证"
    sbh_follow
}

singbox_stop() {
    _snell_need_root || return 4
    _snell_lock || return 4
    trap '_snell_cleanup' EXIT
    _sb_require_managed yes || return 4
    if [ "$CF_STATE" = stopped ]; then
        _sb_say "sing-box 已经停止"
        return 0
    fi
    _sb_rc stop >/dev/null 2>&1 || { apm_err "rc-service sing-box stop 失败"; return 1; }
    _sb_wait_stopped || { apm_err "sing-box 没有停止"; return 1; }
    _sb_say "sing-box 已停止"
    sbh_follow
}

singbox_restart() {
    _snell_need_root || return 4
    _snell_lock || return 4
    trap '_snell_cleanup' EXIT
    _sb_require_managed no || return 4
    _sb_update_precheck_instances 重启 || return 1
    if ! _sb_rc restart >/dev/null 2>&1; then
        core_discover singbox
        _sb_show_failure
        apm_err "rc-service sing-box restart 失败"
        return 1
    fi
    _sb_wait_healthy || { _sb_show_failure; apm_err "sing-box 重启后没有进入健康状态"; return 1; }
    _sb_say "sing-box 已重启并验证"
    sbh_follow
}

# check: 用官方 sing-box check 校验当前配置, 只读
singbox_check() {
    _sb_require_managed yes || return 4
    if core_singbox_check_config "$(env_path "$SB_CONF")"; then
        _sb_say "配置通过 sing-box check"
    else
        apm_err "配置未通过 sing-box check"
        return 1
    fi
}

# ---- 配置事务 ----

# 以实例目录 NEWDIR 生成新配置, 官方 check, 备份, 原子替换, 运行中则重启并验证, 失败恢复旧配置与服务
# 返回 0 成功, 1 失败 (已说明原因并恢复)
_sb_commit_instances() { # NEWDIR WAS_RUNNING
    local _cand _rc _cfg
    _cfg=$(env_path "$SB_CONF")
    _cand=$(txn_new_candidate "$_cfg") || { apm_err "无法创建候选配置"; return 1; }
    sb_generate_config "$1" > "$_cand" || { rm -f -- "$_cand"; apm_err "生成配置失败"; return 1; }
    _snell_chown "root:$SB_GROUP" "$_cand"
    chmod 640 -- "$_cand"
    APM_BACKUP_KEEP=${APM_BACKUP_KEEP:-2}
    export APM_BACKUP_KEEP
    SB_HEALTH_DIR=$1
    if [ "$2" = running ]; then
        txn_commit "$_cfg" "$_cand" core_singbox_check_config _sb_reload_verify
    else
        txn_commit "$_cfg" "$_cand" core_singbox_check_config
    fi
    _rc=$?
    SB_HEALTH_DIR=
    case $_rc in
        0) return 0 ;;
        12)
            apm_err "新配置下 sing-box 没有进入健康状态, 已恢复旧配置"
            _sb_say "正在用旧配置重新启动"
            if _sb_reload_verify; then
                _sb_say "已恢复旧配置并验证 sing-box 正常运行"
            else
                _sb_show_failure
                apm_err "恢复旧配置后 sing-box 仍不健康, 请查看日志"
            fi
            return 1
            ;;
        10) apm_err "新配置未通过 sing-box check, 当前配置未改动"; return 1 ;;
        *) apm_err "配置更新失败 (代码 $_rc)"; return 1 ;;
    esac
}

# 复制当前实例到 staging 作为可修改的提案目录
_sb_propose_dir() {
    local _d _f
    _snell_ensure_staging || return 1
    _d=$SNELL_STAGING/instances
    rm -rf -- "$_d"
    mkdir -p -- "$_d" || return 1
    chmod 700 -- "$_d"
    for _f in $(state_list_confs "$(state_instances_dir)"); do
        cp -p -- "$_f" "$_d/" || return 1
    done
    # 原样保留一份, 保存实例失败时用它恢复旧配置
    rm -rf -- "$SNELL_STAGING/instances.orig"
    mkdir -p -- "$SNELL_STAGING/instances.orig" || return 1
    chmod 700 -- "$SNELL_STAGING/instances.orig"
    for _f in $(state_list_confs "$(state_instances_dir)"); do
        cp -p -- "$_f" "$SNELL_STAGING/instances.orig/" || return 1
    done
    # SOCKS Profile 的提案目录与原样保留的副本, 与实例目录成对 (见 _sb_socks_for)
    rm -rf -- "$SNELL_STAGING/socks" "$SNELL_STAGING/socks.orig"
    mkdir -p -- "$SNELL_STAGING/socks" "$SNELL_STAGING/socks.orig" || return 1
    chmod 700 -- "$SNELL_STAGING/socks" "$SNELL_STAGING/socks.orig"
    for _f in $(state_list_confs "$(state_socks_dir)"); do
        cp -p -- "$_f" "$SNELL_STAGING/socks/" || return 1
        cp -p -- "$_f" "$SNELL_STAGING/socks.orig/" || return 1
    done
    printf '%s' "$_d"
}

# 成功后把提案目录同步为正式实例目录: 安装新增与修改的, 删除已不存在的
_sb_sync_instances() { # NEWDIR
    local _f _id _sd
    state_ensure_dirs || return 1
    for _f in $(state_list_confs "$1"); do
        cmp -s "$_f" "$(state_instances_dir)/${_f##*/}" 2>/dev/null || atomic_install "$_f" "$(state_instances_dir)/${_f##*/}" 600 || return 1
    done
    for _f in $(state_list_confs "$(state_instances_dir)"); do
        _id=${_f##*/}
        [ -e "$1/$_id" ] || rm -f -- "$_f"
    done
    # SOCKS Profile 一并同步, 只在提案目录成对存在时
    _sd=$(_sb_socks_for "$1")
    if [ "$_sd" != "$(state_socks_dir)" ]; then
        for _f in $(state_list_confs "$_sd"); do
            cmp -s "$_f" "$(state_socks_dir)/${_f##*/}" 2>/dev/null || atomic_install "$_f" "$(state_socks_dir)/${_f##*/}" 600 || return 1
        done
        for _f in $(state_list_confs "$(state_socks_dir)"); do
            _id=${_f##*/}
            [ -e "$_sd/$_id" ] || rm -f -- "$_f"
        done
    fi
}

# 变更后的应用: 生成出的运行配置与当前完全相同就只保存文件, 不重启, 否则走完整事务 (check 备份 原子替换 重启 健康检查 回滚)
# 结果通过 SB_APPLY_RESTARTED 报告 yes 或 no
# 变更后的应用 + 健康监控跟随: 提案里有实例绑定了 SOCKS Profile 时才创建监控所需的端口与密钥, 应用成功后让监控服务跟随 sing-box 的状态
_sb_apply() { # NEWDIR WAS_STATE
    local _rc
    if grep -qs '^egress_socks=' "$1"/*.conf; then sbh_conf_ensure || apm_warn "无法创建健康监控设置, 本次不启用健康监控"; fi
    _sb_apply_core "$@"
    _rc=$?
    [ "$_rc" -ne 0 ] || sbh_follow
    return $_rc
}

_sb_apply_core() { # NEWDIR WAS_STATE
    local _cand
    SB_APPLY_RESTARTED=no
    _snell_ensure_staging || return 1
    _cand=$SNELL_STAGING/cmp.json
    sb_generate_config "$1" > "$_cand" || { rm -f -- "$_cand"; apm_err "生成配置失败"; return 1; }
    if [ -f "$(env_path "$SB_CONF")" ] && cmp -s "$_cand" "$(env_path "$SB_CONF")"; then
        rm -f -- "$_cand"
        if ! _sb_sync_instances "$1"; then
            apm_err "保存失败, 正在恢复"
            _sb_sync_instances "$SNELL_STAGING/instances.orig" >/dev/null 2>&1
            return 1
        fi
        return 0
    fi
    rm -f -- "$_cand"
    _sb_commit_instances "$1" "$2" || return 1
    _sb_finish "$1" "$2" || return 1
    SB_APPLY_RESTARTED=yes
}

# 配置已经提交后保存实例文件, 保存失败则把配置与服务恢复为旧实例, 不留下配置与实例不一致的状态
_sb_finish() { # NEWDIR WAS_STATE
    if _sb_sync_instances "$1"; then
        return 0
    fi
    apm_err "保存实例失败, 正在恢复旧配置"
    _sb_sync_instances "$SNELL_STAGING/instances.orig" >/dev/null 2>&1
    _sb_commit_instances "$SNELL_STAGING/instances.orig" "$2" >/dev/null 2>&1
    return 1
}

# 生成自签名证书对, 输出写到 CRT 与 KEY, 通过已确认为 ELF 的 sing-box generate tls-keypair
_sb_gen_tls() { # SNI CRT KEY
    local _bin _tmp
    _bin=$(core_trusted_binary singbox) || { apm_err "没有已确认的 sing-box 可用于生成证书"; return 1; }
    _snell_ensure_staging || return 1
    _tmp=$SNELL_STAGING/kp.pem
    ( umask 077; "$_bin" generate tls-keypair "$1" -m 120 > "$_tmp" 2>/dev/null ) || { rm -f -- "$_tmp"; apm_err "生成证书失败"; return 1; }
    ( umask 077
      awk '/BEGIN PRIVATE KEY/,/END PRIVATE KEY/' "$_tmp" > "$3"
      awk '/BEGIN CERTIFICATE/,/END CERTIFICATE/' "$_tmp" > "$2" ) || { rm -f -- "$_tmp"; return 1; }
    rm -f -- "$_tmp"
    if ! { grep -q 'BEGIN PRIVATE KEY' "$3" && grep -q 'BEGIN CERTIFICATE' "$2"; }; then
        apm_err "生成的证书无效"
        return 1
    fi
    chmod 640 -- "$2" "$3"
    _snell_chown "root:$SB_GROUP" "$2" "$3"
}

# ---- 实例命令 ----

# add TYPE [--name ID] [--port N | --listen ADDR] [--password-stdin]
#   TLS 协议 (anytls hysteria2 tuic) 另有 [--server-name NAME]
#   tuic 另有 [--uuid UUID] [--congestion-control cubic|new_reno|bbr]
#   shadowsocks 另有 [--method METHOD]
#   vless 另有 [--uuid UUID] [--handshake-server HOST] [--handshake-port N] [--server-name SNI] [--short-id HEX] [--private-key-stdin --public-key KEY]
#   vless 的私钥默认自动生成, 手动提供时从标准输入读第一行, 必须同时给出对应的公钥
singbox_add() {
    local _type _name _port _listen _sni _pwmode _pw _dir _id _crt _key _f _was _a _p _prefix _transport
    local _uuid _cc _method _kind _tls _pr _bad _hs _hsport _sid _priv _pub _kp _sniset _pair _pair_msg
    _type=${1:-}
    [ -n "$_type" ] || { apm_err "用法: sing-box add $SB_TYPES [选项]"; return 2; }
    shift
    _sb_type_valid "$_type" || { apm_err "不支持的协议: $_type (支持 $SB_TYPES)"; return 2; }
    _prefix=$(_sb_type_prefix "$_type")
    _transport=$(_sb_type_transport "$_type")
    _tls=no
    _sb_type_tls "$_type" && _tls=yes
    _name=
    _port=
    _listen=::
    _sni=$SB_DEFAULT_SNI
    _pwmode=generate
    _uuid=
    _cc=
    _method=
    _hs=
    _hsport=443
    _sid=
    _priv=
    _pub=
    _sniset=no
    _pair=
    _pair_msg=
    [ "$_type" != shadowsocks ] || _method=$SB_SS_DEFAULT_METHOD
    _bad=
    while [ $# -gt 0 ]; do
        case $1 in
            --name) [ $# -ge 2 ] || { apm_err "--name 需要参数"; return 2; }; _name=$2; shift ;;
            --port) [ $# -ge 2 ] || { apm_err "--port 需要参数"; return 2; }; _port=$2; shift ;;
            --listen) [ $# -ge 2 ] || { apm_err "--listen 需要参数"; return 2; }; _listen=$2; shift ;;
            --server-name)
                [ $# -ge 2 ] || { apm_err "--server-name 需要参数"; return 2; }
                { [ "$_tls" = yes ] || _sb_type_reality "$_type"; } || { apm_err "$_type 不使用 TLS, 没有 --server-name"; return 2; }
                _sni=$2; _sniset=yes; shift ;;
            --password-stdin) _pwmode=stdin ;;
            --uuid)
                [ $# -ge 2 ] || { apm_err "--uuid 需要参数"; return 2; }
                { [ "$_type" = tuic ] || [ "$_type" = vless ]; } || { apm_err "只有 tuic 与 vless 有 --uuid"; return 2; }
                _uuid=$2; shift ;;
            --congestion-control)
                [ $# -ge 2 ] || { apm_err "--congestion-control 需要参数"; return 2; }
                [ "$_type" = tuic ] || { apm_err "只有 tuic 有 --congestion-control"; return 2; }
                _cc=$2; shift ;;
            --handshake-server)
                [ $# -ge 2 ] || { apm_err "--handshake-server 需要参数"; return 2; }
                [ "$_type" = vless ] || { apm_err "只有 vless 有 --handshake-server"; return 2; }
                _hs=$2; shift ;;
            --handshake-port)
                [ $# -ge 2 ] || { apm_err "--handshake-port 需要参数"; return 2; }
                [ "$_type" = vless ] || { apm_err "只有 vless 有 --handshake-port"; return 2; }
                _hsport=$2; shift ;;
            --short-id)
                [ $# -ge 2 ] || { apm_err "--short-id 需要参数"; return 2; }
                [ "$_type" = vless ] || { apm_err "只有 vless 有 --short-id"; return 2; }
                _sid=$2; shift ;;
            --public-key)
                [ $# -ge 2 ] || { apm_err "--public-key 需要参数"; return 2; }
                [ "$_type" = vless ] || { apm_err "只有 vless 有 --public-key"; return 2; }
                _pub=$2; shift ;;
            --private-key-stdin)
                [ "$_type" = vless ] || { apm_err "只有 vless 有 --private-key-stdin"; return 2; }
                _pwmode=stdin ;;
            --method)
                [ $# -ge 2 ] || { apm_err "--method 需要参数"; return 2; }
                [ "$_type" = shadowsocks ] || { apm_err "只有 shadowsocks 有 --method"; return 2; }
                _method=$2; shift ;;
            *) apm_err "未知参数: $1"; return 2 ;;
        esac
        shift
    done
    [ -z "$_name" ] || is_ident "$_name" || { apm_err "名称无效: $_name"; return 2; }
    [ -z "$_port" ] || _snell_valid_port "$_port" || { apm_err "端口无效: $_port (需要 1025 到 65535)"; return 2; }
    is_listen_addr "$_listen" || { apm_err "listen 无效: $_listen"; return 2; }
    [ "$_tls" = no ] || _sb_valid_sni "$_sni" || { apm_err "server-name 无效: $_sni"; return 2; }
    [ -z "$_uuid" ] || _sb_valid_uuid "$_uuid" || { apm_err "uuid 无效 (需要小写的标准 UUID 格式)"; return 2; }
    [ -z "$_cc" ] || _sb_tuic_cc_valid "$_cc" || { apm_err "congestion-control 无效 (允许 $SB_TUIC_CC)"; return 2; }
    [ "$_type" != shadowsocks ] || _sb_ss_method_valid "$_method" || { apm_err "method 不在允许的取值内 ($SB_SS_METHODS)"; return 2; }
    _kind=$(_sb_secret_kind "$_type" "$_method")
    _pw=
    if [ "$_type" = vless ]; then
        # REALITY 没有密码, 私钥只能从标准输入给出 (不接受命令行明文), 手动私钥必须同时给出公钥, 否则导出的客户端配置无法工作
        [ "$_pwmode" != stdin ] || [ -n "$_pub" ] || { apm_err "手动提供私钥时必须同时用 --public-key 给出对应的公钥"; return 2; }
        [ "$_pwmode" = stdin ] || [ -z "$_pub" ] || { apm_err "--public-key 只能与 --private-key-stdin 一起使用"; return 2; }
        [ -n "$_hs" ] || _hs=$SB_REALITY_DEFAULT_HS
        _sb_valid_hs_host "$_hs" || { apm_err "handshake-server 无效: $_hs (需要主机名或 IPv4, 端口用 --handshake-port)"; return 2; }
        is_port "$_hsport" || { apm_err "handshake-port 无效: $_hsport"; return 2; }
        [ "$_sniset" = yes ] || _sni=$_hs
        [ -z "$_sid" ] || _sb_valid_short_id "$_sid" || { apm_err "short-id 无效 (需要 2 到 16 位偶数长度的小写十六进制)"; return 2; }
        if [ "$_pwmode" = stdin ]; then
            IFS= read -r _priv || :
            _sb_valid_reality_key "$_priv" || { apm_err "从标准输入读取的私钥无效 (需要 43 个字符的 base64url)"; return 2; }
            _sb_valid_reality_key "$_pub" || { apm_err "公钥无效 (需要 43 个字符的 base64url)"; return 2; }
            _pair_msg=$(_sb_reality_pair_check "$_priv" "$_pub")
            case $? in
                0) _pair=ok ;;
                1) apm_err "私钥与公钥不配对 (用官方 sing-box 做了一次本机 REALITY 握手, 失败), 没有改动任何文件"; return 2 ;;
                *) _pair=unverified ;;
            esac
        fi
    elif [ "$_pwmode" = stdin ]; then
        IFS= read -r _pw || :
        _sb_valid_secret "$_kind" "$_pw" || { apm_err "从标准输入读取的密码无效 ($(_sb_secret_hint "$_kind"))"; return 2; }
    fi
    _snell_need_root || return 4
    _snell_lock || return 4
    trap '_snell_cleanup' EXIT
    _sb_require_managed no || return 4
    _was=$CF_STATE
    state_ensure_dirs || return 1
    # 必须在当前 shell 里创建 staging, 命令替换里创建的目录不会被 EXIT 清理
    _snell_ensure_staging || return 1
    _dir=$(_sb_propose_dir) || return 1
    if [ -n "$_name" ]; then
        _id=$_name
        if [ -e "$_dir/$_id.conf" ]; then
            apm_err "实例 $_id 已存在"
            return 1
        fi
    else
        _id=$(_sb_next_id "$_dir" "$_prefix") || { apm_err "没有可用的实例编号"; return 1; }
    fi
    if [ -z "$_port" ]; then
        _a=0
        while [ "$_a" -lt 30 ]; do
            _p=$(od -An -N2 -tu2 /dev/urandom 2>/dev/null | tr -d ' \n')
            _p=$((10240 + _p % 21760))
            if _sb_check_ports "$_dir" "$_type" "$_p" "$_listen" "" yes >/dev/null 2>&1; then
                _port=$_p
                break
            fi
            _a=$((_a + 1))
        done
        [ -n "$_port" ] || { apm_err "无法选出可用的随机端口"; return 1; }
    else
        # 要求多个传输层的协议 (shadowsocks) 任何一个传输层冲突都整体拒绝
        _sb_check_ports "$_dir" "$_type" "$_port" "$_listen" "" yes || return 1
    fi
    if [ "$_type" = vless ]; then
        if [ "$_pwmode" != stdin ]; then
            _kp=$(_sb_gen_reality_keypair) || return 1
            _priv=$(printf '%s\n' "$_kp" | sed -n 1p)
            _pub=$(printf '%s\n' "$_kp" | sed -n 2p)
            _kp=
        fi
        [ -n "$_sid" ] || _sid=$(_sb_gen_short_id) || { apm_err "生成 short id 失败"; return 1; }
    else
        [ "$_pwmode" = stdin ] || _pw=$(_sb_gen_secret "$_kind") || { apm_err "生成密码失败 (/dev/urandom 不可用?)"; return 1; }
    fi
    if { [ "$_type" = tuic ] || [ "$_type" = vless ]; } && [ -z "$_uuid" ]; then
        _uuid=$(_sb_gen_uuid) || { apm_err "生成 UUID 失败"; return 1; }
    fi

    _crt=
    _key=
    if [ "$_tls" = yes ]; then
        _crt=$SB_TLS_DIR/$_id.crt
        _key=$SB_TLS_DIR/$_id.key
        _sb_gen_tls "$_sni" "$(env_path "$_crt")" "$(env_path "$_key")" || { rm -f -- "$(env_path "$_crt")" "$(env_path "$_key")"; return 1; }
    fi
    _f=$_dir/$_id.conf
    (
        umask 077
        printf 'id=%s\nname=%s\ntype=%s\nenabled=true\nlisten=%s\nlisten_port=%s\n' "$_id" "$_id" "$_type" "$_listen" "$_port"
        case $_type in
            tuic) printf 'credential.uuid=%s\n' "$_uuid" ;;
            vless) printf 'credential.uuid=%s\ncredential.private_key=%s\n' "$_uuid" "$_priv" ;;
            shadowsocks) printf 'credential.method=%s\n' "$_method" ;;
        esac
        [ "$_type" = vless ] || printf 'credential.password=%s\n' "$_pw"
        if [ "$_type" = vless ]; then
            printf 'tls.mode=reality\ntls.server_name=%s\ntls.handshake_server=%s\ntls.handshake_port=%s\ntls.reality_public_key=%s\ntls.reality_short_id=%s\n' "$_sni" "$_hs" "$_hsport" "$_pub" "$_sid"
        fi
        if [ "$_tls" = yes ]; then
            printf 'tls.mode=self-signed\ntls.server_name=%s\ntls.certificate_path=%s\ntls.key_path=%s\n' "$_sni" "$_crt" "$_key"
        fi
        printf 'transport.type=%s\n' "$_transport"
        [ -z "$_cc" ] || printf 'transport.congestion_control=%s\n' "$_cc"
        [ "$_type" != vless ] || printf 'transport.flow=%s\n' "$SB_VLESS_FLOW"
    ) > "$_f" || { [ -z "$_crt" ] || rm -f -- "$(env_path "$_crt")" "$(env_path "$_key")"; return 1; }
    if ! sb_instance_validate "$_f" >/dev/null 2>&1; then
        [ -z "$_crt" ] || rm -f -- "$(env_path "$_crt")" "$(env_path "$_key")"
        sb_instance_validate "$_f" 2>&1 | sed 's/^/  /' >&2
        apm_err "实例未通过校验"
        return 1
    fi
    if ! _sb_commit_instances "$_dir" "$_was"; then
        [ -z "$_crt" ] || rm -f -- "$(env_path "$_crt")" "$(env_path "$_key")"
        return 1
    fi
    if ! _sb_finish "$_dir" "$_was"; then
        [ -z "$_crt" ] || rm -f -- "$(env_path "$_crt")" "$(env_path "$_key")"
        return 1
    fi
    _sb_say "已添加实例 $_id"
    if [ "$_tls" = yes ]; then
        _sb_say "  协议：$_type ($_transport), 监听：$_listen 端口 $_port, 证书：自签名 (server-name $_sni)"
    elif [ "$_type" = vless ]; then
        _sb_say "  协议：vless ($_transport) REALITY 加 $SB_VLESS_FLOW, 监听：$_listen 端口 $_port, 没有证书"
        _sb_say "  握手目标：$_hs 端口 $_hsport (是否可达只在运行时才知道, APM 添加时不联网检查), server-name：$_sni"
        _sb_say "  公钥：$_pub"
        _sb_say "  short id：$_sid"
    else
        _sb_say "  协议：$_type ($_transport), 监听：$_listen 端口 $_port, 不使用 TLS"
    fi
    { [ "$_type" != tuic ] && [ "$_type" != vless ]; } || _sb_say "  UUID：$_uuid"
    [ -z "$_cc" ] || _sb_say "  拥塞控制：$_cc"
    [ "$_type" != shadowsocks ] || _sb_say "  method：$_method"
    if [ "$_type" = vless ]; then
        if [ "$_pwmode" = generate ]; then
            _sb_say "  REALITY 私钥已自动生成并保存在服务端, 不会显示, 客户端只需要公钥"
        else
            if [ "$_pair" = ok ]; then
                _sb_say "  REALITY 私钥：已使用你提供的值, 已用官方 sing-box 做本机握手核对 与公钥配对"
            else
                _sb_say "  REALITY 私钥：已使用你提供的值, 没有核对配对 (${_pair_msg:-原因未知}) 配对错误时客户端会无法连接"
            fi
        fi
    elif [ "$_pwmode" = generate ]; then
        _sb_say "  密码：$_pw"
        _sb_say "  这是自动生成的密码, 只在此处显示一次, 之后需要时可用 export 的 secret 操作显式查看, 请自行保存"
    else
        _sb_say "  密码：已使用你提供的值"
    fi
    if [ "$_was" = running ]; then
        _sb_say "sing-box 已重启并验证"
    else
        _sb_say "sing-box 当前未运行, 配置已写入, 下次启动生效"
    fi
}

singbox_list() {
    local _f _any _st _pm
    core_discover singbox
    _any=0
    printf 'sing-box 实例\n'
    for _f in $(state_list_confs "$(state_instances_dir)"); do
        _any=1
        if ! _sb_type_valid "$(kv_get "$_f" type)"; then
            printf '  %s  %s  类型未知, 本版本不管理也不会生成配置 (需要更新的 APM, 或用 sing-box delete 删除)\n' "$(kv_get "$_f" id)" "$(kv_get "$_f" type)"
            continue
        fi
        if [ "$(kv_get "$_f" enabled)" = true ]; then
            _st=启用
            _sb_inst_listening "$_f" && _st="启用, 监听中"
            _pm=$(_sb_instance_problems | awk -F'\t' -v i="$(kv_get "$_f" id)" '$1 == i { print $2; exit }')
            [ -z "$_pm" ] || _st="启用, ! $_pm"
        else
            _st=禁用
        fi
        printf '  %s  %s  %s  %s 端口 %s  %s\n' "$(kv_get "$_f" id)" "$(kv_get "$_f" type)" "$_st" "$(kv_get "$_f" listen)" "$(kv_get "$_f" listen_port)" \
            "$(if _sb_type_tls "$(kv_get "$_f" type)"; then printf 'SNI %s' "$(kv_get "$_f" tls.server_name)"; elif _sb_type_reality "$(kv_get "$_f" type)"; then printf 'REALITY 握手 %s' "$(kv_get "$_f" tls.handshake_server)"; else printf 'method %s' "$(kv_get "$_f" credential.method)"; fi)"
    done
    [ "$_any" = 1 ] || printf '  (没有实例)\n'
}

# 配置里没有写 但 sing-box 官方文档明确写出的默认行为 (只列文档原文给出默认的项 没写默认的不猜)
# 来源 sing-box.sagernet.org configuration/inbound/hysteria2 tuic anytls 2026-11-30 核对
_sb_show_official_defaults() { # TYPE
    case $1 in
        hysteria2)
            printf '  官方默认 (配置里没有写)：不限速 (up_mbps down_mbps 为空时不限制) 认证失败的客户端收到 404 页面 (没有配置 masquerade) 不启用混淆 (obfs)\n'
            ;;
        tuic)
            printf '  官方默认 (配置里没有写)：认证等待 3s (auth_timeout) 心跳间隔 10s (heartbeat)\n'
            ;;
        anytls)
            printf '  官方默认 (配置里没有写)：使用官方内置的默认 padding scheme\n'
            ;;
        vless)
            printf '  说明：REALITY 握手目标由服务端在运行时连接, 目标不可达时客户端无法完成握手\n'
            ;;
    esac
}

singbox_show() {
    local _f _p _t
    [ -n "${1:-}" ] || { apm_err "用法: sing-box show 实例ID"; return 2; }
    _f=$(state_instances_dir)/$1.conf
    [ -f "$_f" ] || { apm_err "实例 $1 不存在"; return 1; }
    core_discover singbox
    _t=$(kv_get "$_f" type)
    printf '实例 %s\n' "$1"
    printf '  类型：%s\n' "$_t"
    printf '  传输层：%s\n' "$(_sb_type_transport "$_t")"
    printf '  启用：%s\n' "$(kv_get "$_f" enabled)"
    printf '  监听：%s\n' "$(kv_get "$_f" listen)"
    printf '  端口：%s\n' "$(kv_get "$_f" listen_port)"
    if _sb_type_tls "$_t"; then
        printf '  server-name：%s\n' "$(kv_get "$_f" tls.server_name)"
        printf '  TLS：%s (证书 %s)\n' "$(kv_get "$_f" tls.mode)" "$(kv_get "$_f" tls.certificate_path)"
    elif _sb_type_reality "$_t"; then
        printf '  TLS：REALITY (没有证书)\n'
        printf '  server-name：%s\n' "$(kv_get "$_f" tls.server_name)"
        printf '  握手目标：%s 端口 %s\n' "$(kv_get "$_f" tls.handshake_server)" "$(kv_get "$_f" tls.handshake_port)"
        printf '  flow：%s\n' "$(kv_get "$_f" transport.flow)"
        printf '  公钥：%s\n' "$(kv_get "$_f" tls.reality_public_key)"
        printf '  short id：%s\n' "$(kv_get "$_f" tls.reality_short_id)"
        printf '  REALITY 私钥：%s\n' "$([ -n "$(kv_get "$_f" credential.private_key)" ] && echo 已配置 || echo 未配置)"
    else
        printf '  TLS：不使用\n'
    fi
    # UUID 是用户标识不是密钥, 可以显示, 密码与密钥一律只显示已配置
    { [ "$_t" != tuic ] && [ "$_t" != vless ]; } || printf '  UUID：%s\n' "$(kv_get "$_f" credential.uuid)"
    if [ "$_t" = tuic ]; then
        _p=$(kv_get "$_f" transport.congestion_control)
        printf '  拥塞控制：%s\n' "${_p:-默认 (cubic)}"
    fi
    [ "$_t" != shadowsocks ] || printf '  method：%s\n' "$(kv_get "$_f" credential.method)"
    if [ "$_t" = vless ]; then
        :
    elif [ -n "$(kv_get "$_f" credential.password)" ]; then
        printf '  密码：已配置\n'
    else
        printf '  密码：未配置\n'
    fi
    for _p in $(_sb_type_protos "$_t"); do
        if _sb_listening "$_p" "$(kv_get "$_f" listen_port)"; then
            printf '  内部 %s Listener：正常\n' "$(_sb_proto_label "$_p")"
        else
            printf '  内部 %s Listener：未监听\n' "$(_sb_proto_label "$_p")"
        fi
    done
    _sb_show_official_defaults "$_t"
    _sb_policy_show "$_f"
    _sb_egress_show "$_f"
    printf '  说明：这是容器或系统内部的监听状态, 公网可达性 (NAT 与防火墙) 没有验证\n'
}

# 通用: 以提案目录修改后提交
# singbox_change ID ACTION ...  ACTION: enable disable delete set
# set 的键: port listen server-name(TLS 协议) password uuid(tuic) congestion-control(tuic) method(shadowsocks)
#   password 与 method 的密钥参数 --stdin 或 --generate, 密钥格式取决于协议与 method
singbox_change() {
    local _id _action _dir _f _was _key _val _crt _key_path _old_crt _old_key _bk _p _t
    local _secmode _method _kind _newm _cur _curkind _ok _hsp _kp
    _id=${1:-}
    _action=${2:-}
    if [ -z "$_id" ] || [ -z "$_action" ]; then
        apm_err "用法: sing-box enable|disable|delete|set 实例ID ..."
        return 2
    fi
    shift 2
    GENERATED_PW=
    GENERATED_UUID=
    _val=
    _key=
    _secmode=
    if [ "$_action" = set ]; then
        _key=${1:-}
        shift
        case $_key in
            port) _val=${1:-}; _snell_valid_port "$_val" || { apm_err "端口无效 (需要 1025 到 65535)"; return 2; } ;;
            listen) _val=${1:-}; is_listen_addr "$_val" || { apm_err "listen 无效"; return 2; } ;;
            server-name) _val=${1:-}; _sb_valid_sni "$_val" || { apm_err "server-name 无效"; return 2; } ;;
            handshake-server) _val=${1:-}; _sb_valid_hs_host "$_val" || { apm_err "handshake-server 无效 (主机名或 IPv4)"; return 2; }
                _hsp=${2:-}
                if [ -n "$_hsp" ]; then is_port "$_hsp" || { apm_err "handshake 端口无效"; return 2; }; fi ;;
            short-id)
                _val=${1:-}
                if [ "$_val" = --generate ]; then _val=$(_sb_gen_short_id) || { apm_err "生成 short id 失败"; return 1; }; fi
                _sb_valid_short_id "$_val" || { apm_err "short-id 无效 (需要 2 到 16 位偶数长度的小写十六进制, 或 --generate)"; return 2; } ;;
            reality-key)
                case ${1:-} in
                    --generate) _secmode=generate ;;
                    --stdin)
                        _secmode=stdin
                        _val=${2:-}
                        _sb_valid_reality_key "$_val" || { apm_err "reality-key --stdin 之后需要给出对应的公钥 (43 个字符的 base64url), 私钥从标准输入读取"; return 2; }
                        IFS= read -r _newm || :
                        _sb_valid_reality_key "$_newm" || { apm_err "从标准输入读取的私钥无效 (需要 43 个字符的 base64url)"; return 2; }
                        _pair_msg=$(_sb_reality_pair_check "$_newm" "$_val")
                        case $? in
                            1) apm_err "私钥与公钥不配对 (用官方 sing-box 做了一次本机 REALITY 握手, 失败), 没有改动任何文件"; return 2 ;;
                        esac ;;
                    *) apm_err "用法: set ID reality-key --generate | --stdin 公钥"; return 2 ;;
                esac ;;
            congestion-control) _val=${1:-}; _sb_tuic_cc_valid "$_val" || { apm_err "congestion-control 无效 (允许 $SB_TUIC_CC)"; return 2; } ;;
            uuid)
                _val=${1:-}
                if [ "$_val" = --generate ]; then
                    _val=$(_sb_gen_uuid) || { apm_err "生成 UUID 失败"; return 1; }
                    GENERATED_UUID=$_val
                fi
                _sb_valid_uuid "$_val" || { apm_err "uuid 无效 (需要小写的标准 UUID 格式, 或 --generate)"; return 2; }
                ;;
            password)
                case ${1:-} in
                    --stdin) _secmode=stdin; IFS= read -r _val || : ;;
                    --generate) _secmode=generate ;;
                    *) apm_err "密码不接受命令行明文参数, 请使用 --stdin 或 --generate"; return 2 ;;
                esac
                ;;
            method)
                _val=${1:-}
                _sb_ss_method_valid "$_val" || { apm_err "method 不在允许的取值内 ($SB_SS_METHODS)"; return 2; }
                case ${2:-} in
                    --stdin) _secmode=stdin; IFS= read -r _newm || : ;;
                    --generate) _secmode=generate ;;
                    '') ;;
                    *) apm_err "method 之后只接受 --stdin 或 --generate 来同时更换密钥"; return 2 ;;
                esac
                ;;
            *) apm_err "不支持的键: $_key (支持 port listen server-name password uuid congestion-control method handshake-server short-id reality-key)"; return 2 ;;
        esac
    fi
    case $_action in enable|disable|delete|set) ;; *) apm_err "未知操作: $_action"; return 2 ;; esac
    _snell_need_root || return 4
    _snell_lock || return 4
    trap '_snell_cleanup' EXIT
    _sb_require_managed no || return 4
    _was=$CF_STATE
    _snell_ensure_staging || return 1
    _dir=$(_sb_propose_dir) || return 1
    _f=$_dir/$_id.conf
    [ -f "$_f" ] || { apm_err "实例 $_id 不存在"; return 1; }
    # 已经处于目标状态: 直接告知, 不写配置也不重启 sing-box
    case $_action:$(kv_get "$_f" enabled) in
        enable:true) _sb_say "实例 $_id 已经是启用状态，无需操作"; return 0 ;;
        disable:false) _sb_say "实例 $_id 已经是禁用状态，无需操作"; return 0 ;;
    esac
    _t=$(kv_get "$_f" type)
    _crt=$(kv_get "$_f" tls.certificate_path)
    _key_path=$(kv_get "$_f" tls.key_path)
    _old_crt=
    _old_key=
    # 键与协议的匹配
    if [ "$_action" = set ]; then
        case $_key in
            server-name) { _sb_type_tls "$_t" || _sb_type_reality "$_t"; } || { apm_err "$_t 不使用 TLS, 没有 server-name"; return 2; } ;;
            uuid) { [ "$_t" = tuic ] || [ "$_t" = vless ]; } || { apm_err "只有 tuic 与 vless 有 uuid"; return 2; } ;;
            congestion-control) [ "$_t" = tuic ] || { apm_err "只有 tuic 有 $_key"; return 2; } ;;
            handshake-server|short-id|reality-key) [ "$_t" = vless ] || { apm_err "只有 vless 有 $_key"; return 2; } ;;
            password) [ "$_t" != vless ] || { apm_err "vless 没有密码, REALITY 私钥请用 reality-key"; return 2; } ;;
            method) [ "$_t" = shadowsocks ] || { apm_err "只有 shadowsocks 有 method"; return 2; } ;;
        esac
    fi
    case $_action in
        enable) _sb_inst_set "$_f" enabled true ;;
        disable) _sb_inst_set "$_f" enabled false ;;
        delete) rm -f -- "$_f" ;;
        set)
            case $_key in
                port)
                    _sb_check_ports "$_dir" "$_t" "$_val" "$(kv_get "$_f" listen)" "$_id" "$([ "$_val" != "$(kv_get "$_f" listen_port)" ] && echo yes || echo no)" || return 1
                    _sb_inst_set "$_f" listen_port "$_val"
                    ;;
                listen)
                    _sb_check_ports "$_dir" "$_t" "$(kv_get "$_f" listen_port)" "$_val" "$_id" no || return 1
                    _sb_inst_set "$_f" listen "$_val"
                    ;;
                congestion-control) _sb_inst_set "$_f" transport.congestion_control "$_val" ;;
                uuid) _sb_inst_set "$_f" credential.uuid "$_val" ;;
                password)
                    _kind=$(_sb_secret_kind "$_t" "$(kv_get "$_f" credential.method)")
                    if [ "$_secmode" = generate ]; then
                        _val=$(_sb_gen_secret "$_kind") || { apm_err "生成密码失败"; return 1; }
                        GENERATED_PW=$_val
                    fi
                    _sb_valid_secret "$_kind" "$_val" || { apm_err "密码无效 ($(_sb_secret_hint "$_kind"))"; return 2; }
                    _sb_inst_set "$_f" credential.password "$_val"
                    ;;
                method)
                    # 不同 method 的密钥格式不通用, 绝不做不可见的转换:
                    # 新 method 与当前密钥兼容才保留, 否则必须同时用 --generate 或 --stdin 更换密钥
                    _kind=$(_sb_secret_kind shadowsocks "$_val")
                    _cur=$(kv_get "$_f" credential.password)
                    case $_secmode in
                        generate) _cur=$(_sb_gen_secret "$_kind") || { apm_err "生成密钥失败"; return 1; }; GENERATED_PW=$_cur ;;
                        stdin)
                            _sb_valid_secret "$_kind" "$_newm" || { apm_err "从标准输入读取的密钥不符合 $_val 的要求 ($(_sb_secret_hint "$_kind"))"; return 2; }
                            _cur=$_newm
                            ;;
                        *)
                            if ! _sb_valid_secret "$_kind" "$_cur"; then
                                apm_err "当前密钥不符合 $_val 的要求 ($(_sb_secret_hint "$_kind")), 请在 method 之后加 --generate 或 --stdin 同时更换密钥"
                                return 2
                            fi
                            ;;
                    esac
                    _sb_inst_set "$_f" credential.method "$_val"
                    [ "$_secmode" = "" ] || _sb_inst_set "$_f" credential.password "$_cur"
                    ;;
                handshake-server)
                    _sb_inst_set "$_f" tls.handshake_server "$_val"
                    [ -z "$_hsp" ] || _sb_inst_set "$_f" tls.handshake_port "$_hsp"
                    # 握手目标变化时 server-name 默认跟随, 与 add 一致, 需要不同值再用 server-name 单独设置
                    _sb_inst_set "$_f" tls.server_name "$_val"
                    ;;
                short-id) _sb_inst_set "$_f" tls.reality_short_id "$_val" ;;
                reality-key)
                    if [ "$_secmode" = generate ]; then
                        _kp=$(_sb_gen_reality_keypair) || return 1
                        _sb_inst_set "$_f" credential.private_key "$(printf '%s\n' "$_kp" | sed -n 1p)"
                        _sb_inst_set "$_f" tls.reality_public_key "$(printf '%s\n' "$_kp" | sed -n 2p)"
                        GENERATED_PW=$(printf '%s\n' "$_kp" | sed -n 2p)
                        _kp=
                    else
                        _sb_inst_set "$_f" credential.private_key "$_newm"
                        _sb_inst_set "$_f" tls.reality_public_key "$_val"
                    fi
                    ;;
                server-name)
                    if _sb_type_reality "$_t"; then
                        _sb_inst_set "$_f" tls.server_name "$_val"
                        _crt=
                    else
                    # 更换证书: 先把旧证书放到 staging, 失败时放回
                    _bk=$SNELL_STAGING/oldtls
                    mkdir -p -- "$_bk"
                    if ! { cp -p -- "$(env_path "$_crt")" "$_bk/crt" && cp -p -- "$(env_path "$_key_path")" "$_bk/key"; }; then
                        apm_err "备份旧证书失败"
                        return 1
                    fi
                    _sb_gen_tls "$_val" "$(env_path "$_crt")" "$(env_path "$_key_path")" || {
                        cp -p -- "$_bk/crt" "$(env_path "$_crt")"; cp -p -- "$_bk/key" "$(env_path "$_key_path")"; return 1; }
                    _sb_inst_set "$_f" tls.server_name "$_val"
                    _old_crt=$_bk/crt
                    _old_key=$_bk/key
                    fi
                    ;;
            esac
            ;;
    esac
    if [ "$_action" != delete ] && ! sb_instance_validate "$_f" >/dev/null 2>&1; then
        sb_instance_validate "$_f" 2>&1 | sed 's/^/  /' >&2
        apm_err "修改后的实例未通过校验"
        [ -z "$_old_crt" ] || { cp -p -- "$_old_crt" "$(env_path "$_crt")"; cp -p -- "$_old_key" "$(env_path "$_key_path")"; }
        return 1
    fi
    if ! _sb_commit_instances "$_dir" "$_was"; then
        [ -z "$_old_crt" ] || { cp -p -- "$_old_crt" "$(env_path "$_crt")"; cp -p -- "$_old_key" "$(env_path "$_key_path")"; }
        return 1
    fi
    if ! _sb_finish "$_dir" "$_was"; then
        [ -z "$_old_crt" ] || { cp -p -- "$_old_crt" "$(env_path "$_crt")"; cp -p -- "$_old_key" "$(env_path "$_key_path")"; }
        return 1
    fi
    if [ "$_action" = delete ] && [ -n "$_crt" ]; then
        rm -f -- "$(env_path "$_crt")" "$(env_path "$_key_path")"
    fi
    case $_action in
        enable) _sb_say "实例 $_id 已启用$(_sb_reload_note "$_id" "$_was")" ;;
        disable) _sb_say "实例 $_id 已禁用$(_sb_reload_note "$_id" "$_was")" ;;
        delete) _sb_say "实例 $_id 已删除" ;;
        set)
            case $_key in
                password)
                    _sb_say "实例 $_id 的密码已更新"
                    if [ -n "$GENERATED_PW" ]; then
                        _sb_say "  新密码：$GENERATED_PW"
                        _sb_say "  这是自动生成的密码, 只在此处显示一次, 之后需要时可用 export 的 secret 操作显式查看, 请自行保存"
                    fi
                    ;;
                method)
                    _sb_say "实例 $_id 的 method 已更新为 $_val"
                    if [ -n "$GENERATED_PW" ]; then
                        _sb_say "  新密码：$GENERATED_PW"
                        _sb_say "  这是自动生成的密码, 只在此处显示一次, 之后需要时可用 export 的 secret 操作显式查看, 请自行保存"
                    elif [ "$_secmode" = stdin ]; then
                        _sb_say "  密码已更换为你提供的值"
                    else
                        _sb_say "  原密钥与新 method 兼容, 已保留"
                    fi
                    ;;
                uuid)
                    _sb_say "实例 $_id 的 uuid 已更新为 $_val"
                    ;;
                reality-key)
                    _sb_say "实例 $_id 的 REALITY 密钥对已更新, 旧公钥的客户端会立即无法连接"
                    [ -z "$GENERATED_PW" ] || _sb_say "  新公钥：$GENERATED_PW"
                    ;;
                handshake-server|short-id|server-name) _sb_say "实例 $_id 的 $_key 已更新为 $_val, 客户端导出的配置需要重新获取" ;;
                *) _sb_say "实例 $_id 的 $_key 已更新为 $_val" ;;
            esac
            ;;
    esac
    if [ "$_was" = running ]; then
        _sb_say "sing-box 已重启并验证"
    else
        _sb_say "sing-box 当前未运行, 配置已写入, 下次启动生效"
    fi
}

# 目标访问限制的展示, 实例文件没有任何 relay_access 键就是不限制
_sb_policy_show() { # FILE
    local _d
    if ! _sb_policy_present "$1"; then
        printf '  目标访问限制：未启用\n'
        return 0
    fi
    if ! _sb_policy_check "$1" >/dev/null 2>&1; then
        printf '  目标访问限制：配置无效, 生成配置会被拒绝 (不会退回不限制)\n'
        return 0
    fi
    if ! _sb_policy_on "$1"; then
        printf '  目标访问限制：未启用\n'
        return 0
    fi
    printf '  目标访问限制：Allowlist\n'
    if [ -z "$(_sb_policy_dests "$1")" ]; then
        printf '  允许目标：(空) 当前 allowlist 为空, 所有目标将被拒绝\n'
    else
        printf '  允许目标：\n'
        for _d in $(_sb_policy_dests "$1"); do
            printf '    %s\n' "$_d"
        done
    fi
    printf '  默认动作：拒绝\n'
}

# access ID [show] | unrestricted | allowlist | add HOST PORT | delete HOST PORT | clear
# 跨协议通用, 只改实例文件里的 relay_access 键, 沿用实例事务, 失败回滚到旧实例与旧配置
singbox_access() {
    local _id _act _f _dir _was _norm _d _n _max _k _v _msg _tmpf
    _id=${1:-}
    [ -n "$_id" ] || { apm_err "用法: sing-box access 实例ID [show|unrestricted|allowlist|add 地址 端口|delete 地址 端口|clear]"; return 2; }
    shift
    _act=${1:-show}
    [ $# -eq 0 ] || shift
    _f=$(state_instances_dir)/$_id.conf
    [ -f "$_f" ] || { apm_err "实例 $_id 不存在"; return 1; }
    case $_act in
        show)
            [ $# -eq 0 ] || { apm_err "show 不需要参数"; return 2; }
            printf '实例 %s\n' "$_id"
            _sb_policy_show "$_f"
            return 0
            ;;
        unrestricted|allowlist|clear)
            [ $# -eq 0 ] || { apm_err "$_act 不需要参数"; return 2; }
            ;;
        add|delete)
            [ $# -eq 2 ] || { apm_err "用法: sing-box access $_id $_act 地址 端口"; return 2; }
            _norm=$(_sb_dest_normalize "$1" "$2") || { apm_err "$_norm"; return 2; }
            ;;
        *) apm_err "未知的 access 操作: $_act"; return 2 ;;
    esac
    _snell_need_root || return 4
    _snell_lock || return 4
    trap '_snell_cleanup' EXIT
    _sb_require_managed no || return 4
    _was=$CF_STATE
    _snell_ensure_staging || return 1
    _dir=$(_sb_propose_dir) || return 1
    _f=$_dir/$_id.conf
    _msg=
    case $_act in
        unrestricted)
            if ! _sb_policy_present "$_f"; then
                _sb_say "实例 $_id 已经不限制目标, 没有改动"
                return 0
            fi
            _sb_inst_unset "$_f" relay_access. || return 1
            ;;
        allowlist)
            if _sb_policy_check "$_f" >/dev/null 2>&1 && _sb_policy_on "$_f"; then
                _sb_say "实例 $_id 已经是 allowlist, 没有改动"
                return 0
            fi
            # 从无到有或修复无效配置: 只保留合法的目标, 重新写入完整的声明
            _sb_inst_unset "$_f" relay_access.enabled || return 1
            _sb_inst_set "$_f" relay_access.enabled true || return 1
            _sb_inst_set "$_f" relay_access.mode allowlist || return 1
            _sb_inst_set "$_f" relay_access.default_action reject || return 1
            ;;
        clear)
            _sb_policy_on "$_f" || { apm_err "实例 $_id 当前不是 allowlist, 没有目标可清空"; return 2; }
            _sb_inst_unset "$_f" relay_access.destination. || return 1
            ;;
        add|delete)
            _sb_policy_on "$_f" || { apm_err "实例 $_id 当前不限制目标, 请先执行 sing-box access $_id allowlist"; return 2; }
            _n=
            _max=0
            for _k in $(kv_keys "$_f" | grep '^relay_access\.destination\.'); do
                _v=$(kv_get "$_f" "$_k")
                [ "$_v" != "$_norm" ] || _n=$_k
                _d=${_k#relay_access.destination.}
                is_uint "$_d" && [ "$_d" -gt "$_max" ] && _max=$_d
            done
            if [ "$_act" = add ]; then
                [ -z "$_n" ] || { apm_err "目标 $_norm 已经在 allowlist 里"; return 1; }
                _sb_inst_set "$_f" "relay_access.destination.$((_max + 1))" "$_norm" || return 1
            else
                [ -n "$_n" ] || { apm_err "目标 $_norm 不在 allowlist 里"; return 1; }
                _sb_inst_unset "$_f" "$_n" || return 1
            fi
            ;;
    esac
    if ! sb_instance_validate "$_f" >/dev/null 2>&1; then
        sb_instance_validate "$_f" 2>&1 | sed 's/^/  /' >&2
        apm_err "修改后的实例未通过校验"
        return 1
    fi
    _sb_commit_instances "$_dir" "$_was" || return 1
    _sb_finish "$_dir" "$_was" || return 1
    case $_act in
        unrestricted) _sb_say "实例 $_id 已改为不限制目标" ;;
        allowlist) _sb_say "实例 $_id 已启用目标访问限制 (allowlist), 白名单之外的目标一律拒绝" ;;
        clear) _sb_say "实例 $_id 的 allowlist 已清空" ;;
        add) _sb_say "实例 $_id 已允许目标 $_norm" ;;
        delete) _sb_say "实例 $_id 已移除目标 $_norm" ;;
    esac
    if [ "$_act" != unrestricted ] && [ -z "$(_sb_policy_dests "$_f")" ]; then
        _sb_say "  注意: 当前 allowlist 为空, 所有目标将被拒绝"
    fi
    if [ "$_was" = running ]; then
        _sb_say "sing-box 已重启并验证"
    else
        _sb_say "sing-box 当前未运行, 配置已写入, 下次启动生效"
    fi
}

# 实例出口的展示
_sb_egress_show() { # FILE
    local _n _pf
    if ! kv_keys "$1" | grep -qx egress_socks; then
        printf '  出口：DIRECT\n'
        return 0
    fi
    _n=$(kv_get "$1" egress_socks)
    _pf=$(state_socks_dir)/$_n.conf
    if [ -z "$_n" ] || ! is_ident "$_n" || [ ! -f "$_pf" ]; then
        printf '  出口：SOCKS %s (不存在 / 配置异常, 生成配置会被拒绝, 不会退回 DIRECT)\n' "${_n:-(空)}"
    elif ! _sb_socks_check "$_pf" >/dev/null 2>&1; then
        printf '  出口：SOCKS %s (不存在 / 配置异常, 生成配置会被拒绝, 不会退回 DIRECT)\n' "$_n"
    elif [ "$(kv_get "$_pf" enabled)" = true ]; then
        printf '  出口：SOCKS %s (已启用)\n' "$_n"
        printf '  上游健康：%s\n' "$(sbh_summary "$_n")"
    else
        printf '  出口：SOCKS %s (已禁用, 该实例的流量会被拒绝, 不会退回 DIRECT)\n' "$_n"
    fi
}

# 引用某个 Profile 的全部实例 ID (包括禁用的实例), 空格分隔
_sb_socks_users() { # NAME INSTANCES_DIR
    local _f _r
    _r=
    for _f in $(state_list_confs "$2"); do
        if kv_keys "$_f" | grep -qx egress_socks && [ "$(kv_get "$_f" egress_socks)" = "$1" ]; then
            _r="$_r $(kv_get "$_f" id)"
        fi
    done
    printf '%s' "${_r# }"
}

# Profile 的状态, 摘要与详细展示都不显示密码, 也不显示片段与长度
_sb_socks_status() { # FILE
    if ! _sb_socks_check "$1" >/dev/null 2>&1; then
        printf '配置无效'
    elif [ "$(kv_get "$1" enabled)" = true ]; then
        printf '启用'
    else
        printf '禁用'
    fi
}

singbox_socks_list() {
    local _f _u _n _a
    printf 'SOCKS Profile\n'
    _n=0
    for _f in $(state_list_confs "$(state_socks_dir)"); do
        _n=1
        _u=$(_sb_socks_users "$(kv_get "$_f" name)" "$(state_instances_dir)")
        if [ -n "$(kv_get "$_f" username)" ]; then _a=用户名认证; else _a=无认证; fi
        printf '  %s  %s  %s 端口 %s  %s  引用 %s\n' "$(kv_get "$_f" name)" "$(_sb_socks_status "$_f")" "$(kv_get "$_f" host)" "$(kv_get "$_f" port)" "$_a" "${_u:-无}"
        [ -z "$_u" ] || [ "$(kv_get "$_f" enabled)" != true ] || printf '    上游健康：%s\n' "$(sbh_summary "$(kv_get "$_f" name)")"
    done
    [ "$_n" = 1 ] || printf '  (没有 Profile)\n'
    printf '  说明：这里只表示配置有效, 不代表远端 SOCKS 服务器可达或凭据正确\n'
}

singbox_socks_show() {
    local _f _u
    [ -n "${1:-}" ] || { apm_err "用法: sing-box socks show 名称"; return 2; }
    _f=$(state_socks_dir)/$1.conf
    [ -f "$_f" ] || { apm_err "SOCKS Profile $1 不存在"; return 1; }
    printf 'SOCKS Profile %s\n' "$1"
    printf '  状态：%s\n' "$(_sb_socks_status "$_f")"
    printf '  服务器：%s\n' "$(kv_get "$_f" host)"
    printf '  端口：%s\n' "$(kv_get "$_f" port)"
    printf '  版本：SOCKS5\n'
    if [ -n "$(kv_get "$_f" username)" ]; then
        printf '  认证：用户名与密码\n  用户名：%s\n  密码：已配置\n' "$(kv_get "$_f" username)"
    else
        printf '  认证：无认证\n'
    fi
    _u=$(_sb_socks_users "$1" "$(state_instances_dir)")
    printf '  引用的实例：%s\n' "${_u:-无}"
    if [ -n "$_u" ] && [ "$(kv_get "$_f" enabled)" = true ]; then
        sbh_print_profile "$1" | sed 's/^/  /'
    fi
    printf '  说明：这里只表示配置有效, 不代表远端 SOCKS 服务器可达或凭据正确\n'
}

_sb_socks_apply_msg() { # 已执行的动作文字
    if [ "$SB_APPLY_RESTARTED" = yes ]; then
        _sb_say "$1, 运行配置已更新, sing-box 已重启并验证 (只代表配置已应用, 不代表远端 SOCKS 服务器可用)"
    else
        _sb_say "$1, 运行配置没有变化, 没有重启 sing-box"
    fi
}

# socks add [--name 名称] --server 地址 --port 端口 (--no-auth | --username 用户名 --password-stdin)
# socks set 名称 server 地址 | port 端口 | no-auth | credential 用户名 --password-stdin | password --password-stdin
# socks enable 名称... | disable 名称... | enable-all | disable-all | delete 名称
# 全部沿用实例事务, 一次命令最多一次重启, 运行配置没有变化时不重启
singbox_socks() {
    local _sub _name _server _port _auth _user _pw _pwstdin _dir _sd _was _f _n _norm _arg _users _targets _val
    _sub=${1:-list}
    [ $# -eq 0 ] || shift
    case $_sub in
        list) singbox_socks_list; return $? ;;
        show) singbox_socks_show "$@"; return $? ;;
        add|set|enable|disable|enable-all|disable-all|delete) ;;
        *) apm_err "未知的 socks 子命令: $_sub"; return 2 ;;
    esac
    _name=; _server=; _port=; _auth=; _user=; _pw=; _pwstdin=no; _targets=; _val=; _arg=
    case $_sub in
        add)
            while [ $# -gt 0 ]; do
                case $1 in
                    --name) [ $# -ge 2 ] || { apm_err "--name 需要参数"; return 2; }; _name=$2; shift ;;
                    --server) [ $# -ge 2 ] || { apm_err "--server 需要参数"; return 2; }; _server=$2; shift ;;
                    --port) [ $# -ge 2 ] || { apm_err "--port 需要参数"; return 2; }; _port=$2; shift ;;
                    --no-auth) _auth=none ;;
                    --username) [ $# -ge 2 ] || { apm_err "--username 需要参数"; return 2; }; _user=$2; shift ;;
                    --password-stdin) _pwstdin=yes ;;
                    *) apm_err "未知参数: $1 (密码只能通过 --password-stdin 提供, 不接受命令行明文)"; return 2 ;;
                esac
                shift
            done
            { [ -n "$_server" ] && [ -n "$_port" ]; } || { apm_err "需要 --server 与 --port"; return 2; }
            [ -z "$_name" ] || is_ident "$_name" || { apm_err "名称无效: $_name"; return 2; }
            _norm=$(_sb_socks_host_normalize "$_server" "$_port") || { apm_err "$_norm"; return 2; }
            _server=${_norm%:*}
            if [ "$_auth" = none ]; then
                { [ -z "$_user" ] && [ "$_pwstdin" = no ]; } || { apm_err "--no-auth 不能与 --username 或 --password-stdin 同时使用"; return 2; }
            else
                [ -n "$_user" ] || { apm_err "需要明确选择认证方式: --no-auth, 或 --username 加 --password-stdin"; return 2; }
                [ "$_pwstdin" = yes ] || { apm_err "--username 必须同时提供 --password-stdin (没有密码的用户名是不完整的认证, SOCKS 密码是外部服务器已有的, 不会自动生成)"; return 2; }
                IFS= read -r _pw || :
                _sb_socks_secret_ok "$_user" || { apm_err "用户名无效 (可打印 ASCII, 首尾不是空格, 最长 255 字节)"; return 2; }
                _sb_socks_secret_ok "$_pw" || { apm_err "从标准输入读取的密码无效 (可打印 ASCII, 首尾不是空格, 1 到 255 字节)"; return 2; }
            fi
            ;;
        set)
            _name=${1:-}
            { [ -n "$_name" ] && [ $# -ge 2 ]; } || { apm_err "用法: sing-box socks set 名称 server|port|no-auth|credential|password ..."; return 2; }
            _arg=$2
            shift 2
            case $_arg in
                server)
                    [ -n "${1:-}" ] || { apm_err "server 需要参数"; return 2; }
                    _val=$1 ;;
                port)
                    is_port "${1:-}" || { apm_err "端口无效 (1 到 65535)"; return 2; }
                    _val=$1 ;;
                no-auth) ;;
                credential)
                    _user=${1:-}
                    { [ -n "$_user" ] && [ "${2:-}" = --password-stdin ]; } || { apm_err "用法: sing-box socks set $_name credential 用户名 --password-stdin"; return 2; }
                    IFS= read -r _pw || :
                    _sb_socks_secret_ok "$_user" || { apm_err "用户名无效"; return 2; }
                    _sb_socks_secret_ok "$_pw" || { apm_err "从标准输入读取的密码无效"; return 2; }
                    ;;
                password)
                    [ "${1:-}" = --password-stdin ] || { apm_err "密码只能通过 --password-stdin 提供"; return 2; }
                    IFS= read -r _pw || :
                    _sb_socks_secret_ok "$_pw" || { apm_err "从标准输入读取的密码无效"; return 2; }
                    ;;
                *) apm_err "不支持的键: $_arg (支持 server port no-auth credential password)"; return 2 ;;
            esac
            ;;
        enable|disable|delete)
            [ $# -ge 1 ] || { apm_err "用法: sing-box socks $_sub 名称..."; return 2; }
            if [ "$_sub" = delete ]; then
                [ $# -eq 1 ] || { apm_err "delete 一次只删除一个 Profile"; return 2; }
            fi
            _targets=$*
            for _n in $_targets; do is_ident "$_n" || { apm_err "名称无效: $_n"; return 2; }; done
            ;;
        enable-all|disable-all)
            [ $# -eq 0 ] || { apm_err "$_sub 不需要参数"; return 2; }
            ;;
    esac
    _snell_need_root || return 4
    _snell_lock || return 4
    trap '_snell_cleanup' EXIT
    _sb_require_managed no || return 4
    _was=$CF_STATE
    state_ensure_dirs || return 1
    _snell_ensure_staging || return 1
    _dir=$(_sb_propose_dir) || return 1
    _sd=$(_sb_socks_for "$_dir")
    case $_sub in
        add)
            if [ -n "$_name" ]; then
                [ ! -e "$_sd/$_name.conf" ] || { apm_err "SOCKS Profile $_name 已存在"; return 1; }
            else
                _name=$(_sb_next_id "$_sd" SOCKS) || { apm_err "没有可用的 Profile 编号"; return 1; }
            fi
            _f=$_sd/$_name.conf
            (
                umask 077
                printf 'name=%s\nhost=%s\nport=%s\nenabled=true\n' "$_name" "$_server" "$_port"
                if [ "$_auth" != none ]; then printf 'username=%s\npassword=%s\n' "$_user" "$_pw"; fi
            ) > "$_f" || return 1
            ;;
        set)
            _f=$_sd/$_name.conf
            [ -f "$_f" ] || { apm_err "SOCKS Profile $_name 不存在"; return 1; }
            case $_arg in
                server)
                    _norm=$(_sb_socks_host_normalize "$_val" "$(kv_get "$_f" port)") || { apm_err "$_norm"; return 2; }
                    _sb_inst_set "$_f" host "${_norm%:*}" || return 1 ;;
                port) _sb_inst_set "$_f" port "$_val" || return 1 ;;
                no-auth) _sb_inst_unset "$_f" username || return 1; _sb_inst_unset "$_f" password || return 1 ;;
                credential) _sb_inst_set "$_f" username "$_user" || return 1; _sb_inst_set "$_f" password "$_pw" || return 1 ;;
                password)
                    [ -n "$(kv_get "$_f" username)" ] || { apm_err "Profile $_name 没有用户名, 请使用 credential 同时设置用户名与密码"; return 2; }
                    _sb_inst_set "$_f" password "$_pw" || return 1 ;;
            esac
            ;;
        enable|disable|enable-all|disable-all)
            case $_sub in
                enable-all|disable-all) _targets=$(for _f in $(state_list_confs "$_sd"); do kv_get "$_f" name; done) ;;
            esac
            # 先验证全部目标再修改, 任何一个不存在整个命令失败
            for _n in $_targets; do
                [ -f "$_sd/$_n.conf" ] || { apm_err "SOCKS Profile $_n 不存在, 没有做任何修改"; return 1; }
            done
            for _n in $_targets; do
                case $_sub in
                    enable|enable-all) _sb_inst_set "$_sd/$_n.conf" enabled true || return 1 ;;
                    *) _sb_inst_set "$_sd/$_n.conf" enabled false || return 1 ;;
                esac
            done
            ;;
        delete)
            _name=$_targets
            [ -f "$_sd/$_name.conf" ] || { apm_err "SOCKS Profile $_name 不存在"; return 1; }
            _users=$(_sb_socks_users "$_name" "$_dir")
            if [ -n "$_users" ]; then
                apm_err "SOCKS Profile $_name 仍被这些实例使用: $_users, 请先把它们改为 DIRECT 或绑定其他 Profile, 没有做任何修改"
                return 1
            fi
            _f=$_sd/$_name.conf
            rm -f -- "$_f" || return 1
            ;;
    esac
    # 被修改的 Profile 必须通过校验, 失败整体放弃
    if [ "$_sub" != delete ]; then
        for _f in $(state_list_confs "$_sd"); do
            _n=$(kv_get "$_f" name)
            case " $_targets $_name " in *" $_n "*) ;; *) continue ;; esac
            if ! _sb_socks_check "$_f" >/dev/null 2>&1; then
                _sb_socks_check "$_f" 2>&1 | sed 's/^/  /' >&2
                apm_err "修改后的 SOCKS Profile 未通过校验, 没有做任何修改"
                return 1
            fi
        done
    fi
    _sb_apply "$_dir" "$_was" || return 1
    case $_sub in
        add) _sb_socks_apply_msg "已添加 SOCKS Profile $_name (配置已保存, 没有验证远端 SOCKS 服务器可达或凭据正确)" ;;
        set) _sb_socks_apply_msg "已更新 SOCKS Profile $_name 的 $_arg" ;;
        enable) _sb_socks_apply_msg "已启用 $_targets" ;;
        disable) _sb_socks_apply_msg "已禁用 $_targets, 绑定它们的实例的流量会被拒绝, 不会退回 DIRECT" ;;
        enable-all) _sb_socks_apply_msg "已启用全部 Profile" ;;
        disable-all) _sb_socks_apply_msg "已禁用全部 Profile, 绑定 SOCKS 的实例的流量会被拒绝, DIRECT 实例不受影响" ;;
        delete) _sb_socks_apply_msg "已删除 SOCKS Profile $_name" ;;
    esac
}

# egress ID [show] | direct | socks 名称
singbox_egress() {
    local _id _act _name _f _dir _sd _was
    _id=${1:-}
    [ -n "$_id" ] || { apm_err "用法: sing-box egress 实例ID [show|direct|socks 名称]"; return 2; }
    shift
    _act=${1:-show}
    [ $# -eq 0 ] || shift
    _f=$(state_instances_dir)/$_id.conf
    [ -f "$_f" ] || { apm_err "实例 $_id 不存在"; return 1; }
    _name=
    case $_act in
        show)
            [ $# -eq 0 ] || { apm_err "show 不需要参数"; return 2; }
            printf '实例 %s\n' "$_id"
            _sb_egress_show "$_f"
            return 0
            ;;
        direct) [ $# -eq 0 ] || { apm_err "direct 不需要参数"; return 2; } ;;
        socks)
            _name=${1:-}
            { [ $# -eq 1 ] && is_ident "$_name"; } || { apm_err "用法: sing-box egress $_id socks 名称"; return 2; }
            ;;
        *) apm_err "未知的 egress 操作: $_act"; return 2 ;;
    esac
    _snell_need_root || return 4
    _snell_lock || return 4
    trap '_snell_cleanup' EXIT
    _sb_require_managed no || return 4
    _was=$CF_STATE
    _snell_ensure_staging || return 1
    _dir=$(_sb_propose_dir) || return 1
    _sd=$(_sb_socks_for "$_dir")
    _f=$_dir/$_id.conf
    case $_act in
        direct)
            if ! kv_keys "$_f" | grep -qx egress_socks; then
                _sb_say "实例 $_id 已经是 DIRECT, 没有改动"
                return 0
            fi
            _sb_inst_unset "$_f" egress_socks || return 1
            ;;
        socks)
            [ -f "$_sd/$_name.conf" ] || { apm_err "SOCKS Profile $_name 不存在"; return 1; }
            if ! _sb_socks_check "$_sd/$_name.conf" >/dev/null 2>&1; then
                _sb_socks_check "$_sd/$_name.conf" 2>&1 | sed 's/^/  /' >&2
                apm_err "SOCKS Profile $_name 配置无效, 不能绑定"
                return 1
            fi
            if kv_keys "$_f" | grep -qx egress_socks && [ "$(kv_get "$_f" egress_socks)" = "$_name" ]; then
                _sb_say "实例 $_id 已经绑定 $_name, 没有改动"
                return 0
            fi
            _sb_inst_set "$_f" egress_socks "$_name" || return 1
            ;;
    esac
    if ! sb_instance_validate "$_f" >/dev/null 2>&1; then
        sb_instance_validate "$_f" 2>&1 | sed 's/^/  /' >&2
        apm_err "修改后的实例未通过校验"
        return 1
    fi
    _sb_apply "$_dir" "$_was" || return 1
    case $_act in
        direct) _sb_say "实例 $_id 的出口已改为 DIRECT" ;;
        socks)
            _sb_say "实例 $_id 的出口已绑定 SOCKS Profile $_name"
            [ "$(kv_get "$_sd/$_name.conf" enabled)" = true ] || _sb_say "  注意: $_name 当前是禁用的, 该实例的流量会被拒绝, 不会退回 DIRECT, 启用 $_name 后自动恢复"
            ;;
    esac
    if [ "$SB_APPLY_RESTARTED" = yes ]; then
        _sb_say "sing-box 已重启并验证 (只代表配置已应用, 不代表远端 SOCKS 服务器可用)"
    else
        _sb_say "运行配置没有变化, 没有重启 sing-box"
    fi
}

# ---- update 辅助 ----

# 版本比较: A 严格低于 B 时返回 0, 只比较数字段 (v1.13.14 与 1.13.14 等价)
_sb_ver_lt() {
    awk -v a="${1#v}" -v b="${2#v}" 'BEGIN {
        na = split(a, x, /[^0-9]+/); nb = split(b, y, /[^0-9]+/)
        n = na > nb ? na : nb
        for (i = 1; i <= n; i++) {
            p = x[i] + 0; q = y[i] + 0
            if (p < q) exit 0
            if (p > q) exit 1
        }
        exit 1 }'
}

# 新二进制拒绝当前合并配置时, 逐个实例单独检查, 指出是哪个实例的问题
# 只做诊断, 不改任何配置 候选配置写在 staging 里
_sb_diagnose_instances() { # NEWBIN
    local _f _id _d _c _bad _out
    _bad=0
    for _f in $(state_list_confs "$(state_instances_dir)"); do
        [ "$(kv_get "$_f" enabled)" = true ] || continue
        _sb_type_valid "$(kv_get "$_f" type)" || continue
        _id=$(basename "$_f" .conf)
        _d=$SNELL_STAGING/diag-$_id
        mkdir -p -- "$_d" || continue
        cp -- "$_f" "$_d/" || continue
        _c=$_d/config.json
        sb_generate_config "$_d" > "$_c" 2>/dev/null || continue
        if ! _out=$("$1" check -c "$_c" 2>&1); then
            _bad=1
            apm_err "实例 $_id (类型 $(kv_get "$_f" type)) 单独检查失败:"
            printf '%s\n' "$_out" | head -n 3 | sed 's/^/    /' >&2
        fi
    done
    [ "$_bad" = 1 ] || apm_err "每个实例单独检查都通过, 问题出在合并后的全局配置 (例如端口冲突或出站引用)"
    return 0
}

# 上次更新被强杀 (断电 SIGKILL) 后的恢复
# 更新流程是 旧二进制 -> .old 新二进制 -> 正式路径 验证通过后才更新元数据 并删除 .old
# 所以元数据记录的版本永远是最后一个已验证的版本, 以它为准:
#   正式路径的二进制自报版本等于元数据 -> .old 是残留 删除
#   不等 (缺失 损坏 或是未验证的新版本) 且 .old 自报版本等于元数据 -> 用 .old 恢复
#   两者都对不上 -> 不处理 拒绝并说明
_sb_recover_interrupted() {
    local _bin _old _meta _want _cur _oldv _was
    _bin=$(env_path "$SB_BIN")
    _old=$_bin.old
    [ -e "$_old" ] || [ -L "$_old" ] || return 0
    _meta=$(core_meta_file singbox)
    # 只处理有 Manager 元数据证明归属的部署, 其余交给后面的归属检查拒绝
    [ "$(kv_get "$_meta" managed)" = true ] && [ "$(kv_get "$_meta" core)" = singbox ] || return 0
    _want=$(kv_get "$_meta" reported_version)
    if [ -z "$_want" ] || [ -L "$_old" ]; then
        apm_err "发现 $SB_BIN.old 但元数据没有可信的版本记录, 无法判断是否为中断的更新, 拒绝继续 请人工确认后处理该文件"
        return 1
    fi
    _cur=
    if [ -f "$_bin" ] && [ "$(core_file_kind "$_bin")" = elf ]; then
        _cur=$(_core_timeout "$_bin" version 2>&1 | sed -n 's/^sing-box version \([^ ]*\).*/\1/p' | head -n 1)
    fi
    if [ "$_cur" = "$_want" ]; then
        rm -f -- "$_old"
        _sb_say "清理了上次更新遗留的 $SB_BIN.old (当前二进制与元数据一致)"
        return 0
    fi
    _oldv=
    if [ "$(core_file_kind "$_old")" = elf ]; then
        _oldv=$(_core_timeout "$_old" version 2>&1 | sed -n 's/^sing-box version \([^ ]*\).*/\1/p' | head -n 1)
    fi
    if [ "$_oldv" != "$_want" ]; then
        apm_err "发现 $SB_BIN.old 但它的版本 (${_oldv:-无法执行}) 与元数据记录的 $_want 不一致, 无法安全恢复, 拒绝继续 两个文件都没有被改动"
        return 1
    fi
    _sb_say "检测到上次更新被中断 (当前二进制自报 ${_cur:-无} 与元数据 $_want 不一致), 用 $SB_BIN.old 恢复"
    core_discover singbox
    _was=$CF_SERVICE_STATE
    if [ "$_was" = started ]; then
        { _sb_rc stop >/dev/null 2>&1 && _sb_wait_stopped; } || { apm_err "停止 sing-box 失败, 恢复已中止, 没有改动任何文件"; return 1; }
    fi
    if ! mv -f -- "$_old" "$_bin"; then
        apm_err "恢复 $SB_BIN 失败, 备份仍在 $_old"
        return 1
    fi
    if [ "$_was" = started ]; then
        if _sb_rc start >/dev/null 2>&1 && _sb_wait_healthy; then
            _sb_say "已恢复到 $_want 并重新运行"
        else
            apm_err "已恢复二进制到 $_want 但服务没有进入健康状态, 请查看日志"
            return 1
        fi
    else
        _sb_say "已恢复到 $_want (更新前未在运行 不启动)"
    fi
    return 0
}

# 更新前: 已知类型的启用实例必须自身有效 否则更新后的健康检查会拿无效端口去等监听 把一次正常的更新误判为失败并回滚
# 不认识的类型不在这里处理 (更新不会重新生成配置 它们按降级保护规则管理)
_sb_update_precheck_instances() { # [操作名 默认 更新]
    local _p _verb
    _verb=${1:-更新}
    _p=$(_sb_instance_problems)
    if [ -n "$_p" ]; then
        printf '%s\n' "$_p" | awk -F'\t' '{ print "  实例 " $1 ": " $2 }' >&2
        apm_err "存在有问题的实例 (见上), ${_verb}会把它们的端口当作必须监听并误判失败 请先修复或用 sing-box delete 删除后再${_verb} 没有改动任何文件"
        return 1
    fi
    return 0
}

# ---- update ----

singbox_update() {
    local _release _tag _force _cur_exact _was _bin _old _rc _new_reported _v _explicit _yes _plan _rec _cur_n
    _release=
    _explicit=no
    _force=0
    _yes=0
    _plan=0
    _rec=no
    while [ $# -gt 0 ]; do
        case $1 in
            --force) _force=1 ;;
            --yes) _yes=1 ;;
            --plan) _plan=1 ;;
            v[0-9]*|[0-9]*) _release=$1; _explicit=yes ;;
            *) apm_err "未知参数: $1"; return 2 ;;
        esac
        shift
    done
    if [ "$_explicit" = yes ]; then
        _tag=$(_sb_norm_release "$_release")
        _sb_valid_release "$_tag" || { apm_err "release 格式无效: $_release (示例 v1.13.14)"; return 2; }
    fi
    _snell_need_root || return 4
    _snell_lock || return 4
    trap '_snell_cleanup' EXIT
    _sb_recover_interrupted || return 1
    _sb_require_managed yes || return 4
    _sb_update_precheck_instances || return 1
    _cur_exact=$CF_VERSION_EXACT
    if [ "$_explicit" != yes ]; then
        # 不指定版本 (用户主动执行 sing-box update): 按当前有效内存给出推荐版本 (低于 120 MiB 推荐 v1.13.21 否则 v1.14.6)
        # 与当前版本不同且是升级时需要用户确认 (命令行 --yes TUI 里确认) 当前版本高于推荐时绝不静默降级 相同时明确提示
        # 这与 APM 自身的更新无关 APM 自身更新从不更换 Core 想要别的版本随时可以指定标签
        _rec=yes
        _sb_pick_default_release
        _tag=$SB_DEFAULT_TAG
        _cur_n=$(_sb_norm_release "$_cur_exact")
        _sb_say "当前 release：$_cur_exact (二进制自报 ${CF_VERSION_REPORTED:-未知})"
        _sb_say "按有效内存推荐的 release：$_tag ($SB_DEFAULT_WHY)"
        if ! _sb_valid_release "$_cur_n"; then
            _sb_say "当前版本未知 推荐按首次安装的默认选择 $_tag"
        elif [ "$_cur_n" = "$_tag" ]; then
            _sb_say "已经是当前推荐版本 ($_tag)"
            [ "$_plan" = 0 ] || return 0
        elif _sb_ver_lt "$_tag" "$_cur_n"; then
            _sb_say "当前版本 $_cur_n 高于推荐版本 $_tag 不会自动降级 要更换版本请明确指定 sing-box update 标签"
            return 0
        else
            _sb_say "推荐版本 $_tag 与当前版本 $_cur_n 不同 这是升级"
        fi
        if [ "$_cur_n" != "$_tag" ]; then
            if [ "$_plan" = 1 ]; then return 10; fi
            if [ "$_yes" != 1 ]; then
                _sb_say "需要确认才会更换版本: 执行 sing-box update --yes 确认更新到推荐版本 或 sing-box update 标签 指定其他版本 没有改动任何文件"
                return 4
            fi
        fi
    elif [ "$_plan" = 1 ]; then
        return 0
    fi
    _sb_say "当前 release：$_cur_exact (二进制自报 ${CF_VERSION_REPORTED:-未知})"
    _sb_say "目标 release：$_tag"
    if [ "$_cur_exact" != "$_tag" ] && [ -n "$_cur_exact" ] && _sb_ver_lt "$_tag" "$_cur_exact"; then
        _sb_say "这是降级 ($_cur_exact -> $_tag): 先用目标二进制检查当前配置 不兼容会拒绝 通过后才替换 旧二进制保留到验证完成"
    fi
    if [ "$_cur_exact" = "$_tag" ] && [ "$_force" = 0 ] && [ "$CF_STATE" != broken ]; then
        if [ "$_rec" = yes ]; then _sb_say "已经是当前推荐版本, 无需更新 (--force 可强制重装二进制)"; else _sb_say "已经是目标版本, 无需更新 (--force 可强制重装二进制)"; fi
        return 0
    fi
    _was=$CF_SERVICE_STATE
    _sb_stage_release "$_tag" || { apm_err "更新已中止, 现有版本未改动"; return 1; }
    _new_reported=$SB_NEW_REPORTED
    # 用新二进制对当前配置执行 check, 不兼容就拒绝升级, 绝不先替换再发现不兼容
    _sb_say "用新二进制检查当前配置"
    if ! "$SB_NEW_BIN" check -c "$(env_path "$SB_CONF")" >/dev/null 2>&1; then
        "$SB_NEW_BIN" check -c "$(env_path "$SB_CONF")" 2>&1 | sed 's/^/    /' >&2
        _sb_diagnose_instances "$SB_NEW_BIN"
        apm_err "目标版本 $_tag 无法通过当前配置的 sing-box check, 拒绝更新, 现有版本与配置未改动"
        return 1
    fi
    _bin=$(env_path "$SB_BIN")
    _old=$_bin.old
    if [ "$_was" = started ]; then
        if ! _sb_rc stop >/dev/null 2>&1 || ! _sb_wait_stopped; then
            apm_err "停止 sing-box 失败, 更新已中止, 现有版本未改动"
            _sb_rc start >/dev/null 2>&1
            return 1
        fi
    fi
    # rename 而不是复制, 不额外占用一份二进制大小的磁盘
    if ! { mv -f -- "$_bin" "$_old" && chmod 755 -- "$SB_NEW_BIN" && mv -f -- "$SB_NEW_BIN" "$_bin"; }; then
        apm_err "替换二进制失败, 恢复旧版本"
        [ -f "$_old" ] && mv -f -- "$_old" "$_bin"
        [ "$_was" != started ] || { _sb_rc start >/dev/null 2>&1; _sb_wait_healthy; }
        return 1
    fi
    _rc=0
    if [ "$_was" = started ]; then
        _sb_rc start >/dev/null 2>&1 || _rc=1
        [ "$_rc" = 0 ] && { _sb_wait_healthy || _rc=1; }
    else
        _v=$(_core_timeout "$_bin" version 2>&1 | sed -n 's/^sing-box version \([^ ]*\).*/\1/p' | head -n 1)
        [ -n "$_v" ] || _rc=1
    fi
    if [ "$_rc" = 0 ] && _sb_update_meta "$_tag" "$_new_reported"; then
        rm -f -- "$_old"
        _sb_say "更新完成并已验证: $_cur_exact -> $_tag (二进制自报 $_new_reported)"
        sbh_follow
        return 0
    fi
    apm_err "新版本验证失败, 回滚到旧版本"
    core_discover singbox
    _sb_show_failure
    _sb_rc stop >/dev/null 2>&1
    if mv -f -- "$_old" "$_bin"; then
        if [ "$_was" = started ]; then
            if _sb_rc start >/dev/null 2>&1 && _sb_wait_healthy; then
                _sb_say "已回滚并恢复运行: $_cur_exact"
            else
                apm_err "回滚后仍无法启动, 请查看日志"
            fi
        else
            _sb_say "已回滚到旧二进制 (更新前未在运行)"
        fi
    else
        apm_err "恢复旧二进制失败, 备份保留在 $_old"
    fi
    return 1
}

# ---- uninstall ----

singbox_uninstall() {
    local _purge _cu _cg _f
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
    core_discover singbox
    if [ "$CF_INSTALLED" = no ] && [ "$CF_META_STATE" = none ] && [ -z "$CF_SERVICE" ]; then
        _sb_say "sing-box 未安装, 无需卸载"
        return 0
    fi
    if [ "$CF_INSTALLED" = no ] && [ "$CF_META_STATE" = valid ] && [ "$(kv_get "$(core_meta_file singbox)" managed)" = true ]; then
        _sb_say "二进制已不存在, 清理 Manager 记录的残留"
    else
        _sb_require_managed yes || return 4
    fi
    _cu=$(kv_get "$(core_meta_file singbox)" created_user)
    _cg=$(kv_get "$(core_meta_file singbox)" created_group)
    if [ "$CF_STATE" = running ] || [ "$CF_STATE" = crashed ] || [ "$CF_SERVICE_STATE" = started ] || [ -n "$CF_PID" ]; then
        _sb_rc stop >/dev/null 2>&1 || { apm_err "停止 sing-box 失败, 卸载已中止, 没有删除任何文件"; return 1; }
        _sb_wait_stopped || { apm_err "sing-box 没有停止, 卸载已中止, 没有删除任何文件"; return 1; }
    fi
    # 主动准入控制器以 sing-box 用户运行 必须随 Core 一起移除 授权随之失效 重新安装后需要再次确认
    if command -v resource_adapter_singbox_dynamic_disable >/dev/null 2>&1; then
        resource_adapter_singbox_dynamic_disable || apm_warn "主动控制器没有完全移除 请执行 proxy-manager resource recover"
        [ "$(resource_control_engine)" != active ] || _res_set control_engine=observe control_confirmed= || apm_warn "没有能把主动控制记录改回观察"
        [ "$(resource_gc_mode)" != auto ] || _res_set gc=off dbg_port= || apm_warn "没有能清除 GC 辅助记录"
    fi
    sbh_remove
    _snell_run rc-update del sing-box default >/dev/null 2>&1
    if [ -f "$(env_path "$SB_INIT")" ]; then
        if grep -q "^$SB_INIT_MARK" "$(env_path "$SB_INIT")"; then
            rm -f -- "$(env_path "$SB_INIT")"
        else
            apm_warn "$SB_INIT 没有 Manager 标记, 已保留"
        fi
    fi
    rm -f -- "$(env_path "$SB_BIN")" "$(env_path "$SB_BIN").old" "$(env_path "$SB_BIN").new"
    [ "$_purge" != 1 ] || sbh_purge
    if [ "$_purge" = 1 ]; then
        # 只删除有 Manager 标记的配置根, 没有标记说明不是 Manager 创建的, 保留
        if [ -f "$(env_path "$SB_MARK_FILE")" ]; then
            rm -rf -- "$(env_path "$SB_ETC")"
        else
            apm_warn "$SB_ETC 没有 Manager 标记, 已保留"
        fi
        rm -rf -- "$(env_path "$SB_LOG_DIR")" "$(env_path "$SB_WORK_DIR")"
        for _f in $(state_list_confs "$(state_instances_dir)"); do
            _sb_type_valid "$(kv_get "$_f" type)" && rm -f -- "$_f"
        done
        for _f in $(state_list_confs "$(state_socks_dir)"); do
            rm -f -- "$_f"
        done
        for _f in "$(state_backup_dir)"/config.json.bak.*; do
            [ -e "$_f" ] && rm -f -- "$_f"
        done
        if [ "$_cu" = yes ] && _sb_user_exists; then
            _snell_run deluser "$SB_USER" >/dev/null 2>&1 || apm_warn "删除用户 $SB_USER 失败, 已保留"
        fi
        if [ "$_cg" = yes ] && _sb_group_exists; then
            _snell_run delgroup "$SB_GROUP" >/dev/null 2>&1 || apm_warn "删除用户组 $SB_GROUP 失败, 已保留"
        fi
    fi
    for _f in "$(state_backup_dir)"/singbox.meta.bak.*; do
        [ -e "$_f" ] && rm -f -- "$_f"
    done
    rm -f -- "$(core_meta_file singbox)"
    _sb_say "sing-box 已卸载"
    if [ "$_purge" = 1 ]; then
        _sb_say "已删除: 服务, 二进制, 配置, 日志, 证书, 实例, 配置备份, 元数据 (以及由 Manager 创建的用户与用户组)"
    else
        _sb_say "已保留: 配置 $SB_ETC (含证书), 日志 $SB_LOG_DIR, 实例定义, 用户 $SB_USER (重新安装会沿用, sing-box uninstall --purge 才会删除)"
    fi
}

# 实例问题的唯一来源 (list status doctor TUI 与更新前预检都用它, 各界面报告同一组事实)
# 只看已启用且类型已知的实例 每行 实例ID<TAB>原因, 没有问题则无输出
#   配置无效: 单个实例文件校验失败 (取第一条原因 去掉文件路径)
#   端口冲突: 与另一个已启用实例在同一传输层 同一端口 地址重叠 (手工编辑实例文件才会出现 add 与 set 会拒绝) 两个实例各报一次
_sb_instance_problems() { # 只看正式实例目录
    local _d _f _id _t _pr _o _msg
    _d=$(state_instances_dir)
    for _f in $(state_list_confs "$_d"); do
        [ "$(kv_get "$_f" enabled)" = true ] || continue
        _t=$(kv_get "$_f" type)
        _sb_type_valid "$_t" || continue
        _id=$(kv_get "$_f" id)
        if ! _msg=$(sb_instance_validate "$_f" 2>&1); then
            printf '%s\t配置无效 (%s)\n' "${_id:-${_f##*/}}" "$(printf '%s' "$_msg" | head -n 1 | sed 's/^[^:]*: //')"
            continue
        fi
        for _pr in $(_sb_type_protos "$_t"); do
            for _o in $(state_list_confs "$_d"); do
                [ "$_o" != "$_f" ] || continue
                [ "$(kv_get "$_o" enabled)" = true ] || continue
                _sb_type_valid "$(kv_get "$_o" type)" || continue
                _sb_type_has_proto "$(kv_get "$_o" type)" "$_pr" || continue
                [ "$(kv_get "$_o" listen_port)" = "$(kv_get "$_f" listen_port)" ] || continue
                _sb_addr_overlap "$(kv_get "$_o" listen)" "$(kv_get "$_f" listen)" || continue
                printf '%s\t与实例 %s 的 %s 端口 %s 冲突\n' "$_id" "$(kv_get "$_o" id)" "$(_sb_proto_label "$_pr")" "$(kv_get "$_f" listen_port)"
            done
        done
    done
}

# 运行配置与实例不一致的检测 (只读): 启用的已知类型实例在 config.json 里没有对应的入站
# 典型成因 旧版 APM 不认识 vless 实例 降级后重新生成配置时静默丢弃了它 (实例文件还在) 或者配置被手工改过
# 输出每行一个实例 ID, 没有不一致则无输出
_sb_config_drift() {
    local _f _cfg
    _cfg=$(env_path "$SB_CONF")
    [ -r "$_cfg" ] || return 0
    for _f in $(state_list_confs "$(state_instances_dir)"); do
        [ "$(kv_get "$_f" enabled)" = true ] || continue
        _sb_type_valid "$(kv_get "$_f" type)" || continue
        grep -q "\"tag\": \"$(kv_get "$_f" id)\"" "$_cfg" || kv_get "$_f" id
    done
}

# sing-box sync: 用现有实例重新生成运行配置 走与其他修改相同的事务 (官方 check 备份 原子替换 运行中重启并验证 失败恢复)
# 不修改任何实例文件 配置已经与实例一致时什么也不做
singbox_sync() {
    local _dir _was _drift _tmp
    [ $# -eq 0 ] || { apm_err "sync 不需要参数"; return 2; }
    _snell_need_root || return 4
    _snell_lock || return 4
    trap '_snell_cleanup' EXIT
    _sb_require_managed no || return 4
    _was=$CF_STATE
    _snell_ensure_staging || return 1
    _dir=$(_sb_propose_dir) || return 1
    _sb_refuse_unknown_types "$_dir" || return 1
    _drift=$(_sb_config_drift)
    _tmp=$SNELL_STAGING/sync.json
    sb_generate_config "$_dir" > "$_tmp" || { apm_err "无法由实例生成配置"; return 1; }
    if [ -z "$_drift" ] && cmp -s "$_tmp" "$(env_path "$SB_CONF")"; then
        _sb_say "运行配置已经与实例一致, 没有改动"
        return 0
    fi
    [ -z "$_drift" ] || _sb_say "运行配置里缺少这些已启用的实例: $(printf '%s' "$_drift" | tr '\n' ' ')"
    _sb_commit_instances "$_dir" "$_was" || return 1
    _sb_finish "$_dir" "$_was" || return 1
    _sb_say "已由实例重新生成运行配置"
    if [ "$_was" = running ]; then
        _sb_say "sing-box 已重启并验证"
    else
        _sb_say "sing-box 当前未运行, 配置已写入, 下次启动生效"
    fi
}

# ---- CLI ----

singbox_cli() {
    local _sub _id
    _sub=${1:-status}
    [ $# -eq 0 ] || shift
    case $_sub in
        status) report_singbox_status ;;
        info) report_singbox_info ;;
        log) report_singbox_log "${1:-20}" ;;
        install) singbox_install "$@" ;;
        start) singbox_start ;;
        stop) singbox_stop ;;
        restart) singbox_restart ;;
        check) singbox_check ;;
        sync) singbox_sync "$@" ;;
        update) singbox_update "$@" ;;
        uninstall) singbox_uninstall "$@" ;;
        add) singbox_add "$@" ;;
        list) singbox_list ;;
        show) singbox_show "$@" ;;
        access) singbox_access "$@" ;;
        socks) singbox_socks "$@" ;;
        health) sbh_cli "$@" ;;
        egress) singbox_egress "$@" ;;
        endpoint) singbox_endpoint "$@" ;;
        export) singbox_export "$@" ;;
        enable|disable|delete)
            [ -n "${1:-}" ] || { apm_err "用法: sing-box $_sub 实例ID"; return 2; }
            singbox_change "$1" "$_sub"
            ;;
        set)
            [ -n "${1:-}" ] || { apm_err "用法: sing-box set 实例ID 键 值"; return 2; }
            _id=$1
            shift
            singbox_change "$_id" set "$@"
            ;;
        reload|adopt|migrate)
            apm_err "sing-box $_sub 尚未实现"
            return 3
            ;;
        *) apm_err "未知的 sing-box 子命令: $_sub"; return 2 ;;
    esac
}
