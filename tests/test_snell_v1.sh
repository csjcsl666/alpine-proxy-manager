# shellcheck shell=sh
# 1.0.0 Snell 专项: 官方配置键 PSK 规则 mode 与 DNS 偏好 Surge 单行 snell:// 分享链接 ShadowTLS 前置层
# 官方行为依据来自对官方 v6.0.0 二进制的沙盒实测 (见 docs/research/snell-1.0.0-development.md)
# 全部在模拟系统中进行 PSK 与密码均为虚构
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
t_load common environment state core model policy txn report client snell snellnet snellstls

PM="$T_ROOT/bin/proxy-manager"
if ! mk_elf_stub "$T_TMP/probe" "probe"; then
    t_skip "ELF 桩只支持 x86_64, test_snell_v1.sh 全部跳过"
    t_done
    exit $?
fi

MSG_OK='2026-01-01 00:00:00.000000 [server_main] <NOTIFY> snell-server v6.0.0 (Aug  7 2026)'
ZIPS=$T_TMP/zips
DL=$T_TMP/dl
mk_dl_shim "$DL"
mk_snell_zip "$ZIPS" v6.0.0 "$MSG_OK"
# 假的 shadow-tls: 真实 ELF 桩 校验和用于固定值接缝
mk_elf_stub "$ZIPS/shadow-tls-x86_64-unknown-linux-musl" "shadow-tls stub"
STLS_SHA=$(sha256sum "$ZIPS/shadow-tls-x86_64-unknown-linux-musl" | awk '{ print $1 }')

new_m() {
    A=$T_TMP/$1
    rm -rf "$A"
    mk_sysroot "$A" alpine
    mk_sim_system "$A"
    K=$A/fake-rc
    mkdir -p "$K"
    echo stopped > "$K/state"
    : > "$K/dl.log"
    APM_SYSROOT=$A
    APM_FAKE_RC_DIR=$K
    APM_EUID=0
    APM_ARCH=x86_64
    APM_DOWNLOADER=$DL
    APM_TEST_ZIPS=$ZIPS
    APM_TEST_DL_LOG=$K/dl.log
    APM_SNELL_WAIT=1
    APM_STLS_WAIT=1
    APM_STLS_SHA256=$STLS_SHA
    APM_STLS_URL=https://example.invalid/shadow-tls-x86_64-unknown-linux-musl
    export APM_SYSROOT APM_FAKE_RC_DIR APM_EUID APM_ARCH APM_DOWNLOADER APM_TEST_ZIPS APM_TEST_DL_LOG APM_SNELL_WAIT APM_STLS_WAIT APM_STLS_SHA256 APM_STLS_URL
    unset APM_VAR APM_ETC APM_BACKUP_DIR APM_BACKUP_KEEP
}
conf=/etc/snell/snell-server.conf
CONF() { printf '%s' "$A$conf"; }
psk_of() { sed -n 's/^psk = //p' "$(CONF)"; }
count_calls() { grep -c "^snell $1\$" "$K/calls" 2>/dev/null || true; }

# 校验器直接测试
V() { printf '[snell-server]\nlisten = 0.0.0.0:20000\npsk = AbCdEfGhIjKl1234\n%b' "$1" > "$T_TMP/v.conf"; snell_validate_config "$T_TMP/v.conf" >/dev/null 2>&1; }
vpsk() { printf '[snell-server]\nlisten = 0.0.0.0:20000\npsk = %s\n' "$1" > "$T_TMP/v.conf"; snell_validate_config "$T_TMP/v.conf" >/dev/null 2>&1; }

printf '== 官方合法配置键 全部被接受\n'
assert_ok "dns" V 'dns = 1.1.1.1,2606:4700:4700::1111\n'
assert_ok "egress-interface" V 'egress-interface = eth0\n'
assert_ok "ipv6 已弃用键 false" V 'ipv6 = false\n'
assert_ok "ipv6 已弃用键 true" V 'ipv6 = true\n'
assert_ok "ipv-preference 别名" V 'ipv-preference = ipv4-only\n'
assert_ok "dns-ip-preference 五个取值之一" V 'dns-ip-preference = prefer-ipv6\n'
assert_ok "mode unshaped" V 'mode = unshaped\n'
assert_ok "mode unsafe-raw" V 'mode = unsafe-raw\n'
assert_ok "别名与主键取值相同" V 'ipv-preference = ipv4-only\ndns-ip-preference = ipv4-only\n'
printf '== 非法取值与结构一律拒绝\n'
assert_fail "mode 非法" V 'mode = foo\n'
assert_fail "dns-ip-preference 非法 (官方二进制会静默回落 default)" V 'dns-ip-preference = ipv4-first\n'
assert_fail "ipv-preference 非法" V 'ipv-preference = x\n'
assert_fail "别名与主键冲突" V 'ipv-preference = ipv4-only\ndns-ip-preference = prefer-ipv6\n'
assert_fail "ipv6 非 true false (官方二进制当作 ipv4-only)" V 'ipv6 = maybe\n'
assert_fail "dns 带端口 (官方二进制段错误)" V 'dns = 1.1.1.1:53\n'
assert_fail "dns 非地址 (官方二进制段错误)" V 'dns = notanip\n'
assert_fail "dns 重复地址" V 'dns = 1.1.1.1,1.1.1.1\n'
assert_fail "egress-interface 过长" V 'egress-interface = aaaaaaaaaaaaaaaaaaaa\n'
assert_fail "未知键" V 'foo = bar\n'
assert_fail "v4 v5 的 obfs 键 v6 不支持" V 'obfs = http\n'
assert_fail "重复键" V 'mode = default\nmode = unshaped\n'
printf '== PSK 规则 官方 12 到 255 字节\n'
assert_fail "11 字节" vpsk aaaaaaaaaaa
assert_ok "12 字节" vpsk aaaaaaaaaaaa
assert_ok "255 字节" vpsk "$(head -c 255 /dev/zero | tr '\0' x)"
assert_fail "256 字节" vpsk "$(head -c 256 /dev/zero | tr '\0' x)"
assert_ok "特殊字符 + / =" vpsk 'abcd+efgh/ijkl=mn'
assert_ok "特殊字符 # % & * !" vpsk 'abcd#efgh%ijkl&mn*!'
assert_fail "含空格" vpsk 'abcdefgh ijklmn'
assert_fail "含非 ASCII" vpsk 'abcdefgh密钥密钥密钥'
assert_ok "旧版 16 到 128 位字母数字的 PSK 仍然有效" vpsk 'MultiListenFakePskAAAA0123456789'

printf '== 默认版本 与 安装选项\n'
new_m a
OUT=$("$PM" snell install --port 20000 --mode unshaped --dns-ip-preference prefer-ipv6 --name 'My Snell' --public-host 203.0.113.9 --public-port 30000 2>&1)
assert_eq "install 成功" 0 $?
assert_contains "下载的是 v6.0.0" "$(cat "$K/dl.log")" "snell-server-v6.0.0-linux-amd64.zip"
assert_eq "元数据 exact_release" v6.0.0 "$(kv_get "$A/var/lib/alpine-proxy-manager/cores/snell.meta" exact_release)"
assert_eq "元数据 instance_name" "My Snell" "$(kv_get "$A/var/lib/alpine-proxy-manager/cores/snell.meta" instance_name)"
assert_contains "配置 mode 显式写入" "$(cat "$(CONF)")" "mode = unshaped"
assert_contains "配置 dns-ip-preference 显式写入" "$(cat "$(CONF)")" "dns-ip-preference = prefer-ipv6"
assert_contains "安装输出 mode" "$OUT" "mode：unshaped"
assert_contains "安装输出 DNS 偏好" "$OUT" "DNS 地址族偏好：prefer-ipv6"
assert_contains "安装结果给出 Surge 单行 (PSK 是生成的)" "$OUT" "My Snell = snell, 203.0.113.9, 30000, psk="
assert_contains "Surge 单行带 version 与 mode" "$OUT" "version=6, mode=unshaped"
assert_contains "mode 非 default 时分享链接拒绝并说明" "$OUT" "没有已确认的 mode 参数"
assert_eq "配置权限" 640 "$(stat -c %a "$(CONF)")"
printf '== 非法安装参数\n'
new_m b
"$PM" snell install --mode foo >/dev/null 2>&1; assert_eq "mode 非法" 2 $?
"$PM" snell install --dns-ip-preference x >/dev/null 2>&1; assert_eq "dns 偏好非法" 2 $?
"$PM" snell install --public-host 203.0.113.9 >/dev/null 2>&1; assert_eq "只给 public-host" 2 $?
assert_fail "没有留下元数据" test -e "$A/var/lib/alpine-proxy-manager/cores/snell.meta"

printf '== 默认安装 default 模式 与 snell:// 链接\n'
new_m c
printf 'Ab1!x#y%%z&q*w+/=\n' | "$PM" snell install --port 20000 --psk-stdin --public-host snell.example.com --public-port 8443 >/dev/null 2>&1
assert_eq "install 成功" 0 $?
assert_contains "默认 mode 显式写成 default" "$(cat "$(CONF)")" "mode = default"
assert_contains "默认 dns-ip-preference 显式写成 default" "$(cat "$(CONF)")" "dns-ip-preference = default"
SURGE=$("$PM" snell export surge 2>/dev/null)
assert_eq "Surge 单行" 'Snell = snell, snell.example.com, 8443, psk=Ab1!x#y%z&q*w+/=, version=6, mode=default' "$SURGE"
URL=$("$PM" snell export url 2>/dev/null)
assert_eq "snell:// 链接 PSK 百分号编码 显式 version" 'snell://Ab1%21x%23y%25z%26q%2Aw%2B%2F%3D@snell.example.com:8443?version=6#Snell' "$URL"
"$PM" snell config set name '测试节点' >/dev/null 2>&1
assert_eq "改名成功" 0 $?
assert_eq "中文名称按 UTF-8 字节编码" 'snell://Ab1%21x%23y%25z%26q%2Aw%2B%2F%3D@snell.example.com:8443?version=6#%E6%B5%8B%E8%AF%95%E8%8A%82%E7%82%B9' "$("$PM" snell export url 2>/dev/null)"
assert_eq "Surge 单行使用新名称" '测试节点 = snell, snell.example.com, 8443, psk=Ab1!x#y%z&q*w+/=, version=6, mode=default' "$("$PM" snell export surge 2>/dev/null)"
assert_eq "改名没有重启 Snell" 0 "$(count_calls restart)"
"$PM" snell endpoint set '[2001:db8::10]' 8443 >/dev/null 2>&1
assert_contains "IPv6 链接加方括号" "$("$PM" snell export url 2>/dev/null)" '@[2001:db8::10]:8443?version=6'
assert_contains "IPv6 Surge 单行不加方括号" "$("$PM" snell export surge 2>/dev/null)" ', 2001:db8::10, 8443, psk='
printf 'Ab1,x "y\n' | "$PM" snell config set psk --stdin >/dev/null 2>&1
assert_eq "含逗号引号空格的 PSK 被配置拒绝 (空格)" 2 $?
printf 'Ab1,x"y12345\n' | "$PM" snell config set psk --stdin >/dev/null 2>&1
assert_eq "含逗号与引号的 PSK 允许写入服务端配置" 0 $?
"$PM" snell export surge >/dev/null 2>&1
assert_eq "但 Surge 单行拒绝导出" 1 $?
assert_contains "说明原因" "$("$PM" snell export surge 2>&1)" "无法安全写入 Surge 单行"
assert_contains "分享链接仍可导出 (百分号编码)" "$("$PM" snell export url 2>/dev/null)" 'snell://Ab1%2Cx%22y12345@'

printf '== 修改 mode 与 DNS 偏好 保留其他键\n'
new_m d
"$PM" snell install --port 20000 >/dev/null 2>&1
printf 'dns = 1.1.1.1\negress-interface = eth0\nipv-preference = default\n' >> "$(CONF)"
cp "$(CONF)" "$T_TMP/d.before"
"$PM" snell config set mode unshaped >/dev/null 2>&1
assert_eq "set mode 成功" 0 $?
assert_contains "mode 已改" "$(cat "$(CONF)")" "mode = unshaped"
assert_contains "dns 保留" "$(cat "$(CONF)")" "dns = 1.1.1.1"
assert_contains "egress-interface 保留" "$(cat "$(CONF)")" "egress-interface = eth0"
"$PM" snell config set dns-ip-preference ipv4-only >/dev/null 2>&1
assert_eq "set dns-ip-preference 成功" 0 $?
assert_contains "主键已改" "$(cat "$(CONF)")" "dns-ip-preference = ipv4-only"
assert_contains "别名同步改成同一个值 不留冲突" "$(cat "$(CONF)")" "ipv-preference = ipv4-only"
"$PM" snell config set dns 9.9.9.9,2620:fe::fe >/dev/null 2>&1
assert_eq "set dns 成功" 0 $?
"$PM" snell config set dns 9.9.9.9:53 >/dev/null 2>&1
assert_eq "dns 带端口被拒绝" 2 $?
"$PM" snell config set --unset dns >/dev/null 2>&1
assert_eq "unset dns 成功" 0 $?
assert_not_contains "dns 已移除" "$(cat "$(CONF)")" "dns ="
assert_contains "egress-interface 仍保留" "$(cat "$(CONF)")" "egress-interface = eth0"
"$PM" snell config set mode foo >/dev/null 2>&1; assert_eq "非法 mode 拒绝" 2 $?
"$PM" snell config set dns-ip-preference ipv4-first >/dev/null 2>&1; assert_eq "非法偏好拒绝" 2 $?
assert_ok "export info 在存在官方合法键时仍可用" "$PM" snell export info
assert_contains "info 展示生效 mode" "$("$PM" snell export info 2>&1)" "mode：unshaped (配置文件)"
OUT=$("$PM" snell info 2>&1)
assert_contains "info 展示协议模式" "$OUT" "协议模式：unshaped (配置文件)"
assert_contains "info 展示 DNS 偏好" "$OUT" "DNS 地址族偏好：ipv4-only (配置文件)"
assert_contains "info 展示自定义出口网卡" "$OUT" "出口网卡：eth0"
assert_contains "info 展示 ShadowTLS 未启用" "$OUT" "ShadowTLS：未启用"

printf '== 配置里没写 mode 的历史实例 按官方默认展示\n'
new_m e
"$PM" snell install --port 20000 >/dev/null 2>&1
sed -i '/^mode = /d; /^dns-ip-preference = /d' "$(CONF)"
OUT=$("$PM" snell info 2>&1)
assert_contains "未写 mode 显示官方默认" "$OUT" "协议模式：default (官方默认值 配置文件未写)"
assert_contains "未写偏好显示官方默认" "$OUT" "DNS 地址族偏好：default (官方默认值 配置文件未写)"
printf 'ipv6 = false\n' >> "$(CONF)"
assert_contains "已弃用 ipv6 键推导为 ipv4-only" "$("$PM" snell info 2>&1)" "DNS 地址族偏好：ipv4-only (由已弃用的 ipv6 键推导)"

printf '== 磁盘配置在服务启动后被改过 不说成生效配置\n'
new_m f
"$PM" snell install --port 20000 >/dev/null 2>&1
touch -d '2000-01-01' "$A/proc/23755" 2>/dev/null
sed -i 's/^mode = default/mode = unshaped/' "$(CONF)"
assert_contains "提示磁盘值不一定是运行值" "$("$PM" snell info 2>&1)" "配置文件在服务启动之后被修改过"

printf '== 已有 rc2 实例更新到 v6.0.0 二进制相同 只更新元数据\n'
mk_snell_zip "$ZIPS" v6.0.0rc2 "$MSG_OK"
new_m h
"$PM" snell install --port 20000 --release v6.0.0rc2 >/dev/null 2>&1
assert_eq "rc2 安装" v6.0.0rc2 "$(kv_get "$A/var/lib/alpine-proxy-manager/cores/snell.meta" exact_release)"
core_discover snell; PID0=$CF_PID
: > "$K/calls"
cp "$(CONF)" "$T_TMP/h.conf.before"
OUT=$("$PM" snell update 2>&1)
assert_eq "update 成功" 0 $?
assert_contains "说明二进制相同" "$OUT" "新旧二进制完全相同"
assert_eq "元数据更新为 v6.0.0" v6.0.0 "$(kv_get "$A/var/lib/alpine-proxy-manager/cores/snell.meta" exact_release)"
assert_eq "没有停止或重启" 000 "$(count_calls stop)$(count_calls restart)$(count_calls start)"
core_discover snell
assert_eq "PID 不变" "$PID0" "$CF_PID"
assert_eq "配置不变" "$(cksum < "$T_TMP/h.conf.before")" "$(cksum < "$(CONF)")"
assert_fail "没有遗留 .old" test -e "$A/usr/local/bin/snell-server.old"

printf '== ShadowTLS 默认不安装不启用\n'
new_m g
"$PM" snell install --port 20000 >/dev/null 2>&1
assert_fail "没有 ShadowTLS 二进制" test -e "$A/usr/local/lib/alpine-proxy-manager/ext/shadow-tls"
assert_fail "没有 ShadowTLS 服务脚本" test -e "$A/etc/init.d/snell-shadowtls"
assert_fail "没有 ShadowTLS 状态文件" test -e "$A/etc/alpine-proxy-manager/snell-shadowtls.conf"
assert_contains "状态 未启用" "$("$PM" snell shadowtls status 2>&1)" "ShadowTLS：未启用"

printf '== 握手服务器检测 (真实缺陷回归: 检测结果曾因子 shell 丢失 set -u 下直接报错)\n'
mkdir -p "$A/usr/bin"
printf '#!/bin/sh\n[ -e "%s/nc_fail" ] && exit 1\nexit 0\n' "$K" > "$A/usr/bin/nc"
printf '#!/bin/sh\n[ -e "%s/no_tls13" ] && exit 1\nexit 0\n' "$K" > "$A/usr/bin/openssl"
chmod +x "$A/usr/bin/nc" "$A/usr/bin/openssl"
: > "$K/nc_fail"
OUT=$("$PM" snell shadowtls enable --handshake www.example.com 2>&1)
assert_eq "握手服务器连不上时拒绝" 1 $?
assert_contains "说明无法连接" "$OUT" "无法连接"
assert_fail "拒绝后没有安装二进制" test -e "$A/usr/local/lib/alpine-proxy-manager/ext/shadow-tls"
rm -f "$K/nc_fail"; : > "$K/no_tls13"
OUT=$("$PM" snell shadowtls enable --handshake www.example.com 2>&1)
assert_eq "严格模式下不支持 TLS 1.3 拒绝" 1 $?
assert_contains "说明 TLS 1.3" "$OUT" "不支持 TLS 1.3"
assert_fail "没有改 Snell 监听" grep -q 'listen = 127.0.0.1' "$(CONF)"
OUT=$("$PM" snell shadowtls enable --handshake www.example.com --no-strict 2>&1)
assert_eq "--no-strict 允许" 0 $?
"$PM" snell shadowtls disable >/dev/null 2>&1
rm -f "$K/no_tls13"
OUT=$("$PM" snell shadowtls enable --handshake www.example.com 2>&1)
assert_eq "检测全部通过时启用 (不带 --no-check)" 0 $?
"$PM" snell shadowtls disable >/dev/null 2>&1
rm -f "$A/usr/bin/nc" "$A/usr/bin/openssl"
OUT=$("$PM" snell shadowtls enable --handshake www.example.com 2>&1)
assert_eq "没有 nc 与 openssl 时不阻塞" 0 $?
assert_contains "提示无法检测 TLS 1.3" "$OUT" "没有 openssl 无法检测"
"$PM" snell shadowtls disable >/dev/null 2>&1
rm -f "$A/usr/local/lib/alpine-proxy-manager/ext/shadow-tls"
printf '== ShadowTLS 启用\n'
"$PM" snell shadowtls enable >/dev/null 2>&1
assert_eq "没有握手服务器时拒绝" 2 $?
"$PM" snell shadowtls enable --handshake 'bad host' >/dev/null 2>&1
assert_eq "握手服务器非法" 2 $?
assert_fail "拒绝后没有安装任何东西" test -e "$A/usr/local/lib/alpine-proxy-manager/ext/shadow-tls"
OUT=$("$PM" snell shadowtls enable --handshake www.example.com --no-check 2>&1)
assert_eq "enable 成功" 0 $?
STF=$A/etc/alpine-proxy-manager/snell-shadowtls.conf
JS=$A/etc/snell/shadow-tls.json
assert_contains "输出 公网入口" "$OUT" "公网入口：0.0.0.0:20000"
assert_contains "输出 内部后端是回环" "$OUT" "内部后端：Snell 127.0.0.1:"
assert_contains "密码只显示一次 输出里有" "$OUT" "ShadowTLS 密码："
PW=$(kv_get "$STF" password)
assert_eq "密码 32 位" 32 "${#PW}"
assert_eq "状态文件 0600" 600 "$(stat -c %a "$STF")"
assert_eq "JSON 0640" 640 "$(stat -c %a "$JS")"
assert_contains "JSON 的 v3 严格模式" "$(cat "$JS")" '"v3":true,"strict":true'
assert_contains "JSON 的 tls_addr 是对象" "$(cat "$JS")" '"tls_addr":{"dispatch":{},"fallback":"www.example.com:443","wildcard_sni":"off"}'
BP=$(kv_get "$STF" backend_port)
assert_contains "Snell 只监听回环" "$(cat "$(CONF)")" "listen = 127.0.0.1:$BP"
assert_eq "前置层公网入口沿用原端口" 20000 "$(kv_get "$STF" listen_port)"
assert_eq "保存了原监听用于恢复" "0.0.0.0:20000" "$(kv_get "$STF" saved_listen)"
assert_contains "OpenRC 脚本依赖 snell" "$(cat "$A/etc/init.d/snell-shadowtls")" "need net snell"
assert_contains "OpenRC 脚本使用配置文件而不是命令行密码" "$(cat "$A/etc/init.d/snell-shadowtls")" 'command_args="config -c /etc/snell/shadow-tls.json"'
assert_not_contains "OpenRC 脚本里没有密码" "$(cat "$A/etc/init.d/snell-shadowtls")" "$PW"
assert_contains "OpenRC 脚本回退 epoll" "$(cat "$A/etc/init.d/snell-shadowtls")" "MONOIO_FORCE_LEGACY_DRIVER=1"
assert_contains "加入 default 运行级别" "$(cat "$K/calls")" "rc-update add snell-shadowtls default"
assert_not_contains "进程命令行没有密码" "$(tr '\0' ' ' < "$A/proc/24755/cmdline")" "$PW"
core_discover snell
assert_eq "Snell 运行" running "$CF_STATE"
assert_contains "状态 已启用" "$("$PM" snell shadowtls status 2>&1)" "ShadowTLS：已启用 (v3)"
assert_not_contains "状态不含密码" "$("$PM" snell shadowtls status 2>&1)" "$PW"
assert_not_contains "info 不含密码" "$("$PM" snell info 2>&1)" "$PW"
assert_not_contains "export info 默认不含密码" "$("$PM" snell export info 2>&1)" "$PW"
printf '== ShadowTLS 导出\n'
"$PM" snell endpoint set 203.0.113.9 30000 >/dev/null 2>&1
S=$("$PM" snell export surge 2>/dev/null)
assert_contains "Surge 单行带 ShadowTLS 参数" "$S" ", shadow-tls-password=$PW, shadow-tls-sni=www.example.com, shadow-tls-version=3"
assert_contains "Surge 单行端口是公网入口端口" "$S" "snell, 203.0.113.9, 30000, psk="
"$PM" snell export url >/dev/null 2>&1
assert_eq "启用 ShadowTLS 时链接拒绝 不静默丢弃参数" 3 $?
assert_contains "链接拒绝原因" "$("$PM" snell export url 2>&1)" "没有已确认的 ShadowTLS 参数"
printf '== 启用期间禁止把后端暴露\n'
"$PM" snell config set listen 0.0.0.0:20001 >/dev/null 2>&1; assert_eq "listen 拒绝" 4 $?
"$PM" snell config set port 20001 >/dev/null 2>&1; assert_eq "port 拒绝" 4 $?
"$PM" snell config set family dual >/dev/null 2>&1; assert_eq "family 拒绝" 4 $?
assert_contains "Snell 仍是回环" "$(cat "$(CONF)")" "listen = 127.0.0.1:$BP"
printf '== Snell 重启后 前置层被确认在运行\n'
"$PM" snell restart >/dev/null 2>&1
assert_eq "restart 成功" 0 $?
assert_eq "前置层仍在监听" started "$(cat "$K/state-snell-shadowtls")"
printf '== 修改前置层参数\n'
"$PM" snell shadowtls set handshake cloud.example.net:8443 >/dev/null 2>&1
assert_eq "set handshake 成功" 0 $?
assert_contains "JSON 已更新" "$(cat "$JS")" '"fallback":"cloud.example.net:8443"'
assert_eq "状态文件同步" cloud.example.net "$(kv_get "$STF" handshake_host)"
printf 'MyOwnStlsPw0123456789abc\n' | "$PM" snell shadowtls set password --stdin >/dev/null 2>&1
assert_eq "set password --stdin" MyOwnStlsPw0123456789abc "$(kv_get "$STF" password)"
"$PM" snell shadowtls set password MyOwnStlsPw0123456789abc >/dev/null 2>&1
assert_eq "密码不接受命令行明文" 2 $?
"$PM" snell shadowtls set port 30001 >/dev/null 2>&1
assert_eq "set port 成功" 0 $?
assert_contains "JSON 入口端口更新" "$(cat "$JS")" '"listen":"0.0.0.0:30001"'
printf '== 失败回滚\n'
cp "$STF" "$T_TMP/stf.before"; cp "$JS" "$T_TMP/js.before"
: > "$K/fail_restart-snell-shadowtls"; : > "$K/fail_start-snell-shadowtls"
"$PM" snell shadowtls set handshake bad.example.org >/dev/null 2>&1
assert_eq "前置层起不来 set 失败" 1 $?
rm -f "$K/fail_restart-snell-shadowtls" "$K/fail_start-snell-shadowtls"
assert_eq "状态文件恢复" "$(cksum < "$T_TMP/stf.before")" "$(cksum < "$STF")"
assert_eq "JSON 恢复" "$(cksum < "$T_TMP/js.before")" "$(cksum < "$JS")"
printf '== 禁用\n'
OUT=$("$PM" snell shadowtls disable 2>&1)
assert_eq "disable 成功" 0 $?
assert_contains "Snell 恢复原监听" "$(cat "$(CONF)")" "listen = 0.0.0.0:20000"
assert_fail "状态文件已删除" test -e "$STF"
assert_fail "JSON 已删除" test -e "$JS"
assert_fail "服务脚本已删除" test -e "$A/etc/init.d/snell-shadowtls"
assert_contains "从运行级别移除" "$(cat "$K/calls")" "rc-update del snell-shadowtls default"
assert_eq "前置层已停止" stopped "$(cat "$K/state-snell-shadowtls")"
assert_fail "没有 ShadowTLS 进程" test -e "$A/proc/24755"
core_discover snell
assert_eq "Snell 运行" running "$CF_STATE"
assert_not_contains "导出里不再有 ShadowTLS" "$("$PM" snell export surge 2>/dev/null)" "shadow-tls"
assert_contains "禁用后链接可用" "$("$PM" snell export url 2>/dev/null)" "?version=6"
printf '== 启用失败整体回滚 Snell 恢复原监听\n'
cp "$(CONF)" "$T_TMP/conf.before"
: > "$K/fail_start-snell-shadowtls"
"$PM" snell shadowtls enable --handshake www.example.com --no-check >/dev/null 2>&1
assert_eq "前置层起不来 enable 失败" 1 $?
rm -f "$K/fail_start-snell-shadowtls"
assert_eq "Snell 配置逐字节恢复" "$(cksum < "$T_TMP/conf.before")" "$(cksum < "$(CONF)")"
assert_fail "没有残留状态文件" test -e "$STF"
assert_fail "没有残留服务脚本" test -e "$A/etc/init.d/snell-shadowtls"
assert_fail "没有残留 JSON" test -e "$JS"
core_discover snell
assert_eq "Snell 仍运行" running "$CF_STATE"
printf '== 校验和不匹配拒绝安装\n'
rm -f "$A/usr/local/lib/alpine-proxy-manager/ext/shadow-tls"
APM_STLS_SHA256=0000000000000000000000000000000000000000000000000000000000000000 "$PM" snell shadowtls enable --handshake www.example.com --no-check >/dev/null 2>&1
assert_eq "SHA256 不匹配被拒绝" 1 $?
assert_fail "没有安装二进制" test -e "$A/usr/local/lib/alpine-proxy-manager/ext/shadow-tls"
assert_eq "Snell 配置没有被改动" "$(cksum < "$T_TMP/conf.before")" "$(cksum < "$(CONF)")"
printf '== 卸载 Snell 时先禁用 ShadowTLS\n'
"$PM" snell shadowtls enable --handshake www.example.com --no-check >/dev/null 2>&1
assert_eq "再次启用" 0 $?
"$PM" snell uninstall >/dev/null 2>&1
assert_eq "uninstall 成功" 0 $?
assert_fail "前置层状态文件已清理" test -e "$STF"
assert_fail "前置层服务脚本已清理" test -e "$A/etc/init.d/snell-shadowtls"
assert_contains "保留的配置已恢复公网监听" "$(cat "$(CONF)")" "listen = 0.0.0.0:20000"
"$PM" snell install >/dev/null 2>&1
"$PM" snell shadowtls enable --handshake www.example.com --no-check >/dev/null 2>&1
"$PM" snell uninstall --purge >/dev/null 2>&1
assert_fail "purge 删除前置层二进制" test -e "$A/usr/local/lib/alpine-proxy-manager/ext/shadow-tls"
assert_fail "purge 删除 JSON" test -e "$JS"

t_done
