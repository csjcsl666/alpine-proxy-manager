#!/bin/sh
# shellcheck shell=sh
# VLESS Protocol Instance (TCP 加 REALITY 加 xtls-rprx-vision, 没有证书): 凭据模型, 生成, 导出, 与其他四协议共存, 事务回滚, 私钥安全
# 这里的 Core 是模拟的 (只模拟 version check generate), 真实流量与真实 REALITY 握手见 tests/official-singbox-vless-smoke.sh
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
t_load common environment state core model policy txn report client snell singbox sbhealth

PM="$T_ROOT/bin/proxy-manager"
if ! mk_elf_stub "$T_TMP/probe" "probe"; then
    t_skip "ELF 桩只支持 x86_64, test_singbox_vless.sh 全部跳过"
    t_done
    exit $?
fi
# shellcheck source=tests/sb_common.sh
. "$(dirname "$0")/sb_common.sh"

INST() { printf '%s/etc/alpine-proxy-manager/instances/%s.conf' "$A" "$1"; }
CFG() { cat "$A/etc/sing-box/config.json"; }
UU_OF() { kv_get "$(INST "$1")" credential.uuid; }
PRIV_OF() { kv_get "$(INST "$1")" credential.private_key; }
PUB_OF() { kv_get "$(INST "$1")" tls.reality_public_key; }
SID_OF() { kv_get "$(INST "$1")" tls.reality_short_id; }
leaks() { # 秘密 允许的位置
    grep -rl "$1" "$A" 2>/dev/null | while IFS= read -r f; do
        ok=0
        for a in $2; do
            # shellcheck disable=SC2254
            case $f in $a) ok=1 ;; esac
        done
        [ "$ok" = 1 ] || printf '%s\n' "$f"
    done
}
ready() { new_s "$1"; "$PM" sing-box install >/dev/null 2>&1; }
listen_of() { core_discover singbox; printf '%s' "$CF_LISTEN"; }
UUID_RE='^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'
KEY_RE='^[A-Za-z0-9_-]{43}$'

# ---- 纯函数 ----
kv() { _sb_valid_reality_key "$1" && echo yes || echo no; }
assert_eq "合法 REALITY 密钥" yes "$(kv WmSJRtauTLc2ZD-lqqSPiiDTEUDsQ3imFvpGZN3usmM)"
assert_eq "42 个字符被拒绝" no "$(kv WmSJRtauTLc2ZD-lqqSPiiDTEUDsQ3imFvpGZN3usm)"
assert_eq "44 个字符被拒绝" no "$(kv WmSJRtauTLc2ZD-lqqSPiiDTEUDsQ3imFvpGZN3usmMM)"
assert_eq "含填充等号被拒绝" no "$(kv WmSJRtauTLc2ZD-lqqSPiiDTEUDsQ3imFvpGZN3usm=)"
assert_eq "含加号被拒绝 (标准 base64 不是 base64url)" no "$(kv WmSJRtauTLc2ZD+lqqSPiiDTEUDsQ3imFvpGZN3usmM)"
assert_eq "空值被拒绝" no "$(kv '')"
sid() { _sb_valid_short_id "$1" && echo yes || echo no; }
assert_eq "16 位 short id" yes "$(sid 0123456789abcdef)"
assert_eq "2 位 short id" yes "$(sid ab)"
assert_eq "奇数长度被拒绝" no "$(sid abc)"
assert_eq "大写被拒绝" no "$(sid ABCD)"
assert_eq "超过 16 位被拒绝" no "$(sid 0123456789abcdef00)"
assert_eq "空 short id 被拒绝 (空值表示不校验)" no "$(sid '')"
assert_eq "非十六进制被拒绝" no "$(sid zz)"
S1=$(_sb_gen_short_id)
assert_eq "生成的 short id 合法" yes "$(sid "$S1")"
assert_eq "生成的 short id 长度 16" 16 "${#S1}"
if [ "$S1" != "$(_sb_gen_short_id)" ]; then t_pass "两次生成的 short id 不同"; else t_fail "两次生成的 short id 不同"; fi
hs() { _sb_valid_hs_host "$1" && echo yes || echo no; }
assert_eq "域名握手目标" yes "$(hs www.example.com)"
assert_eq "带端口的写法被拒绝" no "$(hs www.example.com:443)"
assert_eq "含空格被拒绝" no "$(hs 'a b')"
assert_eq "带路径被拒绝" no "$(hs example.com/x)"
assert_eq "类型到传输层" tcp "$(_sb_type_protos vless)"
assert_eq "类型到前缀" VLESS "$(_sb_type_prefix vless)"
assert_ok "REALITY 类型" _sb_type_reality vless
assert_fail "vless 不使用证书 TLS" _sb_type_tls vless
assert_fail "anytls 不是 REALITY" _sb_type_reality anytls

# ---- 配置生成 ----
G=$T_TMP/gen
mkdir -p "$G"
PRIV=aCTAyH3lNdzYtSl-9bnoE8cE_Tof6xH3J2DQqPkPV3o
PUB=WmSJRtauTLc2ZD-lqqSPiiDTEUDsQ3imFvpGZN3usmM
vl() { # 目录 ID 端口
    printf 'id=%s\nname=%s\ntype=vless\nenabled=true\nlisten=::\nlisten_port=%s\ncredential.uuid=11111111-2222-4333-8444-555555555555\ncredential.private_key=%s\ntls.mode=reality\ntls.server_name=www.example.com\ntls.handshake_server=www.example.com\ntls.handshake_port=443\ntls.reality_public_key=%s\ntls.reality_short_id=0123456789abcdef\ntransport.type=tcp\ntransport.flow=xtls-rprx-vision\n' "$2" "$2" "$3" "$PRIV" "$PUB" > "$1/$2.conf"
}
vl "$G" VLESS-01 20010
printf 'id=AnyTLS-01\nname=AnyTLS-01\ntype=anytls\nenabled=true\nlisten=::\nlisten_port=20010\ncredential.password=AnyTlsPasswordNumberOne0123456789\ntls.mode=self-signed\ntls.server_name=apm.local\ntls.certificate_path=/etc/sing-box/tls/AnyTLS-01.crt\ntls.key_path=/etc/sing-box/tls/AnyTLS-01.key\n' > "$G/AnyTLS-01.conf"
OUT=$(sb_generate_config "$G")
assert_contains "VLESS inbound 类型" "$OUT" '"type": "vless"'
assert_contains "VLESS uuid" "$OUT" '"uuid": "11111111-2222-4333-8444-555555555555"'
assert_contains "VLESS flow" "$OUT" '"flow": "xtls-rprx-vision"'
assert_contains "REALITY 启用" "$OUT" '"reality": {'
assert_contains "握手目标" "$OUT" '"server": "www.example.com"'
assert_contains "握手端口" "$OUT" '"server_port": 443'
assert_contains "私钥在服务端配置里" "$OUT" "\"private_key\": \"$PRIV\""
assert_contains "short_id 是数组" "$OUT" '"short_id": ["0123456789abcdef"]'
assert_not_contains "服务端配置不含公钥" "$OUT" "$PUB"
assert_not_contains "VLESS 没有证书路径" "$(printf '%s' "$OUT" | awk '/"type": "vless"/,/^    }/')" certificate_path
assert_eq "花括号配平" 0 "$(printf '%s' "$OUT" | awk 'BEGIN{d=0} {for(i=1;i<=length($0);i++){c=substr($0,i,1); if(c=="{")d++; if(c=="}")d--}} END{print d}')"
assert_eq "没有多余的尾逗号" 0 "$(printf '%s' "$OUT" | tr -d '\n ' | grep -c ',[]}]')"
assert_eq "生成结果稳定" "$(sb_generate_config "$G" | cksum)" "$(sb_generate_config "$G" | cksum)"
mkdir -p "$G.old"
cp "$G/AnyTLS-01.conf" "$G.old/"
OLDOUT=$(sb_generate_config "$G.old")
assert_eq "新增 VLESS 后 AnyTLS 块逐字节不变" 0 "$(sb_generate_config "$G" | awk '/"type": "anytls"/,/"key_path"/' | while IFS= read -r l; do printf '%s\n' "$OLDOUT" | grep -qF -- "$l" || echo miss; done | grep -c miss)"
assert_eq "期望监听 vless 只有 tcp" "tcp:20010 tcp:20010" "$(_sb_expected_ports "$G")"

sbv() { sb_instance_validate "$1" >/dev/null 2>&1; }
assert_ok "有效 VLESS 实例通过校验" sbv "$G/VLESS-01.conf"
bad() { # 名称 sed 表达式
    cp "$G/VLESS-01.conf" "$G/Bad-01.conf"
    sed -i 's/^id=.*/id=Bad-01/; s/^name=.*/name=Bad-01/' "$G/Bad-01.conf"
    sed -i "$2" "$G/Bad-01.conf"
    assert_fail "无效 VLESS 实例被拒绝: $1" sbv "$G/Bad-01.conf"
}
bad "缺少 uuid" '/^credential.uuid=/d'
bad "uuid 格式错误" 's/^credential.uuid=.*/credential.uuid=nope/'
bad "缺少私钥" '/^credential.private_key=/d'
bad "私钥长度错误" 's/^credential.private_key=.*/credential.private_key=short/'
bad "缺少公钥" '/^tls.reality_public_key=/d'
bad "缺少 short id" '/^tls.reality_short_id=/d'
bad "short id 奇数长度" 's/^tls.reality_short_id=.*/tls.reality_short_id=abc/'
bad "握手目标为空" 's/^tls.handshake_server=.*/tls.handshake_server=/'
bad "握手端口无效" 's/^tls.handshake_port=.*/tls.handshake_port=99999/'
bad "server_name 无效" 's/^tls.server_name=.*/tls.server_name=bad name/'
bad "flow 被改成别的值" 's/^transport.flow=.*/transport.flow=xtls-rprx-direct/'
bad "缺少 flow" '/^transport.flow=/d'
bad "tls.mode 不是 reality" 's/^tls.mode=.*/tls.mode=self-signed/'
# shellcheck disable=SC2016 # $a 是 sed 的 追加 命令 不是 shell 变量
bad "不允许 public.sni" '$a public.sni=other.example.com'
bad "端口低于 1025" 's/^listen_port=.*/listen_port=443/'
rm -f "$G/Bad-01.conf"

# ---- add ----
ready v1
OUT=$("$PM" sing-box add vless --port 20443 2>&1)
RC=$?
assert_eq "add vless 成功" 0 "$RC"
assert_contains "输出实例名" "$OUT" "已添加实例 VLESS-01"
assert_contains "输出协议" "$OUT" "协议：vless (tcp) REALITY 加 xtls-rprx-vision"
UU=$(UU_OF VLESS-01)
PRIV1=$(PRIV_OF VLESS-01)
PUB1=$(PUB_OF VLESS-01)
SID1=$(SID_OF VLESS-01)
assert_eq "自动生成的 UUID 合法" 1 "$(printf '%s\n' "$UU" | grep -Ec "$UUID_RE")"
assert_eq "私钥格式" 1 "$(printf '%s\n' "$PRIV1" | grep -Ec "$KEY_RE")"
assert_eq "公钥格式" 1 "$(printf '%s\n' "$PUB1" | grep -Ec "$KEY_RE")"
assert_eq "short id 格式" yes "$(sid "$SID1")"
assert_eq "默认握手目标" "$SB_REALITY_DEFAULT_HS" "$(kv_get "$(INST VLESS-01)" tls.handshake_server)"
assert_eq "默认 server-name 跟随握手目标" "$SB_REALITY_DEFAULT_HS" "$(kv_get "$(INST VLESS-01)" tls.server_name)"
assert_eq "握手端口默认 443" 443 "$(kv_get "$(INST VLESS-01)" tls.handshake_port)"
assert_eq "实例文件权限" 600 "$(stat -c %a "$(INST VLESS-01)")"
assert_contains "输出公钥" "$OUT" "公钥：$PUB1"
assert_contains "输出 UUID" "$OUT" "UUID：$UU"
assert_not_contains "私钥不出现在 add 输出" "$OUT" "$PRIV1"
assert_contains "说明私钥不显示" "$OUT" "私钥已自动生成并保存在服务端"
assert_contains "说明握手目标不联网检查" "$OUT" "添加时不联网检查"
assert_fail "没有生成证书" test -e "$A/etc/sing-box/tls/VLESS-01.crt"
assert_contains "配置含 vless inbound" "$(CFG)" '"type": "vless"'
assert_contains "配置含私钥 (服务端运行需要)" "$(CFG)" "$PRIV1"
LS=$(listen_of)
assert_contains "TCP 监听出现" "$LS" "tcp 0.0.0.0:20443"
assert_ok "官方 check 通过 (模拟)" "$A/usr/local/bin/sing-box" check -c "$A/etc/sing-box/config.json"
assert_eq "私钥只存在于实例文件 配置与受限的备份" "" "$(leaks "$PRIV1" "$A/etc/alpine-proxy-manager/instances/VLESS-01.conf $A/etc/sing-box/config.json $A/var/lib/alpine-proxy-manager/backups/config.json.bak.*")"
assert_not_contains "元数据不含私钥" "$(cat "$(META)")" "$PRIV1"
out=$("$PM" sing-box list)
assert_contains "list 显示 vless 监听中" "$out" "VLESS-01  vless  启用, 监听中"
assert_contains "list 显示握手目标" "$out" "REALITY 握手 $SB_REALITY_DEFAULT_HS"
out=$("$PM" sing-box show VLESS-01)
assert_contains "show REALITY" "$out" "TLS：REALITY (没有证书)"
assert_contains "show flow" "$out" "flow：xtls-rprx-vision"
assert_contains "show 私钥已配置" "$out" "REALITY 私钥：已配置"
assert_not_contains "show 没有密码行" "$out" "密码："
assert_contains "show 内部 TCP Listener" "$out" "内部 TCP Listener：正常"
all=$("$PM" sing-box status; "$PM" sing-box info; "$PM" sing-box list; "$PM" sing-box show VLESS-01; "$PM" core list; "$PM" status; "$PM" sing-box log 20 2>&1)
assert_not_contains "只读输出不含私钥" "$all" "$PRIV1"
assert_not_contains "只读输出不含私钥片段" "$all" "$(printf '%s' "$PRIV1" | cut -c1-10)"
assert_fail "没有违规动作" test -e "$K/violations"

# 自定义选项与手动凭据
OUT=$(printf '%s\n' "$PRIV" | "$PM" sing-box add vless --name Vless-Edge --listen 127.0.0.1 --port 20444 --handshake-server www.example.org --handshake-port 8443 --server-name sni.example.org --short-id abcd --uuid aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee --private-key-stdin --public-key "$PUB" 2>&1)
assert_contains "自定义名称" "$OUT" "已添加实例 Vless-Edge"
assert_eq "使用提供的私钥" "$PRIV" "$(PRIV_OF Vless-Edge)"
assert_eq "使用提供的公钥" "$PUB" "$(PUB_OF Vless-Edge)"
assert_eq "使用提供的 short id" abcd "$(SID_OF Vless-Edge)"
assert_eq "握手端口" 8443 "$(kv_get "$(INST Vless-Edge)" tls.handshake_port)"
assert_eq "server-name 独立于握手目标" sni.example.org "$(kv_get "$(INST Vless-Edge)" tls.server_name)"
assert_not_contains "提供的私钥不回显" "$OUT" "$PRIV"
assert_contains "模拟 Core 无法握手时说明没有核对配对" "$OUT" "没有核对配对"
OUT=$("$PM" sing-box add vless --port 20445 2>&1)
assert_contains "自动编号递增" "$OUT" "已添加实例 VLESS-02"
if [ "$(PRIV_OF VLESS-01)" != "$(PRIV_OF VLESS-02)" ] && [ "$(UU_OF VLESS-01)" != "$(UU_OF VLESS-02)" ]; then t_pass "两个实例的私钥与 UUID 都不同"; else t_fail "两个实例的私钥与 UUID 都不同"; fi
for a in "--port 443" "--listen bad" "--uuid BAD" "--handshake-server bad/host" "--handshake-server a:443" "--handshake-port 0" "--short-id abc" "--short-id ABCD" "--password-stdin" "--public-key $PUB" "--method aes-128-gcm" "--congestion-control bbr" "--bogus"; do
    # shellcheck disable=SC2086
    "$PM" sing-box add vless $a >/dev/null 2>&1
    assert_eq "参数错误 [$a] 返回 2" 2 $?
done
printf 'short\n' | "$PM" sing-box add vless --private-key-stdin --public-key "$PUB" >/dev/null 2>&1
assert_eq "无效私钥返回 2" 2 $?
printf '%s\n' "$PRIV" | "$PM" sing-box add vless --private-key-stdin >/dev/null 2>&1
assert_eq "手动私钥缺少公钥返回 2" 2 $?
printf '%s\n' "$PRIV" | "$PM" sing-box add vless --private-key-stdin --public-key short >/dev/null 2>&1
assert_eq "公钥无效返回 2" 2 $?
"$PM" sing-box add anytls --handshake-server www.example.com >/dev/null 2>&1
assert_eq "其他协议不接受 --handshake-server" 2 $?
"$PM" sing-box add anytls --short-id abcd >/dev/null 2>&1
assert_eq "其他协议不接受 --short-id" 2 $?
BEFORE=$(snap)
OUT=$("$PM" sing-box add vless --port 20443 2>&1)
assert_eq "TCP 端口重复被拒绝" 1 $?
assert_contains "重复提示" "$OUT" "tcp 端口 20443 已被其他实例使用"
assert_eq "拒绝后没有任何改动" "$BEFORE" "$(snap)"

# ---- 与其他四协议共存 ----
ready m1
"$PM" sing-box add anytls --port 20000 >/dev/null 2>&1
"$PM" sing-box add hysteria2 --port 20000 >/dev/null 2>&1
"$PM" sing-box add tuic --port 20001 >/dev/null 2>&1
"$PM" sing-box add shadowsocks --port 20002 >/dev/null 2>&1
"$PM" sing-box add vless --port 20003 >/dev/null 2>&1
assert_eq "五个协议实例并存" "1 1 1 1 1" "$(CFG | grep -c '"type": "anytls"') $(CFG | grep -c '"type": "hysteria2"') $(CFG | grep -c '"type": "tuic"') $(CFG | grep -c '"type": "shadowsocks"') $(CFG | grep -c '"type": "vless"')"
"$PM" sing-box add vless --port 20000 >/dev/null 2>&1
assert_eq "VLESS 与 AnyTLS 的 TCP 端口冲突被拒绝" 1 $?
"$PM" sing-box add vless --port 20002 >/dev/null 2>&1
assert_eq "VLESS 与 Shadowsocks 的 TCP 端口冲突被拒绝" 1 $?
"$PM" sing-box add vless --port 20001 >/dev/null 2>&1
assert_eq "VLESS 的 TCP 与 TUIC 的 UDP 同号端口不冲突" 0 $?
"$PM" sing-box disable VLESS-01 >/dev/null 2>&1
assert_eq "禁用 VLESS 后其他四协议仍在配置里" "1 1 1 1 1" "$(CFG | grep -c '"type": "anytls"') $(CFG | grep -c '"type": "hysteria2"') $(CFG | grep -c '"type": "tuic"') $(CFG | grep -c '"type": "shadowsocks"') $(CFG | grep -c '"type": "vless"')"
"$PM" sing-box enable VLESS-01 >/dev/null 2>&1
assert_eq "重新启用" 2 "$(CFG | grep -c '"type": "vless"')"
"$PM" sing-box delete VLESS-02 >/dev/null 2>&1
assert_eq "删除 VLESS 不影响其他协议" "1 1 1 1" "$(CFG | grep -c '"type": "anytls"') $(CFG | grep -c '"type": "hysteria2"') $(CFG | grep -c '"type": "tuic"') $(CFG | grep -c '"type": "shadowsocks"')"

# ---- set ----
ready s1
"$PM" sing-box add vless --port 20100 >/dev/null 2>&1
P0=$(PRIV_OF VLESS-01); B0=$(PUB_OF VLESS-01); S0=$(SID_OF VLESS-01)
"$PM" sing-box set VLESS-01 uuid --generate >/dev/null 2>&1
assert_eq "set uuid --generate" 1 "$(UU_OF VLESS-01 | grep -Ec "$UUID_RE")"
"$PM" sing-box set VLESS-01 short-id --generate >/dev/null 2>&1
if [ "$(SID_OF VLESS-01)" != "$S0" ]; then t_pass "short-id --generate 更换"; else t_fail "short-id --generate 更换"; fi
"$PM" sing-box set VLESS-01 short-id 00ff >/dev/null 2>&1
assert_eq "set short-id 指定值" 00ff "$(SID_OF VLESS-01)"
"$PM" sing-box set VLESS-01 short-id ZZ >/dev/null 2>&1
assert_eq "set short-id 无效返回 2" 2 $?
"$PM" sing-box set VLESS-01 handshake-server www.example.net 8443 >/dev/null 2>&1
assert_eq "set handshake-server" "www.example.net 8443 www.example.net" "$(kv_get "$(INST VLESS-01)" tls.handshake_server) $(kv_get "$(INST VLESS-01)" tls.handshake_port) $(kv_get "$(INST VLESS-01)" tls.server_name)"
assert_contains "握手目标写入配置" "$(CFG)" '"server": "www.example.net"'
"$PM" sing-box set VLESS-01 server-name sni.example.net >/dev/null 2>&1
assert_eq "set server-name 不碰证书" "sni.example.net" "$(kv_get "$(INST VLESS-01)" tls.server_name)"
assert_fail "set server-name 没有生成证书" test -e "$A/etc/sing-box/tls/VLESS-01.crt"
OUT=$("$PM" sing-box set VLESS-01 reality-key --generate 2>&1)
assert_eq "set reality-key --generate" 0 $?
if [ "$(PRIV_OF VLESS-01)" != "$P0" ] && [ "$(PUB_OF VLESS-01)" != "$B0" ]; then t_pass "私钥与公钥同时更换"; else t_fail "私钥与公钥同时更换"; fi
assert_contains "输出新公钥" "$OUT" "新公钥：$(PUB_OF VLESS-01)"
assert_not_contains "不输出新私钥" "$OUT" "$(PRIV_OF VLESS-01)"
printf '%s\n' "$PRIV" | "$PM" sing-box set VLESS-01 reality-key --stdin "$PUB" >/dev/null 2>&1
assert_eq "set reality-key --stdin" "$PRIV $PUB" "$(PRIV_OF VLESS-01) $(PUB_OF VLESS-01)"
printf 'short\n' | "$PM" sing-box set VLESS-01 reality-key --stdin "$PUB" >/dev/null 2>&1
assert_eq "reality-key 私钥无效返回 2" 2 $?
"$PM" sing-box set VLESS-01 password --generate >/dev/null 2>&1
assert_eq "vless 没有密码" 2 $?
"$PM" sing-box set VLESS-01 method aes-128-gcm >/dev/null 2>&1
assert_eq "vless 没有 method" 2 $?
"$PM" sing-box set VLESS-01 congestion-control bbr >/dev/null 2>&1
assert_eq "vless 没有拥塞控制" 2 $?
"$PM" sing-box add anytls --port 20101 >/dev/null 2>&1
"$PM" sing-box set AnyTLS-01 short-id 00ff >/dev/null 2>&1
assert_eq "其他协议没有 short-id" 2 $?
"$PM" sing-box set AnyTLS-01 reality-key --generate >/dev/null 2>&1
assert_eq "其他协议没有 reality-key" 2 $?
"$PM" sing-box set AnyTLS-01 handshake-server www.example.com >/dev/null 2>&1
assert_eq "其他协议没有 handshake-server" 2 $?
assert_ok "官方 check 通过 (模拟)" "$A/usr/local/bin/sing-box" check -c "$A/etc/sing-box/config.json"

# ---- 客户端导出 ----
ready e1
"$PM" sing-box add vless --port 20200 --handshake-server www.example.com >/dev/null 2>&1
PRIVE=$(PRIV_OF VLESS-01); PUBE=$(PUB_OF VLESS-01); SIDE=$(SID_OF VLESS-01); UUE=$(UU_OF VLESS-01)
assert_fail "没有 endpoint 时 export sing-box 失败" "$PM" sing-box export VLESS-01 sing-box
"$PM" sing-box endpoint VLESS-01 set 203.0.113.10 443 >/dev/null 2>&1
assert_eq "endpoint 设置成功" 0 $?
"$PM" sing-box endpoint VLESS-01 sni set other.example.com >/dev/null 2>&1
assert_eq "vless 不允许单独设置客户端 SNI" 2 $?
J=$("$PM" sing-box export VLESS-01 sing-box 2>/dev/null)
assert_contains "JSON 出站类型" "$J" '"type": "vless"'
assert_contains "JSON server" "$J" '"server": "203.0.113.10"'
assert_contains "JSON uuid" "$J" "\"uuid\": \"$UUE\""
assert_contains "JSON flow" "$J" '"flow": "xtls-rprx-vision"'
assert_contains "JSON server_name" "$J" '"server_name": "www.example.com"'
assert_contains "JSON utls" "$J" '"fingerprint": "chrome"'
assert_contains "JSON 公钥" "$J" "\"public_key\": \"$PUBE\""
assert_contains "JSON short_id" "$J" "\"short_id\": \"$SIDE\""
assert_not_contains "JSON 不含私钥" "$J" "$PRIVE"
assert_not_contains "JSON 没有 insecure" "$J" insecure
assert_eq "JSON 花括号配平" 0 "$(printf '%s' "$J" | awk 'BEGIN{d=0} {for(i=1;i<=length($0);i++){c=substr($0,i,1); if(c=="{")d++; if(c=="}")d--}} END{print d}')"
assert_eq "JSON 没有多余的尾逗号" 0 "$(printf '%s' "$J" | tr -d '\n ' | grep -c ',[]}]')"
R=$("$PM" sing-box export VLESS-01 sing-box --redacted 2>/dev/null)
assert_not_contains "redacted 不含 UUID" "$R" "$UUE"
assert_not_contains "redacted 不含 short id" "$R" "\"$SIDE\""
assert_not_contains "redacted 不含私钥" "$R" "$PRIVE"
"$PM" sing-box export VLESS-01 sing-box --embed-cert >/dev/null 2>&1
assert_eq "REALITY 没有证书可嵌入" 1 $?
U=$("$PM" sing-box export VLESS-01 url 2>/dev/null)
assert_eq "URL 格式" "vless://$UUE@203.0.113.10:443?encryption=none&flow=xtls-rprx-vision&security=reality&sni=www.example.com&fp=chrome&pbk=$PUBE&sid=$SIDE&type=tcp#VLESS-01" "$U"
assert_not_contains "URL 不含私钥" "$U" "$PRIVE"
S=$("$PM" sing-box export VLESS-01 show 2>&1)
assert_contains "show 公钥" "$S" "公钥：$PUBE"
assert_contains "show REALITY" "$S" "TLS：REALITY"
assert_not_contains "show 默认不含 short id" "$S" "$SIDE"
assert_not_contains "show 不含私钥" "$S" "$PRIVE"
S=$("$PM" sing-box export VLESS-01 show --secret 2>&1)
assert_contains "show --secret 含 short id" "$S" "short id：$SIDE"
assert_not_contains "show --secret 仍不含私钥" "$S" "$PRIVE"
S=$("$PM" sing-box export VLESS-01 secret 2>&1)
assert_contains "secret 含 UUID" "$S" "UUID：$UUE"
assert_contains "secret 含 short id" "$S" "short id：$SIDE"
assert_not_contains "secret 不含私钥" "$S" "$PRIVE"
allx=$("$PM" sing-box export VLESS-01 show --secret 2>&1; "$PM" sing-box export VLESS-01 secret 2>&1; "$PM" sing-box export VLESS-01 sing-box 2>&1; "$PM" sing-box export VLESS-01 url 2>&1; "$PM" sing-box endpoint VLESS-01 show 2>&1)
assert_not_contains "所有导出路径都不含私钥" "$allx" "$PRIVE"
assert_not_contains "所有导出路径都不含私钥片段" "$allx" "$(printf '%s' "$PRIVE" | cut -c1-10)"

# ---- 出口: 绑定 SOCKS Profile 与禁用, 不静默回退 DIRECT ----
ready g1
"$PM" sing-box add vless --port 20300 >/dev/null 2>&1
"$PM" sing-box socks add --server 192.0.2.10 --port 1080 --no-auth >/dev/null 2>&1
"$PM" sing-box egress VLESS-01 socks SOCKS-01 >/dev/null 2>&1
assert_eq "绑定出口成功" 0 $?
assert_contains "路由规则按入站 tag 走 SOCKS" "$(CFG)" '"inbound": ["VLESS-01"]'
assert_contains "走 SOCKS 出站" "$(CFG)" '"outbound": "apm-socks-SOCKS-01"'
"$PM" sing-box socks disable SOCKS-01 >/dev/null 2>&1
assert_contains "Profile 禁用后该入站被拒绝而不是回退 direct" "$(CFG | awk '/"inbound": \["VLESS-01"\]/,/}/')" '"action": "reject"'
"$PM" sing-box egress VLESS-01 direct >/dev/null 2>&1
assert_not_contains "回到直连后没有该入站的规则" "$(CFG)" '"inbound": ["VLESS-01"]'

# ---- 事务回滚 ----
ready t1
"$PM" sing-box add anytls --port 20900 >/dev/null 2>&1
"$PM" sing-box add vless --port 20901 >/dev/null 2>&1
OLDCFG=$(CFG)
OLDLS=$(listen_of)
rollback_ok() {
    assert_eq "$1: 配置恢复逐字节一致" "$OLDCFG" "$(CFG)"
    assert_eq "$1: 监听与旧状态一致" "$OLDLS" "$(listen_of)"
    assert_ok "$1: 服务仍在运行" running
}
BEFORE=$(snap)
touch "$K/check_fail"
"$PM" sing-box add vless --port 20902 >/dev/null 2>&1
assert_eq "check 失败时 add 返回非零" 1 $?
rm -f "$K/check_fail"
rollback_ok "add check 失败"
assert_eq "回滚后文件树一致" "$BEFORE" "$(snap)"
touch "$K/gen_fail"
"$PM" sing-box add vless --port 20903 >/dev/null 2>&1
assert_eq "生成 REALITY 密钥失败时 add 返回非零" 1 $?
rm -f "$K/gen_fail"
rollback_ok "密钥生成失败"
assert_eq "密钥生成失败后文件树一致" "$BEFORE" "$(snap)"
touch "$K/check_fail"
"$PM" sing-box set VLESS-01 reality-key --generate >/dev/null 2>&1
assert_eq "set reality-key check 失败返回非零" 1 $?
rm -f "$K/check_fail"
rollback_ok "set reality-key 失败"
touch "$K/check_fail"
"$PM" sing-box set VLESS-01 short-id --generate >/dev/null 2>&1
rm -f "$K/check_fail"
rollback_ok "set short-id 失败"

# ---- 降级保护: 旧版本不认识 vless 时拒绝写入 ----
ready d1
"$PM" sing-box add vless --port 20950 >/dev/null 2>&1
OLDTYPES=$SB_TYPES
SB_TYPES="anytls hysteria2 tuic shadowsocks"
OUT=$(sb_generate_config "$(state_instances_dir)" 2>&1)
assert_eq "旧版本 (不认识 vless) 拒绝生成配置" 1 $?
assert_contains "说明不认识的类型" "$OUT" "类型 vless"
SB_TYPES=$OLDTYPES

# ---- 手动密钥的配对核对 (真实握手核对见 official-singbox-vless-smoke.sh, 这里用测试开关模拟结果) ----
ready k1
BEFORE=$(snap)
printf '%s\n' "$PRIV" | APM_SB_PAIR_FORCE=mismatch "$PM" sing-box add vless --private-key-stdin --public-key "$PUB" --port 20700 >/dev/null 2>&1
assert_eq "私钥与公钥不配对时 add 返回 2" 2 $?
assert_eq "不配对被拒绝后没有任何改动" "$BEFORE" "$(snap)"
OUT=$(printf '%s\n' "$PRIV" | APM_SB_PAIR_FORCE=mismatch "$PM" sing-box add vless --private-key-stdin --public-key "$PUB" --port 20700 2>&1)
assert_contains "不配对的错误说明" "$OUT" "私钥与公钥不配对"
assert_not_contains "错误信息不含私钥" "$OUT" "$PRIV"
OUT=$(printf '%s\n' "$PRIV" | APM_SB_PAIR_FORCE=ok "$PM" sing-box add vless --private-key-stdin --public-key "$PUB" --port 20700 2>&1)
assert_eq "配对核对通过时 add 成功" 0 $?
assert_contains "说明已核对" "$OUT" "与公钥配对"
OUT=$(printf '%s\n' "$PRIV" | APM_SB_PAIR_FORCE=unverified "$PM" sing-box add vless --private-key-stdin --public-key "$PUB" --port 20701 2>&1)
assert_eq "无法核对时 add 仍成功但明确说明" 0 $?
assert_contains "说明没有核对" "$OUT" "没有核对配对 (测试: 不核对)"
B1=$(PRIV_OF VLESS-01)
printf '%s\n' "$PRIV" | APM_SB_PAIR_FORCE=mismatch "$PM" sing-box set VLESS-01 reality-key --stdin "$PUB" >/dev/null 2>&1
assert_eq "set reality-key 不配对返回 2" 2 $?
assert_eq "set 不配对后私钥没有变化" "$B1" "$(PRIV_OF VLESS-01)"

# ---- doctor: REALITY 握手目标诊断 (工具用沙盒里的桩 真实握手目标见 smoke) ----
ready o1
"$PM" sing-box add vless --port 20800 --handshake-server hs.example.com >/dev/null 2>&1
mkdir -p "$A/usr/bin"
printf '#!/bin/sh\n[ -e "%s/dns_fail" ] && exit 2\necho "93.184.216.34 STREAM hs.example.com"\n' "$K" > "$A/usr/bin/getent"
printf '#!/bin/sh\n[ -e "%s/tls_fail" ] && { echo "error:0A000410:SSL routines::sslv3 alert handshake failure"; exit 1; }\necho "New, TLSv1.3, Cipher is TLS_AES_128_GCM_SHA256"\n' "$K" > "$A/usr/bin/openssl"
chmod +x "$A/usr/bin/getent" "$A/usr/bin/openssl"
D=$("$PM" doctor 2>&1)
assert_contains "doctor 有 REALITY 诊断段" "$D" "REALITY 握手目标诊断："
assert_contains "Core 监听正常" "$D" "VLESS-01 Core 监听：正常"
assert_contains "握手目标信息" "$D" "VLESS-01 握手目标：hs.example.com 端口 443 (服务名 hs.example.com)"
assert_contains "DNS 正常" "$D" "VLESS-01 DNS：正常 (93.184.216.34)"
assert_contains "TCP 正常" "$D" "VLESS-01 TCP：正常"
assert_contains "TLS 正常" "$D" "VLESS-01 TLS：正常 (TLS 1.3 加 X25519, SNI hs.example.com)"
assert_contains "明确协议可用性未验证" "$D" "VLESS-01 协议可用性：未验证"
assert_contains "说明不能代替真实客户端验收" "$D" "不能代替真实客户端连接验收"
touch "$K/dns_fail"
D=$("$PM" doctor 2>&1); RC=$?
assert_contains "DNS 失败给出警告" "$D" "VLESS-01 DNS：警告 (无法解析 hs.example.com"
assert_eq "握手目标故障只是警告 不改变 doctor 退出码" 0 "$RC"
rm -f "$K/dns_fail"
touch "$K/tcp_fail"
assert_contains "TCP 失败给出警告" "$("$PM" doctor 2>&1)" "VLESS-01 TCP：警告 (无法连接 hs.example.com:443"
rm -f "$K/tcp_fail"
touch "$K/tls_fail"
assert_contains "TLS 失败给出警告" "$("$PM" doctor 2>&1)" "VLESS-01 TLS：警告 (与 hs.example.com:443 的 TLS 1.3 加 X25519 握手失败"
rm -f "$K/tls_fail"
rm -f "$A/usr/bin/openssl"
assert_contains "没有 openssl 时 TLS 未检查而不是失败" "$("$PM" doctor 2>&1)" "VLESS-01 TLS：未检查 (没有 openssl, doctor 不自动安装)"
assert_fail "doctor 没有安装 openssl" test -e "$A/usr/bin/openssl"
# Alpine 的 busybox timeout 超时返回 143 而不是 coreutils 的 124 连接已建立并被超时终止仍应判为 TCP 正常
mkdir -p "$T_TMP/bbshim"
# shellcheck disable=SC2016 # 写入桩脚本的内容 里面的 $@ 与 $rc 要原样保留
printf '#!/bin/sh\n/usr/bin/timeout "$@"\nrc=$?\n[ "$rc" = 124 ] && exit 143\nexit "$rc"\n' > "$T_TMP/bbshim/timeout"
chmod +x "$T_TMP/bbshim/timeout"
printf '#!/bin/sh\necho "New, TLSv1.3, Cipher is TLS_AES_128_GCM_SHA256"\n' > "$A/usr/bin/openssl"; chmod +x "$A/usr/bin/openssl"
assert_contains "busybox 风格的 timeout (143) 下 TCP 仍判为正常" "$(PATH="$T_TMP/bbshim:$PATH" "$PM" doctor 2>&1)" "VLESS-01 TCP：正常"
"$PM" sing-box disable VLESS-01 >/dev/null 2>&1
assert_not_contains "禁用的实例不诊断" "$("$PM" doctor 2>&1)" "REALITY 握手目标诊断"
ready o2
"$PM" sing-box add anytls --port 20801 >/dev/null 2>&1
assert_not_contains "没有 VLESS 实例时 doctor 没有这一段" "$("$PM" doctor 2>&1)" "REALITY"

# ---- 旧版 APM 降级后丢失入站: 检测与恢复 ----
ready r1
"$PM" sing-box add anytls --port 20900 >/dev/null 2>&1
"$PM" sing-box add vless --port 20901 >/dev/null 2>&1
FULLCFG=$(CFG)
assert_eq "起点没有不一致" "" "$(_sb_config_drift)"
assert_not_contains "起点 doctor 没有运行配置警告" "$("$PM" doctor 2>&1)" "运行配置：警告"
# 模拟旧版 APM (不认识 vless) 重新生成配置: 只含认识的实例, 之后服务按这份配置运行
mkdir -p "$T_TMP/oldview"; rm -f "$T_TMP/oldview"/*
cp "$A/etc/alpine-proxy-manager/instances/AnyTLS-01.conf" "$T_TMP/oldview/"
sb_generate_config "$T_TMP/oldview" > "$A/etc/sing-box/config.json"
assert_not_contains "模拟旧版后配置里没有 vless" "$(CFG)" '"type": "vless"'
assert_ok "实例文件还在" test -f "$A/etc/alpine-proxy-manager/instances/VLESS-01.conf"
assert_eq "检测到 VLESS-01 缺失" VLESS-01 "$(_sb_config_drift)"
D=$("$PM" doctor 2>&1)
assert_contains "doctor 警告并给出恢复命令" "$D" "运行配置：警告 (已启用的实例 VLESS-01 在 config.json 里没有入站"
assert_contains "指出可能是旧版降级" "$D" "旧版 APM 降级后重新生成配置丢弃了它们"
assert_contains "给出 sync 命令" "$D" "proxy-manager sing-box sync"
INSTSUM=$(cd "$A/etc/alpine-proxy-manager/instances" && cksum -- *.conf)
OUT=$("$PM" sing-box sync 2>&1)
assert_eq "sync 成功" 0 $?
assert_contains "sync 说明缺少的实例" "$OUT" "缺少这些已启用的实例: VLESS-01"
assert_eq "sync 后配置恢复一致" "$FULLCFG" "$(CFG)"
assert_eq "sync 不改实例文件" "$INSTSUM" "$(cd "$A/etc/alpine-proxy-manager/instances" && cksum -- *.conf)"
assert_eq "sync 后没有不一致" "" "$(_sb_config_drift)"
assert_ok "sync 后仍在运行" running
OUT=$("$PM" sing-box sync 2>&1)
assert_contains "再次 sync 没有改动" "$OUT" "已经与实例一致, 没有改动"
touch "$K/check_fail"
sb_generate_config "$T_TMP/oldview" > "$A/etc/sing-box/config.json"
OLD=$(CFG)
"$PM" sing-box sync >/dev/null 2>&1
assert_eq "check 失败时 sync 返回非零" 1 $?
rm -f "$K/check_fail"
assert_eq "check 失败时配置不变" "$OLD" "$(CFG)"
"$PM" sing-box sync extra >/dev/null 2>&1
assert_eq "sync 不接受参数" 2 $?

# ---- 升级与降级 Core: 含 VLESS 的五协议实例在版本更换后保持不变, 目标版本拒绝 VLESS 配置时拒绝更新并指出实例 ----
inst_sum() { (cd "$A/etc/alpine-proxy-manager/instances" && cksum -- *.conf); }
cfg_sum() { cksum < "$A/etc/sing-box/config.json"; }
new_s u1
use_sha "$SHA_D"
"$PM" sing-box install --release v1.13.14 >/dev/null 2>&1
for t in anytls hysteria2 tuic shadowsocks vless; do "$PM" sing-box add "$t" >/dev/null 2>&1; done
assert_eq "五协议实例就绪" 5 "$(ls "$A/etc/alpine-proxy-manager/instances" | wc -l | tr -d ' ')"
IS0=$(inst_sum); CF0=$(cfg_sum)
use_sha "$SHA_N"
OUT=$("$PM" sing-box update v1.14.2 2>&1)
assert_eq "含 VLESS 的升级成功" 0 $?
assert_eq "升级后实例文件不变" "$IS0" "$(inst_sum)"
assert_eq "升级后配置不变" "$CF0" "$(cfg_sum)"
assert_eq "升级后仍有 VLESS inbound" 1 "$(CFG | grep -c '"type": "vless"')"
use_sha "$SHA_D"
OUT=$("$PM" sing-box update v1.13.14 2>&1)
assert_eq "含 VLESS 的降级成功" 0 $?
assert_eq "降级后实例文件不变" "$IS0" "$(inst_sum)"
assert_eq "降级后配置不变" "$CF0" "$(cfg_sum)"
# 目标版本不接受 REALITY 配置 (模拟): 更新被拒绝 实例与配置不改动
printf '"reality": {\n' > "$K/check_reject_text"
use_sha "$SHA_N"
OUT=$("$PM" sing-box update v1.14.2 2>&1)
assert_eq "目标版本拒绝 REALITY 配置时更新被拒绝" 1 $?
assert_contains "指出是 VLESS 实例" "$OUT" "VLESS-01"
assert_eq "拒绝后实例文件不变" "$IS0" "$(inst_sum)"
assert_eq "拒绝后配置不变" "$CF0" "$(cfg_sum)"
assert_ok "拒绝后服务仍在运行" running
rm -f "$K/check_reject_text"

t_done
