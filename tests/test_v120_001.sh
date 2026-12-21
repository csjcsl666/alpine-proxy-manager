#!/bin/sh
# shellcheck shell=sh
# V120-001 sing-box SOCKS5 上游主动健康监控机制 (互斥模式/准入保护/周期探测/无未授权直连) 测试
. "$(dirname "$0")/lib.sh"
t_load common environment state core model policy txn report client snell singbox sbhealth

A="$T_TMP/v120_001"
export APM_SYSROOT="$A"
mkdir -p "$A/proc/self" "$A/sys/fs/cgroup" "$A/etc/alpine-proxy-manager" "$A/etc/sing-box" "$A/run/apm-sbhealth" "$A/var/lib/sing-box/apm-health"
printf 'MemTotal: 1048576 kB\nMemFree: 500000 kB\nMemAvailable: 800000 kB\nSwapTotal: 0 kB\nSwapFree: 0 kB\n' > "$A/proc/meminfo"
printf '0::/\n' > "$A/proc/self/cgroup"

# 1. 默认模式为 passive (零强制迁移)
assert_eq "默认监控方式为 passive" "passive" "$(sbh_monitor_engine)"

# 2. 64 MiB 低内存档位必须拒绝 active
printf '%s\n' $((64 * 1048576)) > "$A/sys/fs/cgroup/memory.max"
printf '%s\n' $((20 * 1048576)) > "$A/sys/fs/cgroup/memory.current"
blk=$(sbh_active_blocker)
assert_contains "64 MiB 阻断主动模式" "$blk" "不超过 96 MiB"

# 3. 128 MiB 核心档位允许 active
printf '%s\n' $((128 * 1048576)) > "$A/sys/fs/cgroup/memory.max"
blk=$(sbh_active_blocker)
assert_eq "128 MiB 允许主动模式" "" "$blk"

# 4. 构造 config.json 与 mock HTTP 探测脚本, 验证主动探测状态机 (无代理业务流量!)
cat > "$A/etc/sing-box/config.json" <<'EOF'
{
  "outbounds": [
    { "type": "socks", "tag": "apm-socks-node1" },
    { "type": "socks", "tag": "apm-socks-node2" }
  ],
  "experimental": {
    "clash_api": {
      "external_controller": "127.0.0.1:29123",
      "secret": "0123456789abcdef0123456789abcdef"
    }
  }
}
EOF
printf 'node2 off 1\n' > "$A/run/apm-sbhealth/profiles"

MOCK_PROBE="$T_TMP/mock_probe.sh"
cat > "$MOCK_PROBE" <<'EOF'
#!/bin/sh
mode=$(cat "$MOCK_MODE_FILE" 2>/dev/null)
if [ "$mode" = ok ]; then
    printf 'HTTP/1.1 200 OK\r\n\r\n{"delay":123}'
else
    printf 'HTTP/1.1 504 Gateway Timeout\r\n\r\n{"message":"timeout"}'
fi
EOF
chmod +x "$MOCK_PROBE"
export MOCK_MODE_FILE="$T_TMP/mock_mode"
export APM_SBH_ACTIVE_HTTP_CMD="$MOCK_PROBE"
export APM_SBH_ACTIVE_ONCE=1

# 4a. 探测成功 -> healthy, exit=socks, 跳过被关闭的 node2
printf 'ok\n' > "$MOCK_MODE_FILE"
sh "$T_ROOT/lib/sbhealth-active.sh"
assert_eq "主动探测成功 exitcode" 0 $?
assert_contains "node1 状态 healthy" "$(cat "$A/run/apm-sbhealth/apm-socks-node1.state")" "state=healthy"
assert_contains "node1 出口保持 socks" "$(cat "$A/run/apm-sbhealth/apm-socks-node1.state")" "exit=socks"
assert_contains "node1 标记 engine=active" "$(cat "$A/run/apm-sbhealth/apm-socks-node1.state")" "engine=active"
assert_fail "node2 已关闭不探测" test -e "$A/run/apm-sbhealth/apm-socks-node2.state"
assert_eq "engine 文件记录 active" "active" "$(cat "$A/run/apm-sbhealth/engine")"

# 4b. 单次失败 -> degraded (迟滞防震荡)
printf 'fail\n' > "$MOCK_MODE_FILE"
sh "$T_ROOT/lib/sbhealth-active.sh"
assert_contains "单次失败进入 degraded" "$(cat "$A/run/apm-sbhealth/apm-socks-node1.state")" "state=degraded"
assert_contains "单次失败仍不擅自直连" "$(cat "$A/run/apm-sbhealth/apm-socks-node1.state")" "exit=socks"

# 4c. 连续 2 次失败 -> unhealthy, 仍保持 exit=socks (禁止未经授权 DIRECT 回退!)
sh "$T_ROOT/lib/sbhealth-active.sh"
assert_contains "连续两次失败进入 unhealthy" "$(cat "$A/run/apm-sbhealth/apm-socks-node1.state")" "state=unhealthy"
assert_contains "unhealthy 仍禁止未经授权直连" "$(cat "$A/run/apm-sbhealth/apm-socks-node1.state")" "exit=socks"
assert_contains "历史记录写入 last_fault" "$(cat "$A/var/lib/sing-box/apm-health/node1.hist")" "last_fault="

# 4d. 恢复 -> healthy 且写入 last_recovery
printf 'ok\n' > "$MOCK_MODE_FILE"
sh "$T_ROOT/lib/sbhealth-active.sh"
assert_contains "恢复后回到 healthy" "$(cat "$A/run/apm-sbhealth/apm-socks-node1.state")" "state=healthy"
assert_contains "历史记录写入 last_recovery" "$(cat "$A/var/lib/sing-box/apm-health/node1.hist")" "last_recovery="

# 5. 回归: lib/sbhealth-active.sh 不使用 gawk 扩展 strtonum
assert_eq "sbhealth-active.sh 不依赖 gawk strtonum" 0 "$(grep -c 'strtonum' "$T_ROOT/lib/sbhealth-active.sh" || true)"

# 6. 回归: 非 200 状态码即使响应体包含 "delay" 也必须判定失败
MOCK_BAD_STATUS="$T_TMP/mock_bad_status.sh"
cat > "$MOCK_BAD_STATUS" <<'EOF'
#!/bin/sh
printf 'HTTP/1.1 500 Internal Server Error\r\n\r\n{"delay":123}'
EOF
chmod +x "$MOCK_BAD_STATUS"
APM_SBH_ACTIVE_HTTP_CMD="$MOCK_BAD_STATUS" APM_SBH_ACTIVE_ONCE=1 sh "$T_ROOT/lib/sbhealth-active.sh"
assert_contains "HTTP 500 含 delay 仍判为失败" "$(cat "$A/run/apm-sbhealth/apm-socks-node1.state")" "state=degraded"

# 7. 回归: _sbh_act_url_enc 正确编码 URL (POSIX awk, 无 gawk 依赖)
enc_out=$(sh -c "$(sed -n '/^_sbh_act_url_enc()/,/^}/p' "$T_ROOT/lib/sbhealth-active.sh"); _sbh_act_url_enc 'https://www.gstatic.com/generate_204'")
assert_eq "URL 编码结果正确" "https%3A%2F%2Fwww.gstatic.com%2Fgenerate_204" "$enc_out"

# 8. 回归: sbh_active_run 收到 TERM 后清理子进程 sleep 且删除 pidfile
APM_SBH_ACTIVE_INTERVAL=30 APM_SBH_ACTIVE_ONCE=0 sh "$T_ROOT/lib/sbhealth-active.sh" &
_dpid=$!
sleep 1
kill -TERM "$_dpid" 2>/dev/null || :
wait "$_dpid" 2>/dev/null || :
sleep 1
assert_fail "TERM 后 daemon.pid 已清理" test -e "$A/run/apm-sbhealth/daemon.pid"

# 9. 回归: 逐 Profile 授权 failover 联动 (未授权绝不 switch, 显式 fo 才 switch/reset)
FO_LOG="$T_TMP/fo.log"
: > "$FO_LOG"
MOCK_FO="$T_TMP/mock_fo.sh"
cat > "$MOCK_FO" <<EOF
#!/bin/sh
printf '%s %s\n' "\$1" "\$2" >> "$FO_LOG"
exit 0
EOF
chmod +x "$MOCK_FO"
cat > "$A/etc/sing-box/config.json" <<'EOF'
{
  "outbounds": [
    { "type": "socks", "tag": "apm-socks-node1" },
    { "type": "socks", "tag": "apm-socks-node3" }
  ],
  "experimental": {
    "clash_api": {
      "external_controller": "127.0.0.1:29123",
      "secret": "0123456789abcdef0123456789abcdef"
    }
  }
}
EOF
printf 'node3 on 0 fo\n' > "$A/run/apm-sbhealth/profiles"
rm -f "$A/run/apm-sbhealth/"*.state
printf 'fail\n' > "$MOCK_MODE_FILE"
APM_SBH_ACTIVE_FAILOVER_CMD="$MOCK_FO" APM_SBH_ACTIVE_ONCE=1 sh "$T_ROOT/lib/sbhealth-active.sh"
APM_SBH_ACTIVE_FAILOVER_CMD="$MOCK_FO" APM_SBH_ACTIVE_ONCE=1 sh "$T_ROOT/lib/sbhealth-active.sh"
assert_contains "未授权 node1 保持 exit=socks" "$(cat "$A/run/apm-sbhealth/apm-socks-node1.state")" "exit=socks"
assert_contains "已授权 node3 切换为 exit=direct" "$(cat "$A/run/apm-sbhealth/apm-socks-node3.state")" "exit=direct"
assert_not_contains "未授权 node1 从未触发 switch" "$(cat "$FO_LOG")" "switch apm-socks-node1"
assert_contains "已授权 node3 触发 switch" "$(cat "$FO_LOG")" "switch apm-socks-node3"
printf 'ok\n' > "$MOCK_MODE_FILE"
APM_SBH_ACTIVE_FAILOVER_CMD="$MOCK_FO" APM_SBH_ACTIVE_ONCE=1 sh "$T_ROOT/lib/sbhealth-active.sh"
assert_contains "已授权 node3 恢复后回到 exit=socks" "$(cat "$A/run/apm-sbhealth/apm-socks-node3.state")" "exit=socks"
assert_contains "已授权 node3 恢复后触发 reset" "$(cat "$FO_LOG")" "reset apm-socks-node3"

t_done
