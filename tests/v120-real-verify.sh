#!/bin/sh
# shellcheck shell=sh
# APM v1.2.0 实机专项验证脚本 (在隔离 Alpine 3.24 Docker 容器内执行)
# 用法: sh /src/tests/v120-real-verify.sh [v120-001|v120-005|v120-006|v120-007]
# 注意: 仅使用隔离临时目录、本地回环及虚构凭据, 不触碰生产系统
set -eu

CMD=${1:-}
SRC=${APM_SRC:-/src}
export APM_HOME="$SRC"
FAIL=0

pass() { printf 'PASS %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; FAIL=$((FAIL + 1)); }
assert_eq() {
    if [ "$2" = "$3" ]; then pass "$1 ($3)"; else fail "$1 (expected [$2], actual [$3])"; fi
}
assert_contains() {
    case $2 in *"$3"*) pass "$1" ;; *) fail "$1 (missing [$3] in [$2])" ;; esac
}

cg_read() {
    for _p in "/sys/fs/cgroup/$1" "/sys/fs/cgroup/memory/$1"; do
        [ -r "$_p" ] && { cat "$_p"; return 0; }
    done
    printf 'N/A'
}

dump_cg() {
    printf '  [cgroup] max=%s cur=%s peak=%s swap_cur=%s\n' \
        "$(cg_read memory.max)" "$(cg_read memory.current)" \
        "$(cg_read memory.peak)" "$(cg_read memory.swap.current)"
    if [ -r /sys/fs/cgroup/memory.stat ]; then
        awk '/^(anon|file|inactive_file|active_file|kernel|slab_reclaimable|slab_unreclaimable|sock) / { printf "  [stat] %s=%s\n", $1, $2 }' /sys/fs/cgroup/memory.stat
    fi
    if [ -r /sys/fs/cgroup/memory.events ]; then
        awk '/^(max|oom|oom_kill) / { printf "  [events] %s=%s\n", $1, $2 }' /sys/fs/cgroup/memory.events
    fi
}

run_v120_005() {
    echo "=== V120-005: Real Alpine apk add util-linux-misc + prlimit ==="
    if command -v prlimit >/dev/null 2>&1; then
        echo "  note: prlimit preinstalled at $(command -v prlimit)"
    else
        pass "prlimit initially absent in clean alpine:3.24"
    fi
    . "$SRC/lib/common.sh"
    . "$SRC/lib/environment.sh"
    . "$SRC/lib/state.sh"
    . "$SRC/lib/core.sh"
    . "$SRC/lib/model.sh"
    . "$SRC/lib/policy.sh"
    . "$SRC/lib/txn.sh"
    . "$SRC/lib/report.sh"
    . "$SRC/lib/client.sh"
    . "$SRC/lib/snell.sh"
    . "$SRC/lib/singbox.sh"
    . "$SRC/lib/sbhealth.sh"
    . "$SRC/lib/lowmem.sh"
    . "$SRC/lib/resource.sh"
    . "$SRC/lib/resource_singbox.sh"

    # Mock core version >= 1.14.2 and memory > 96 MiB to test real prlimit install path
    _rsb_core_backoff_ok() { return 0; }
    ENV_MEM_LIMIT=$((128 * 1048576))
    env_probe_memory() { ENV_MEM_LIMIT=$((128 * 1048576)); }

    _blk=$(resource_adapter_singbox_dynamic_blocker)
    assert_eq "dynamic_blocker empty when prlimit missing" "" "$_blk"

    # Real apk install via client_dep_ensure (non-interactive auto-confirm via APM_YES or stdin 'y')
    if printf 'y\n' | resource_adapter_singbox_dynamic_prereq; then
        pass "dynamic_prereq succeeded via real apk"
    else
        fail "dynamic_prereq failed"
    fi

    if command -v prlimit >/dev/null 2>&1; then
        pass "prlimit installed: $(command -v prlimit)"
        prlimit --version | head -n 1
    else
        fail "prlimit still missing after dynamic_prereq"
    fi

    # Verify real prlimit soft limit modification on a real background sleep
    sleep 30 &
    _sp=$!
    _cur=$(prlimit --pid="$_sp" --nofile --output=SOFT --noheadings 2>/dev/null | tr -d ' ')
    echo "  initial sleep RLIMIT_NOFILE soft=$_cur"
    if prlimit --pid="$_sp" --nofile=256: 2>/dev/null; then
        _after=$(prlimit --pid="$_sp" --nofile --output=SOFT --noheadings 2>/dev/null | tr -d ' ')
        assert_eq "prlimit adjusted real process soft NOFILE" "256" "$_after"
    else
        fail "prlimit could not adjust real process soft NOFILE"
    fi
    kill "$_sp" 2>/dev/null || :
    wait "$_sp" 2>/dev/null || :

    # Idempotent second call
    if resource_adapter_singbox_dynamic_prereq; then
        pass "second dynamic_prereq is idempotent"
    else
        fail "second dynamic_prereq failed"
    fi

    # Failure degradation: pretend apk fails and prlimit missing in empty dir
    EMPTY="$W/empty_bin"
    mkdir -p "$EMPTY"
    cat > "$EMPTY/apk" <<'EOF'
#!/bin/sh
echo "simulated apk failure" >&2
exit 1
EOF
    chmod +x "$EMPTY/apk"
    if PATH="$EMPTY:/bin:/usr/bin" /bin/sh -c '. "$1/lib/common.sh"; . "$1/lib/client.sh"; client_dep_ensure prlimit_nonexistent_test util-linux-misc "test" "prlimit_nonexistent_test" "--version" "fallback"' _ "$SRC" </dev/null; then
        fail "apk failure should return non-zero"
    else
        pass "apk failure degrades cleanly (non-zero return)"
    fi
    [ "$FAIL" -eq 0 ]
}

run_v120_006() {
    echo "=== V120-006: Real low-memory Alpine cgroup v2 accounting ==="
    . "$SRC/lib/common.sh"
    . "$SRC/lib/environment.sh"
    . "$SRC/lib/state.sh"
    . "$SRC/lib/core.sh"
    . "$SRC/lib/model.sh"
    . "$SRC/lib/policy.sh"
    . "$SRC/lib/txn.sh"
    . "$SRC/lib/report.sh"
    . "$SRC/lib/client.sh"
    . "$SRC/lib/snell.sh"
    . "$SRC/lib/singbox.sh"
    . "$SRC/lib/sbhealth.sh"
    . "$SRC/lib/lowmem.sh"
    . "$SRC/lib/resource.sh"
    . "$SRC/lib/resource_singbox.sh"
    . "$SRC/lib/tui.sh"

    echo "--- Baseline (idle 64 MiB container) ---"
    dump_cg
    env_probe_memory
    printf '  env: limit=%s (%s) cur=%s (%s) workset=%s inactive_file=%s file=%s swap_cur=%s swap_max=%s\n' \
        "$ENV_MEM_LIMIT" "$ENV_MEM_LIMIT_SRC" "$ENV_MEM_CUR" "$ENV_MEM_CUR_SRC" \
        "$ENV_MEM_WORKSET" "$ENV_MEM_INACTIVE_FILE" "$ENV_MEM_FILE" "$ENV_SWAP_CUR" "${ENV_SWAP_CG_MAX:-}"
    assert_eq "real cgroup v2 limit is 64 MiB" "$((64 * 1048576))" "$ENV_MEM_LIMIT"
    assert_eq "real cgroup v2 source" "cgroup-v2" "$ENV_MEM_LIMIT_SRC"
    echo "  main_menu: $(_tui_mem_text)"

    # Create 20 MiB page-cache file and read it back
    echo "--- After reading 20 MiB file into page cache ---"
    dd if=/dev/zero of="$W/cache.bin" bs=1M count=20 2>/dev/null
    cat "$W/cache.bin" >/dev/null
    dump_cg
    env_probe_memory
    _mt=$(_tui_mem_text)
    _rd=$(resource_detail 2>&1 || true)
    _doc=$(report_doctor 2>&1 || true)
    echo "  main_menu: $_mt"
    echo "  detail_workset: $(printf '%s\n' "$_rd" | grep '估算工作集' || echo '(none)')"
    echo "  detail_cache: $(printf '%s\n' "$_rd" | grep '文件页缓存' || echo '(none)')"
    echo "  detail_swap: $(printf '%s\n' "$_rd" | grep 'cgroup Swap' || echo '(none)')"
    echo "  doctor_workset: $(printf '%s\n' "$_doc" | grep '估算工作集' || echo '(none)')"
    assert_contains "main menu shows 估算工作集 on real cgroup v2" "$_mt" "估算工作集"
    assert_contains "detail shows 估算工作集" "$_rd" "估算工作集"
    assert_contains "detail explains cache reclaimability" "$_rd" "不代表进程泄漏"
    assert_contains "doctor shows 估算工作集" "$_doc" "估算工作集"

    rm -f "$W/cache.bin"
    echo "--- After deleting file ---"
    dump_cg
    [ "$FAIL" -eq 0 ]
}

run_v120_001() {
    MODE=${2:-128m}
    echo "=== V120-001: Real Alpine + official sing-box 1.14.6 + BusyBox ash ($MODE) ==="
    apk add --no-cache python3 openssl >/dev/null
    VER=1.14.6
    SHA=002ddb6a750f9de0b4d3b6bfc57e4df1e94a14462754e9f3475ed3d2df95f0ab
    URL="https://github.com/SagerNet/sing-box/releases/download/v$VER/sing-box-$VER-linux-amd64-musl.tar.gz"
    wget -q -T 60 -O "$W/sb.tgz" "$URL"
    [ "$(sha256sum "$W/sb.tgz" | awk '{print $1}')" = "$SHA" ] || { fail "sing-box sha256 mismatch"; exit 1; }
    tar -xzf "$W/sb.tgz" -C "$W" "sing-box-$VER-linux-amd64-musl/sing-box"
    rm -f "$W/sb.tgz"
    SB="$W/sing-box-$VER-linux-amd64-musl/sing-box"
    chmod 755 "$SB"
    echo "  sing-box: $("$SB" version | head -n 1)"

    # Local HTTP target + auth SOCKS5 server in Python
    cat > "$W/servers.py" <<'PYEOF'
import socket, threading, sys, struct
from http.server import BaseHTTPRequestHandler, HTTPServer

class H(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(204)
        self.end_headers()
    def log_message(self, *a): pass

def run_http():
    HTTPServer(("127.0.0.1", 18080), H).serve_forever()

def handle_socks(conn):
    try:
        ver, nmethods = conn.recv(2)
        if ver != 5: return
        methods = conn.recv(nmethods)
        conn.sendall(b"\x05\x00")
        hdr = conn.recv(4)
        if len(hdr) < 4 or hdr[1] != 1: return
        atyp = hdr[3]
        if atyp == 1:
            addr = socket.inet_ntoa(conn.recv(4))
        elif atyp == 3:
            ln = conn.recv(1)[0]
            addr = conn.recv(ln).decode()
        elif atyp == 4:
            addr = socket.inet_ntop(socket.AF_INET6, conn.recv(16))
        else:
            return
        port = struct.unpack("!H", conn.recv(2))[0]
        dst = socket.create_connection((addr, port), timeout=5)
        conn.sendall(b"\x05\x00\x00\x01\x00\x00\x00\x00\x00\x00")
        def pipe(a, b):
            try:
                while True:
                    d = a.recv(4096)
                    if not d: break
                    b.sendall(d)
            except Exception:
                pass
            finally:
                try: b.shutdown(socket.SHUT_WR)
                except Exception: pass
        t = threading.Thread(target=pipe, args=(conn, dst), daemon=True)
        t.start()
        pipe(dst, conn)
        dst.close()
    except Exception:
        pass
    finally:
        conn.close()

def run_socks(port):
    s = socket.socket()
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("127.0.0.1", port))
    s.listen(32)
    while True:
        c, _ = s.accept()
        threading.Thread(target=handle_socks, args=(c,), daemon=True).start()

threading.Thread(target=run_http, daemon=True).start()
run_socks(int(sys.argv[1]))
PYEOF
    python3 "$W/servers.py" 18081 &
    PY_PID=$!
    sleep 1

    # Prepare sysroot for sbhealth-active.sh
    SYS="$W/sys"
    mkdir -p "$SYS/etc/sing-box" "$SYS/run/apm-sbhealth" "$SYS/var/lib/sing-box/apm-health"
    cat > "$SYS/etc/sing-box/config.json" <<'EOF'
{
  "log": { "level": "warn" },
  "outbounds": [
    { "type": "direct", "tag": "direct" },
    { "type": "socks", "tag": "apm-socks-p1", "server": "127.0.0.1", "server_port": 18081 },
    { "type": "selector", "tag": "apm-sel-p1", "outbounds": ["apm-socks-p1", "direct"], "default": "apm-socks-p1" }
  ],
  "experimental": {
    "clash_api": {
      "external_controller": "127.0.0.1:29123",
      "secret": "0123456789abcdef0123456789abcdef"
    }
  }
}
EOF
    printf 'http://127.0.0.1:18080/\n' > "$SYS/run/apm-sbhealth/probe_url"
    printf 'p1 on 0 fo\n' > "$SYS/run/apm-sbhealth/profiles"

    # Baseline before sing-box
    echo "--- Baseline before sing-box ---"
    dump_cg

    "$SB" run -c "$SYS/etc/sing-box/config.json" >/dev/null 2>&1 &
    SB_PID=$!
    sleep 2
    if ! kill -0 "$SB_PID" 2>/dev/null; then fail "sing-box failed to start"; exit 1; fi
    pass "official sing-box started (pid=$SB_PID)"
    echo "--- sing-box idle (no active monitor) ---"
    printf '  [sb] rss=%s hwm=%s fds=%s\n' \
        "$(awk '/^VmRSS:/{print $2}' "/proc/$SB_PID/status")" \
        "$(awk '/^VmHWM:/{print $2}' "/proc/$SB_PID/status")" \
        "$(ls "/proc/$SB_PID/fd" | wc -l)"
    dump_cg

    # Start real sbhealth-active.sh in BusyBox ash at 5s interval (high frequency stress)
    APM_SYSROOT="$SYS" APM_SBH_ACTIVE_INTERVAL=5 APM_SBH_ACTIVE_TIMEOUT=3000 APM_SBH_ACTIVE_ONCE=0 sh "$SRC/lib/sbhealth-active.sh" &
    ACT_PID=$!
    sleep 2

    # Sustained active monitoring (6 samples x 10s = 60s, ~12 real HTTP probes through SOCKS5!)
    echo "--- Sustained active monitoring (12+ real probes through sing-box) ---"
    for i in 1 2 3 4 5 6; do
        sleep 10
        _st=$(sed -n 's/^state=//p' "$SYS/run/apm-sbhealth/apm-socks-p1.state" 2>/dev/null || echo missing)
        _ex=$(sed -n 's/^exit=//p' "$SYS/run/apm-sbhealth/apm-socks-p1.state" 2>/dev/null || echo missing)
        _srss=$(awk '/^VmRSS:/{print $2}' "/proc/$SB_PID/status" 2>/dev/null || echo 0)
        _arss=$(awk '/^VmRSS:/{print $2}' "/proc/$ACT_PID/status" 2>/dev/null || echo 0)
        _afds=$(ls "/proc/$ACT_PID/fd" 2>/dev/null | wc -l)
        printf '  sample=%d state=%s exit=%s sb_rss=%skB act_rss=%skB act_fds=%s cg_cur=%s cg_peak=%s\n' \
            "$i" "$_st" "$_ex" "$_srss" "$_arss" "$_afds" "$(cg_read memory.current)" "$(cg_read memory.peak)"
    done
    dump_cg

    _st=$(sed -n 's/^state=//p' "$SYS/run/apm-sbhealth/apm-socks-p1.state" 2>/dev/null || echo missing)
    # Note: sing-box delay API requires https:// OR returns 200 on http? Check what happened!
    echo "  final_state_file:"
    cat "$SYS/run/apm-sbhealth/apm-socks-p1.state" 2>/dev/null || true

    # Fault injection: kill Python SOCKS5 upstream, wait for unhealthy + authorized failover
    kill "$PY_PID" 2>/dev/null || :
    wait "$PY_PID" 2>/dev/null || :
    sleep 14
    echo "--- After upstream stop (fault injection) ---"
    cat "$SYS/run/apm-sbhealth/apm-socks-p1.state" 2>/dev/null || true
    _st2=$(sed -n 's/^state=//p' "$SYS/run/apm-sbhealth/apm-socks-p1.state" 2>/dev/null || echo missing)
    assert_eq "fault detected as unhealthy" "unhealthy" "$_st2"

    # Clean shutdown check
    kill -TERM "$ACT_PID" 2>/dev/null || :
    wait "$ACT_PID" 2>/dev/null || :
    kill -TERM "$SB_PID" 2>/dev/null || :
    wait "$SB_PID" 2>/dev/null || :
    if [ -e "$SYS/run/apm-sbhealth/daemon.pid" ]; then fail "daemon.pid left behind"; else pass "daemon.pid cleaned up on TERM"; fi
    dump_cg
    [ "$FAIL" -eq 0 ]
}

run_v120_007() {
    echo "=== V120-007: Real AnyTLS Gateway + SOCKS5 forwarding + rename persistence ==="
    apk add --no-cache go python3 openssl >/dev/null
    mkdir -p "$W/gwbuild"
    cp "$SRC/third_party/anytls-gateway/go.mod" "$SRC/third_party/anytls-gateway/go.sum" "$SRC/third_party/anytls-gateway/main.go" "$W/gwbuild/"
    (cd "$W/gwbuild" && go build -o "$W/anytls-socks-gateway" .)
    pass "built real anytls-socks-gateway from repo source"

    # Generate self-signed cert
    openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/key.pem" -out "$W/cert.pem" -days 1 -subj "/CN=localhost" >/dev/null 2>&1

    # Python auth SOCKS5 server + TCP echo target
    cat > "$W/echo_socks.py" <<'PYEOF'
import socket, threading, struct

def handle_echo(conn):
    try:
        while True:
            d = conn.recv(4096)
            if not d: break
            conn.sendall(d)
    except Exception: pass
    finally: conn.close()

def run_echo():
    s = socket.socket()
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("127.0.0.1", 19090))
    s.listen(16)
    while True:
        c, _ = s.accept()
        threading.Thread(target=handle_echo, args=(c,), daemon=True).start()

def handle_socks(conn):
    try:
        ver, nmethods = conn.recv(2)
        if ver != 5: return
        methods = conn.recv(nmethods)
        if 2 not in methods:
            conn.sendall(b"\x05\xff"); return
        conn.sendall(b"\x05\x02")
        subver, ulen = conn.recv(2)
        user = conn.recv(ulen).decode()
        plen = conn.recv(1)[0]
        pw = conn.recv(plen).decode()
        if user == "u1" and pw == "p1":
            conn.sendall(b"\x01\x00")
        else:
            conn.sendall(b"\x01\x01"); return
        hdr = conn.recv(4)
        if len(hdr) < 4 or hdr[1] != 1: return
        atyp = hdr[3]
        if atyp == 1: addr = socket.inet_ntoa(conn.recv(4))
        elif atyp == 3:
            ln = conn.recv(1)[0]; addr = conn.recv(ln).decode()
        else: return
        port = struct.unpack("!H", conn.recv(2))[0]
        dst = socket.create_connection((addr, port), timeout=5)
        conn.sendall(b"\x05\x00\x00\x01\x00\x00\x00\x00\x00\x00")
        def pipe(a, b):
            try:
                while True:
                    d = a.recv(4096)
                    if not d: break
                    b.sendall(d)
            except Exception: pass
            finally:
                try: b.shutdown(socket.SHUT_WR)
                except Exception: pass
        t = threading.Thread(target=pipe, args=(conn, dst), daemon=True)
        t.start()
        pipe(dst, conn)
        dst.close()
    except Exception: pass
    finally: conn.close()

threading.Thread(target=run_echo, daemon=True).start()
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", 19081))
s.listen(32)
while True:
    c, _ = s.accept()
    threading.Thread(target=handle_socks, args=(c,), daemon=True).start()
PYEOF
    python3 "$W/echo_socks.py" &
    PY_PID=$!
    sleep 1

    # Load APM libs and configure real state + config.json
    SYS="$W/sys"
    export APM_SYSROOT="$SYS"
    mkdir -p "$SYS/etc/alpine-proxy-manager" "$SYS/etc/anytls-socks-gateway" "$SYS/var/lib/alpine-proxy-manager/backups"
    . "$SRC/lib/common.sh"
    . "$SRC/lib/environment.sh"
    . "$SRC/lib/state.sh"
    . "$SRC/lib/core.sh"
    . "$SRC/lib/model.sh"
    . "$SRC/lib/policy.sh"
    . "$SRC/lib/txn.sh"
    . "$SRC/lib/report.sh"
    . "$SRC/lib/client.sh"
    . "$SRC/lib/snell.sh"
    . "$SRC/lib/singbox.sh"
    . "$SRC/lib/anytlsgw.sh"
    . "$SRC/lib/tui.sh"

    cat > "$SYS/etc/alpine-proxy-manager/anytlsgw.conf" <<'EOF'
next_id=2
listener.1.listen=127.0.0.1:19443
listener.1.password=AbCdEfGhIjKlMnOpQrStUvWx
listener.1.socks_server=127.0.0.1:19081
listener.1.socks_username=u1
listener.1.socks_password=p1
listener.1.name=台湾家宽
EOF
    chmod 600 "$SYS/etc/alpine-proxy-manager/anytlsgw.conf"
    agw_gen_json "$SYS/etc/alpine-proxy-manager/anytlsgw.conf" > "$SYS/etc/anytls-socks-gateway/config.json"
    # Patch cert paths to temp cert
    sed -i "s|/etc/anytls-socks-gateway/cert.pem|$W/cert.pem|g; s|/etc/anytls-socks-gateway/key.pem|$W/key.pem|g" "$SYS/etc/anytls-socks-gateway/config.json"

    "$W/anytls-socks-gateway" -config "$SYS/etc/anytls-socks-gateway/config.json" >/dev/null 2>&1 &
    GW_PID=$!
    sleep 1
    if ! kill -0 "$GW_PID" 2>/dev/null; then fail "anytls-socks-gateway failed to start"; exit 1; fi
    pass "real anytls-socks-gateway started (pid=$GW_PID)"

    JSON_SHA_BEFORE=$(sha256sum "$SYS/etc/anytls-socks-gateway/config.json" | awk '{print $1}')
    JSON_MTIME_BEFORE=$(stat -c %Y "$SYS/etc/anytls-socks-gateway/config.json")

    # Rename metadata while gateway is running (real _agw_begin + txn_commit path)
    (
        set +u
        core_discover() { CF_INSTALLED=yes; CF_MANAGED=yes; CF_DEPLOYMENT=managed; CF_META_STATE=valid; CF_STATE=running; CF_VERSION_REPORTED=v0.1.0; }
        agw_listener_rename 1 "香港中转"
    )
    JSON_SHA_AFTER=$(sha256sum "$SYS/etc/anytls-socks-gateway/config.json" | awk '{print $1}')
    JSON_MTIME_AFTER=$(stat -c %Y "$SYS/etc/anytls-socks-gateway/config.json")
    assert_eq "config.json sha256 unchanged after rename" "$JSON_SHA_BEFORE" "$JSON_SHA_AFTER"
    assert_eq "config.json mtime unchanged after rename" "$JSON_MTIME_BEFORE" "$JSON_MTIME_AFTER"
    if kill -0 "$GW_PID" 2>/dev/null; then pass "gateway PID unchanged & alive after rename ($GW_PID)"; else fail "gateway died after rename"; fi
    assert_eq "new name persisted" "香港中转" "$(_agw_get "$SYS/etc/alpine-proxy-manager/anytlsgw.conf" 1 name)"
    assert_eq "state file remains 600" "600" "$(stat -c %a "$SYS/etc/alpine-proxy-manager/anytlsgw.conf")"

    # Verify narrow terminal truncation in real Alpine BusyBox ash/awk
    _agw_set_opt_key "$SYS/etc/alpine-proxy-manager/anytlsgw.conf" "listener.1.name" "这是一个非常非常长的中文线路名称用来测试窄终端截断"
    _n50=$(APM_TUI_COLS=50 _tui_agw_list_pretty)
    assert_contains "Alpine BusyBox narrow 50-col truncates with ellipsis" "$_n50" "…"
    assert_contains "Alpine BusyBox narrow 50-col keeps port and server" "$_n50" "19443 → 127.0.0.1:19081"
    _n32=$(APM_TUI_COLS=32 _tui_agw_list_pretty)
    assert_contains "Alpine BusyBox narrow 32-col wraps cleanly" "$_n32" "     19443 → 127.0.0.1:19081"

    # Also verify Fragment parsing in real Alpine BusyBox ash/awk
    tui_socks_uri_parse "socks5://u1:p1@127.0.0.1:19081#%E5%8F%B0%E7%81%A3%20Home+1"
    assert_eq "Alpine BusyBox UTF-8 fragment decode" "台灣 Home+1" "$TUI_SK_FRAG"

    # Verify TLS handshake to live gateway listener succeeds (port open & serving TLS)
    if printf 'Q\n' | openssl s_client -connect 127.0.0.1:19443 >/dev/null 2>&1; then
        pass "TLS handshake to live gateway listener succeeded after rename"
    else
        fail "TLS handshake to live gateway listener failed"
    fi

    kill -TERM "$GW_PID" 2>/dev/null || :
    wait "$GW_PID" 2>/dev/null || :
    kill "$PY_PID" 2>/dev/null || :
    wait "$PY_PID" 2>/dev/null || :
    [ "$FAIL" -eq 0 ]
}

W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT

case $CMD in
    v120-001) run_v120_001 "$@" ;;
    v120-005) run_v120_005 ;;
    v120-006) run_v120_006 ;;
    v120-007) run_v120_007 ;;
    *) echo "usage: $0 [v120-001|v120-005|v120-006|v120-007]" >&2; exit 2 ;;
esac
