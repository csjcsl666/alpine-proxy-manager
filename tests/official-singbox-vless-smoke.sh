#!/bin/sh
# shellcheck shell=sh
# VLESS REALITY Vision 的真实流量验收: 官方 sing-box 二进制 加 APM 自己生成的服务端配置与客户端导出
# 用法 official-singbox-vless-smoke.sh /path/to/sing-box
# 需要 curl python3 openssl, 全部在 127.0.0.1 上, 不联网, REALITY 握手目标是本机的 TLS 1.3 入站 (官方 sing-box 的 trojan 入站)
# 不属于 tests/run.sh, 因为需要真实二进制; 不会触碰任何已有的 sing-box 进程, 清理只按自己记录的 PID
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
t_load common environment state core model policy txn report client snell singbox sbhealth

BIN=${1:-}
for c in curl python3 openssl; do command -v "$c" >/dev/null 2>&1 || { echo "缺少 $c" >&2; exit 2; }; done
# 参数可以是二进制路径 也可以是版本号 (如 1.14.6) 版本号时下载官方 musl release 核对 sha256 (与其他官方 smoke 同一张表)
case $BIN in
    [0-9]*.[0-9]*.[0-9]*)
        VER=$BIN
        case "$VER/$(uname -m)" in
            1.14.6/x86_64) SHA=002ddb6a750f9de0b4d3b6bfc57e4df1e94a14462754e9f3475ed3d2df95f0ab; ARCH=amd64 ;;
            1.14.6/aarch64) SHA=60c04cc75eabc33a5fa4ca48ec2a73b6276be7e2d295615cc16f516efaec0f8a; ARCH=arm64 ;;
            1.13.21/x86_64) SHA=8864abb3b72a6b404445a8c25183c79cfa44a80def0d775ac79578e74fb980e7; ARCH=amd64 ;;
            1.13.21/aarch64) SHA=5cf4d77d21101a6f20ada0debb8a137dbb380e2c1e503abc33e1d307216fa9c1; ARCH=arm64 ;;
            *) echo "没有内置的校验和: $VER $(uname -m)" >&2; exit 1 ;;
        esac
        DLD=$(mktemp -d)
        trap 'rm -rf "$DLD"' EXIT
        ASSET="sing-box-$VER-linux-$ARCH-musl.tar.gz"
        n=1
        while [ "$n" -le 3 ]; do
            curl -sfL -m 120 -o "$DLD/sb.tgz" "https://github.com/SagerNet/sing-box/releases/download/v$VER/$ASSET" && break
            n=$((n + 1)); sleep 3
        done
        [ "$(sha256sum "$DLD/sb.tgz" | awk '{ print $1 }')" = "$SHA" ] || { echo "sha256 不匹配" >&2; exit 1; }
        tar -xzf "$DLD/sb.tgz" -C "$DLD" "sing-box-$VER-linux-$ARCH-musl/sing-box"
        BIN=$DLD/sing-box-$VER-linux-$ARCH-musl/sing-box
        chmod 755 "$BIN"
        ;;
esac
[ -x "$BIN" ] || { echo "用法: $0 /path/to/sing-box 或版本号 (1.14.6 1.13.21)" >&2; exit 2; }
echo "Core: $("$BIN" version | head -n 1)"

W=$T_TMP/w
mkdir -p "$W/www"
APM_SYSROOT=$W/root
export APM_SYSROOT
PIDS=
PID_hs=
PID_server=
cleanup() { for p in $PIDS; do kill "$p" 2>/dev/null; done; }
trap '_rc=$?; cleanup; ( exit "$_rc" ); t_exit' EXIT
start() { # 名称 参数...
    _n=$1; shift
    "$@" > "$W/$_n.log" 2>&1 &
    PIDS="$PIDS $!"
    eval "PID_$_n=$!"
}
waitport() { # 端口
    _i=0
    while [ "$_i" -lt 50 ]; do
        python3 -c 'import socket,sys; socket.create_connection(("127.0.0.1", int(sys.argv[1])), 1).close()' "$1" 2>/dev/null && return 0
        sleep 0.2
        _i=$((_i + 1))
    done
    return 1
}
# 目标服务: 下载 10 MiB, 上传回显长度与 sha256
head -c 10485760 /dev/urandom > "$W/www/blob"
BLOB_SHA=$(sha256sum "$W/www/blob" | awk '{ print $1 }')
cat > "$W/srv.py" <<'PY'
import hashlib, http.server, os, sys
class H(http.server.SimpleHTTPRequestHandler):
    def do_POST(self):
        n = int(self.headers.get('Content-Length', 0)); h = hashlib.sha256(); got = 0
        while got < n:
            b = self.rfile.read(min(65536, n - got))
            if not b: break
            h.update(b); got += len(b)
        out = ('%d %s\n' % (got, h.hexdigest())).encode()
        self.send_response(200); self.send_header('Content-Length', str(len(out))); self.end_headers(); self.wfile.write(out)
    def log_message(self, *a): pass
os.chdir(sys.argv[1]); http.server.ThreadingHTTPServer(('127.0.0.1', int(sys.argv[2])), H).serve_forever()
PY
start target python3 "$W/srv.py" "$W/www" 28080
waitport 28080 || { echo "目标服务没有启动" >&2; exit 1; }

# REALITY 握手目标: 本机 TLS 1.3 站点 (自签名证书, REALITY 客户端不校验它)
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout "$W/hs.key" -out "$W/hs.crt" -days 2 -subj /CN=hs.local >/dev/null 2>&1
cat > "$W/hs.json" <<EOC
{"log":{"level":"warn"},"inbounds":[{"type":"trojan","tag":"hs","listen":"127.0.0.1","listen_port":28444,"users":[{"password":"hs123456789012"}],"tls":{"enabled":true,"certificate_path":"$W/hs.crt","key_path":"$W/hs.key","server_name":"hs.local"}}],"outbounds":[{"type":"direct","tag":"d"}]}
EOC
start hs "$BIN" run -c "$W/hs.json"
waitport 28444 || { cat "$W/hs.log" >&2; echo "握手目标没有启动" >&2; exit 1; }

# 实例: 用官方 generate 生成密钥对, 实例文件格式与 singbox_add 写出的完全一致
KP=$("$BIN" generate reality-keypair)
PRIV=$(printf '%s\n' "$KP" | sed -n 's/^PrivateKey: //p')
PUB=$(printf '%s\n' "$KP" | sed -n 's/^PublicKey: //p')
SID=$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')
UU=$("$BIN" generate uuid)
ID=$(state_instances_dir)
mkdir -p "$ID"
mkinst() { # ID 端口 UUID 私钥 公钥 SID
    printf 'id=%s\nname=%s\ntype=vless\nenabled=true\nlisten=127.0.0.1\nlisten_port=%s\ncredential.uuid=%s\ncredential.private_key=%s\ntls.mode=reality\ntls.server_name=hs.local\ntls.handshake_server=127.0.0.1\ntls.handshake_port=28444\ntls.reality_public_key=%s\ntls.reality_short_id=%s\ntransport.type=tcp\ntransport.flow=xtls-rprx-vision\npublic.host=127.0.0.1\npublic.port=%s\n' "$1" "$1" "$2" "$3" "$4" "$5" "$6" "$2" > "$ID/$1.conf"
    chmod 600 "$ID/$1.conf"
}
mkinst VLESS-01 28443 "$UU" "$PRIV" "$PUB" "$SID"
# 共存: 同一份配置里再放 AnyTLS 与 Shadowsocks 实例 (真实证书由官方 generate tls-keypair 生成)
"$BIN" generate tls-keypair apm.local -m 2 > "$W/kp.pem"
awk '/BEGIN PRIVATE KEY/,/END PRIVATE KEY/' "$W/kp.pem" > "$W/at.key"
awk '/BEGIN CERTIFICATE/,/END CERTIFICATE/' "$W/kp.pem" > "$W/at.crt"
printf 'id=AnyTLS-01\nname=AnyTLS-01\ntype=anytls\nenabled=true\nlisten=127.0.0.1\nlisten_port=28445\ncredential.password=AnyTlsPasswordNumberOne0123456789\ntls.mode=self-signed\ntls.server_name=apm.local\ntls.certificate_path=%s\ntls.key_path=%s\n' "$W/at.crt" "$W/at.key" > "$ID/AnyTLS-01.conf"
printf 'id=Shadowsocks-01\nname=Shadowsocks-01\ntype=shadowsocks\nenabled=true\nlisten=127.0.0.1\nlisten_port=28446\ncredential.method=2022-blake3-aes-128-gcm\ncredential.password=AAAAAAAAAAAAAAAAAAAAAA==\n' > "$ID/Shadowsocks-01.conf"
for f in "$ID"/*.conf; do assert_ok "实例校验 $(basename "$f")" sb_instance_validate "$f"; done
sb_generate_config "$ID" > "$W/server.json"
assert_ok "官方 check 通过 (服务端 三协议共存)" "$BIN" check -c "$W/server.json"
start server "$BIN" run -c "$W/server.json"
waitport 28443 || { cat "$W/server.log" >&2; echo "服务端没有启动" >&2; exit 1; }
waitport 28445
assert_eq "三个入站都在监听" "0" "$?"

# 客户端: APM 自己导出的 sing-box JSON, 只把本地 mixed 端口改成测试端口
exp_client() { # 实例文件 输出文件 mixed端口
    _cx_load_sb "$1" || return 1
    _cx_r_singbox no no | sed "s/\"listen_port\": 2080/\"listen_port\": $3/" > "$2"
}
exp_client "$ID/VLESS-01.conf" "$W/client.json" 28100
assert_ok "官方 check 通过 (APM 导出的客户端配置)" "$BIN" check -c "$W/client.json"
assert_not_contains "客户端导出不含私钥" "$(cat "$W/client.json")" "$PRIV"
start client "$BIN" run -c "$W/client.json"
waitport 28100 || { cat "$W/client.log" >&2; echo "客户端没有启动" >&2; exit 1; }
via() { curl -sf -x http://127.0.0.1:28100 "$@"; }

# 真实 REALITY 握手加双向数据
R=$(via -m 30 http://127.0.0.1:28080/blob | sha256sum | awk '{ print $1 }')
assert_eq "下载 10 MiB 内容一致 (经 REALITY Vision)" "$BLOB_SHA" "$R"
R=$(via -m 30 --data-binary @"$W/www/blob" -H 'Content-Type: application/octet-stream' http://127.0.0.1:28080/up)
assert_eq "上传 10 MiB 服务端收到的长度与哈希一致" "10485760 $BLOB_SHA" "$R"
n=0; i=0
while [ "$i" -lt 20 ]; do via -m 10 http://127.0.0.1:28080/ >/dev/null && n=$((n + 1)); i=$((i + 1)); done
assert_eq "连续 20 次新连接全部成功" 20 "$n"
# 注意 不能用不带参数的 wait, 它会等待本脚本启动的 sing-box 后台进程
JOBS=
for i in 1 2 3 4 5 6 7 8; do
    via -m 20 http://127.0.0.1:28080/blob -o "$W/par.$i" &
    JOBS="$JOBS $!"
done
n=0
for j in $JOBS; do wait "$j" && n=$((n + 1)); done
assert_eq "8 路并发下载全部成功" 8 "$n"
assert_not_contains "服务端日志没有错误" "$(grep -i 'ERROR\|FATAL' "$W/server.log" | grep -v 'TLS handshake: EOF' | head -n 3)" "reality"

# 异常客户端: 错误的 short id 公钥 UUID 都不能建立连接, 并且探测被转给握手目标
badclient() { # 名称 UUID 公钥 SID 端口
    mkdir -p "$W/bad"
    sed "s/\"uuid\": \"[^\"]*\"/\"uuid\": \"$2\"/; s/\"public_key\": \"[^\"]*\"/\"public_key\": \"$3\"/; s/\"short_id\": \"[^\"]*\"/\"short_id\": \"$4\"/" "$W/client.json" | sed "s/\"listen_port\": 28100/\"listen_port\": $5/" > "$W/bad/$1.json"
    "$BIN" run -c "$W/bad/$1.json" > "$W/bad/$1.log" 2>&1 &
    PIDS="$PIDS $!"
    waitport "$5" || return 1
    curl -sf -m 8 -x "http://127.0.0.1:$5" http://127.0.0.1:28080/ >/dev/null 2>&1
}
if badclient sid "$UU" "$PUB" 0000000000000000 28101; then _r=0; else _r=1; fi
assert_eq "错误的 short id 无法使用代理" 1 "$_r"
OTHER=$("$BIN" generate reality-keypair | sed -n 's/^PublicKey: //p')
if badclient pbk "$UU" "$OTHER" "$SID" 28102; then _r=0; else _r=1; fi
assert_eq "错误的公钥无法使用代理" 1 "$_r"
if badclient uuid 11111111-2222-4333-8444-555555555555 "$PUB" "$SID" 28103; then _r=0; else _r=1; fi
assert_eq "错误的 UUID 无法使用代理" 1 "$_r"
# 主动探测: 普通 TLS 客户端连服务端口, 看到的是握手目标的证书 (CN hs.local), 不是任何代理特征
CN=$(echo | openssl s_client -connect 127.0.0.1:28443 -servername hs.local -tls1_3 2>/dev/null | openssl x509 -noout -subject 2>/dev/null)
assert_contains "未认证的探测被转发到握手目标" "$CN" "hs.local"
# 握手目标不可达: 已有连接不受影响, 新连接失败, 目标恢复后新连接恢复
via -m 30 http://127.0.0.1:28080/blob -o "$W/long.out" &
LONG=$!
sleep 0.3
kill "$PID_hs" 2>/dev/null
sleep 1
if via -m 8 http://127.0.0.1:28080/ >/dev/null 2>&1; then _r=0; else _r=1; fi
assert_eq "握手目标不可达时新连接失败" 1 "$_r"
wait "$LONG"
assert_eq "已建立的连接不受握手目标故障影响" "$BLOB_SHA" "$(sha256sum "$W/long.out" | awk '{ print $1 }')"
start hs "$BIN" run -c "$W/hs.json"
waitport 28444
sleep 1
if via -m 15 http://127.0.0.1:28080/ >/dev/null 2>&1; then _r=0; else _r=1; fi
assert_eq "握手目标恢复后新连接恢复" 0 "$_r"


# 配对核对: 用官方 sing-box 在本机做真实 REALITY 握手来核对私钥与公钥 (官方没有推导公钥的命令)
core_trusted_binary() { printf '%s' "$BIN"; }
# 就绪与端口占用检测读 $APM_SYSROOT/proc/net, 真实二进制真的在监听 所以指向宿主的真实 /proc/net
mkdir -p "$APM_SYSROOT/proc"
ln -sfn /proc/net "$APM_SYSROOT/proc/net"
APM_SB_PAIR_MINAVAIL_KIB=0
export APM_SB_PAIR_MINAVAIL_KIB
_snell_ensure_staging
_sb_reality_pair_check "$PRIV" "$PUB" >/dev/null
assert_eq "配对的密钥对核对通过" 0 $?
_sb_reality_pair_check "$PRIV" "$OTHER" >/dev/null
assert_eq "公钥不配对时核对失败" 1 $?
OTHERPRIV=$("$BIN" generate reality-keypair | sed -n 's/^PrivateKey: //p')
_sb_reality_pair_check "$OTHERPRIV" "$PUB" >/dev/null
assert_eq "私钥不配对时核对失败" 1 $?
assert_eq "核对后没有遗留的临时目录" 0 "$(ls "$SNELL_STAGING" 2>/dev/null | grep -c '^pair$')"

# 内存 (只是一个读数, 不是容量结论)
RSS=$(awk '/VmRSS/ { print $2 }' "/proc/$PID_server/status")
echo "服务端 RSS (三协议共存 传输后) ${RSS} kB"

if [ "$T_FAIL" -gt 0 ]; then
    for f in server client hs target; do printf '\n== %s.log\n' "$f"; sed 's/\x1b\[[0-9;]*m//g' "$W/$f.log" | tail -n 12 | cut -c1-240; done
fi
t_done
