# shellcheck shell=sh
# ECN 管理: tcp_ecn 的 0 1 2 识别与切换 fallback 读取 ss -ti 实际协商统计 原值保存与恢复 无权限与内核不支持 TUI 入口
# 全部用 APM_SYSROOT 下的假 /proc 与假 ss, 不接触真实内核参数
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
t_load common environment state core model policy txn report client snell snellnet anytlsgw singbox sbhealth manager lowmem ecn tui

PM="$T_ROOT/bin/proxy-manager"
A=$T_TMP/sys
mk_sysroot "$A" alpine
mkdir -p "$A/proc/sys/net/ipv4" "$A/run"
export APM_SYSROOT="$A" APM_TUI_ANSI=0
LC_ALL=en_US.UTF-8
export LC_ALL
P=$A/proc/sys/net/ipv4/tcp_ecn
FB=$A/proc/sys/net/ipv4/tcp_ecn_fallback
ORIG=$A/run/alpine-proxy-manager/ecn.orig
ecn() { ( APM_EUID=${EUID_T:-0}; export APM_EUID; sh "$PM" ecn "$@" ) 2>&1; }

# 假 ss: 内容来自 $T_TMP/ss.out, 返回码来自 $T_TMP/ss.rc
cat > "$T_TMP/ss" <<'EOS'
#!/bin/sh
printf '%s\n' "$*" > "$(dirname "$0")/ss.args"
cat "$(dirname "$0")/ss.out"
exit "$(cat "$(dirname "$0")/ss.rc" 2>/dev/null || echo 0)"
EOS
chmod +x "$T_TMP/ss"
export APM_SS="$T_TMP/ss"
TAB=$(printf '\t')
conn() { # 端口 信息词...
    printf '0      0         10.0.0.2:%s     203.0.113.5:443\n' "$1"
    shift
    printf '%s cubic wscale:7,7 rto:201 rtt:20/10 mss:1448 cwnd:10 %s send 1bps\n' "$TAB" "$*"
}
echo 0 > "$T_TMP/ss.rc"

# ---- 内核不支持 ----
out=$(ecn status)
assert_contains "不支持: 状态说明没有 tcp_ecn" "$out" "内核支持：不支持"
out=$(ecn set 1); rc=$?
assert_contains "不支持: 设置给出原因" "$out" "内核不提供 tcp_ecn"
assert_eq "不支持: 设置返回非零" 1 "$( ecn set 1 >/dev/null; echo $? )"

# ---- 三种取值与 fallback ----
for v in 0 1 2; do
    printf '%s\n' "$v" > "$P"
    out=$(ecn status)
    assert_contains "tcp_ecn=$v 被识别" "$(ecn detail)" "net.ipv4.tcp_ecn = $v"
done
printf '0\n' > "$P"; assert_contains "0 是关闭" "$(ecn status)" "当前模式：关闭（不请求也不接受）"
printf '1\n' > "$P"; assert_contains "1 是主动收发" "$(ecn status)" "主动收发"
printf '2\n' > "$P"; assert_contains "2 是被动接受" "$(ecn status)" "被动接受"
printf '5\n' > "$P"; assert_contains "其他取值如实标注" "$(ecn status)" "其他取值 5（本页不提供切换）"
printf '2\n' > "$P"
assert_contains "没有 fallback 文件" "$(ecn status)" "失败回退：内核没有提供"
printf '1\n' > "$FB"; assert_contains "fallback=1" "$(ecn status)" "失败回退：开启"
printf '0\n' > "$FB"; assert_contains "fallback=0" "$(ecn status)" "失败回退：关闭"

# ---- 切换 保存原值 恢复 ----
printf '2\n' > "$P"; rm -f "$ORIG"
assert_contains "未修改过: 诊断说明没有原值" "$(ecn detail)" "没有经 APM 修改"
assert_not_contains "未修改过: 默认页不显示原值行" "$(ecn status)" "切换之前"
out=$(ecn set 1)
assert_eq "切换到 1: 值写入" 1 "$(cat "$P")"
assert_contains "切换到 1: 输出前后值" "$out" "tcp_ecn：2 -> 1"
assert_contains "切换提示只影响新连接且不改配置文件" "$out" "只对之后新建的连接生效"
assert_eq "原值已保存为 2" 2 "$(cat "$ORIG")"
out=$(ecn set 0)
assert_eq "切换到 0: 值写入" 0 "$(cat "$P")"
assert_eq "多次切换原值仍是最初的 2" 2 "$(cat "$ORIG")"
assert_contains "状态显示可恢复的原值" "$(ecn status)" "切换之前：被动接受"
out=$(ecn set 2)
assert_eq "切换到 2: 值写入" 2 "$(cat "$P")"
out=$(ecn set 2)
assert_contains "相同值不重复修改" "$out" "已经是 2"
printf '0\n' > "$P"
out=$(ecn restore)
assert_eq "恢复: 回到原值 2" 2 "$(cat "$P")"
assert_contains "恢复: 输出" "$out" "已恢复为原值 2"
assert_eq "恢复后保存文件已删除" 0 "$([ -e "$ORIG" ] && echo 1 || echo 0)"
assert_contains "没有保存过时恢复不改动" "$(ecn restore)" "不需要恢复"
assert_eq "没有保存过时恢复不动当前值" 2 "$(cat "$P")"
# 用命令别名
ecn off >/dev/null; assert_eq "off = 0" 0 "$(cat "$P")"
ecn active >/dev/null; assert_eq "active = 1" 1 "$(cat "$P")"
ecn passive >/dev/null; assert_eq "passive = 2" 2 "$(cat "$P")"
ecn restore >/dev/null
# 参数检查
out=$(ecn set 3); assert_contains "set 3 被拒绝" "$out" "只能是 0 1 2"
assert_eq "set 3 不改动" 2 "$(cat "$P")"
assert_eq "set 无参数是用法错误 (返回 2)" 2 "$( ecn set >/dev/null; echo $? )"
assert_eq "未知子命令返回 2" 2 "$( ecn bogus >/dev/null; echo $? )"

# ---- 无权限: 不修改 不假装成功 给出手动命令 ----
printf '2\n' > "$P"; rm -f "$ORIG"
out=$(EUID_T=1000 ecn set 1); rc=$( EUID_T=1000 ecn set 1 >/dev/null; echo $? )
assert_eq "非 root: 值不变" 2 "$(cat "$P")"
assert_eq "非 root: 返回非零" 1 "$rc"
assert_contains "非 root: 给出手动命令" "$out" "sudo sysctl -w net.ipv4.tcp_ecn=1"
assert_not_contains "非 root: 不假装成功" "$out" "->"
assert_eq "非 root: 没有保存原值" 0 "$([ -e "$ORIG" ] && echo 1 || echo 0)"
# 非 root 仍可查看状态
assert_contains "非 root: 可以看状态" "$(EUID_T=1000 ecn status)" "当前模式：被动接受"
ecn set 0 >/dev/null
out=$(EUID_T=1000 ecn restore)
assert_contains "非 root 恢复: 给出手动命令" "$out" "sudo sysctl -w net.ipv4.tcp_ecn=2"
assert_eq "非 root 恢复: 值不变" 0 "$(cat "$P")"
ecn restore >/dev/null

# ---- 写入失败 (只读文件) 如实报告 ----
if [ "$(id -u)" != 0 ]; then
    printf '2\n' > "$P"; rm -f "$ORIG"; chmod 444 "$P"
    out=$(ecn set 1)
    assert_contains "写入失败: 明确原因" "$out" "写入"
    assert_eq "写入失败: 值不变" 2 "$(cat "$P")"
    chmod 644 "$P"; rm -f "$ORIG"
else
    t_skip "以 root 运行时无法构造只读写入失败 (跳过)"
fi

# ---- ss 实际协商 ----
printf '1\n' > "$P"
: > "$T_TMP/ss.out"
out=$(ecn status)
assert_contains "没有连接: 显示无可检测连接" "$out" "没有可检测的连接（不代表失败）"
assert_not_contains "没有连接: 不报协商数" "$out" "条协商了"
{ conn 40001 ecn ecnseen; conn 40002 ecn; conn 40003 ecnseen; conn 40004; conn 40005 cubic; } > "$T_TMP/ss.out"
out=$(ecn status)
assert_contains "ss 参数包含 -e (iproute2 7.2 没有 -e 不输出 ecn 标记) 与 established 过滤" "$(cat "$T_TMP/ss.args")" "-H -tine state established"
assert_contains "默认页: 本次读取与协商数" "$out" "本次读到本机直接连接 5 条，2 条协商了 ECN"
assert_not_contains "默认页不堆参数与术语" "$out" "ecnseen"
out=$(ecn detail)
assert_contains "连接总数 5" "$out" "计入的连接：5"
assert_contains "已协商 2 (ecn 与 ecn+ecnseen)" "$out" "已协商（ecn）：2"
assert_contains "未协商 3" "$out" "未协商：3"
assert_contains "ecnseen 2 条且与 ecn 分开计数" "$out" "见过 ECT 标记（ecnseen）：2"
assert_contains "说明不统计 CE" "$out" "CE 拥塞标记：本页不统计"
# 回环与 TUN 本机段不计入 单独报告条数
conn_a() { # 本地 对端 端口 词...
    printf '0      0         %s:%s     %s:443\n' "$1" "$3" "$2"
    shift 3
    printf '%s cubic wscale:7,7 rto:201 rtt:20/10 mss:1448 cwnd:10 %s send 1bps\n' "$TAB" "$*"
}
{ conn_a 10.0.0.2 203.0.113.5 43001 ecn ecnseen; conn_a 127.0.0.1 127.0.0.1 43002 ecn; conn_a '[::1]' '[::1]' 43003 ecn; conn_a 172.19.0.1 198.51.100.7 43004 ecn ecnseen; conn_a '[::ffff:127.0.0.1]' '[::ffff:127.0.0.1]' 43005 ecn; } > "$T_TMP/ss.out"
mkdir -p "$A/sys/class/net/tun0" "$A/sys/class/net/eth0"
: > "$A/sys/class/net/tun0/tun_flags"
cat > "$T_TMP/ip" <<'EOS'
#!/bin/sh
printf '5: tun0    inet 172.19.0.1/30 scope global tun0\n'
EOS
chmod +x "$T_TMP/ip"
out=$(APM_IP=$T_TMP/ip ecn detail)
assert_contains "回环与 TUN 本机段不计入: 只统计 1 条" "$out" "计入的连接：1"
assert_contains "回环 3 条 (IPv4 IPv6 映射地址) 单独报告" "$out" "排除的回环连接：3"
assert_contains "TUN 本机段 1 条单独报告" "$out" "排除的本机 TUN 段连接：1"
assert_contains "只统计的那 1 条已协商" "$out" "已协商（ecn）：1"
assert_contains "帮助说明每段分别协商" "$(ecn help)" "每段分别协商"
# 有 TUN 接口但读不到地址: 不假装排除 明确提示
cat > "$T_TMP/ip-bad" <<'EOS'
#!/bin/sh
exit 1
EOS
chmod +x "$T_TMP/ip-bad"
assert_contains "读不到 TUN 地址: 默认页也提示" "$(APM_IP=$T_TMP/ip-bad ecn status)" "可能包含本机 TUN 段"
out=$(APM_IP=$T_TMP/ip-bad ecn detail)
assert_contains "读不到 TUN 地址: 明确提示可能包含 TUN 本机段" "$out" "无法排除 TUN 本机段"
assert_contains "读不到 TUN 地址: 回环仍排除" "$out" "排除的回环连接：3"
rm -rf "$A/sys/class/net/tun0"
out=$(ecn detail)
assert_not_contains "没有 TUN 接口: 不提示无法排除" "$out" "无法排除 TUN 本机段"
assert_contains "没有 TUN 接口: 172.19 的连接正常计入" "$out" "计入的连接：2"
# 只有回环时: 无可检测连接 但回环条数照常报告
{ conn_a 127.0.0.1 127.0.0.1 43010 ecn; } > "$T_TMP/ss.out"
out=$(ecn detail)
assert_contains "只有回环连接: 无可检测连接" "$out" "计入的连接：0"
assert_contains "只有回环连接: 回环条数报告" "$out" "排除的回环连接：1"
assert_contains "只有回环连接: 默认页说明无可检测" "$(ecn status)" "没有可检测的连接"
# 只有 ecnseen 的连接不算协商成功
conn 41000 ecnseen > "$T_TMP/ss.out"
out=$(ecn detail)
assert_contains "仅 ecnseen: 已协商 0" "$out" "已协商（ecn）：0"
assert_contains "仅 ecnseen: seen 1" "$out" "（ecnseen）：1"
# ss 失败与缺失
printf 'ss: boom\n' > "$T_TMP/ss.out"; echo 1 > "$T_TMP/ss.rc"
out=$(ecn status)
assert_contains "ss 失败: 明确原因" "$out" "无法检查（ss 执行失败"
assert_not_contains "ss 失败: 不误报为协商失败" "$out" "条协商了"
echo 0 > "$T_TMP/ss.rc"
out=$(APM_SS=/nonexistent/ss ecn status)
assert_contains "没有 ss: 明确原因" "$out" "找不到 ss 命令"
# 配置文件提示
mkdir -p "$A/etc/sysctl.d"
printf 'net.ipv4.tcp_ecn = 1\n' > "$A/etc/sysctl.d/99-ecn.conf"
assert_contains "sysctl 配置里有 tcp_ecn: 提示重启后按它恢复" "$(ecn status)" "99-ecn.conf 设置了 ECN，重启后以它为准"
rm -f "$A/etc/sysctl.d/99-ecn.conf"
assert_not_contains "没有配置文件: 不提示" "$(ecn status)" "开机配置"

# ---- 不改动其他东西: 只有 tcp_ecn 与 run 下的原值文件 ----
printf '2\n' > "$P"; printf '1\n' > "$FB"; ecn set 1 >/dev/null
assert_eq "fallback 没有被改动" 1 "$(cat "$FB")"
assert_eq "没有创建 sysctl 配置文件" 0 "$(ls "$A/etc/sysctl.d" 2>/dev/null | wc -l | tr -d ' ')"
ecn restore >/dev/null

# ---- TUI: 主菜单一级入口 ECN 管理 (第 7 项, 不属于任何 Core 或协议菜单, 没有安装任何 Core 也能用) ----
tui() { printf '%b' "$1" | ( APM_EUID=${EUID_T:-0}; export APM_EUID; tui_run ) 2>&1; }
printf '2\n' > "$P"; rm -f "$ORIG"; : > "$T_TMP/ss.out"
assert_eq "测试环境没有安装任何 Core (ECN 不依赖 Core)" 0 "$(ls "$A/usr/local/bin" 2>/dev/null | wc -l | tr -d ' ')"
out=$(tui '0\n')
assert_contains "TUI: 主菜单有 ECN 管理入口" "$out" "ECN 管理"
out=$(tui '4\n0\n0\n')
assert_not_contains "TUI: 状态与诊断里没有 ECN" "$out" "ECN 管理（TCP"
out=$(tui '1\n0\n0\n')
assert_not_contains "TUI: Snell 菜单里没有 ECN" "$out" "tcp_ecn"
out=$(tui '2\n0\n0\n')
assert_not_contains "TUI: sing-box 菜单里没有 ECN" "$out" "tcp_ecn"
out=$(tui '8\n0\n0\n')
assert_contains "TUI: ECN 页显示当前模式" "$out" "当前模式：被动接受"
assert_contains "TUI: ECN 页显示回退" "$out" "失败回退："
assert_contains "TUI: 没有连接显示无可检测连接" "$out" "没有可检测的连接"
assert_not_contains "TUI: 默认页不直接展示内核参数名" "$out" "net.ipv4"
assert_contains "TUI: 当前项标记" "$out" "被动接受：只在对端请求时使用 [当前]"
assert_contains "TUI: 关闭选项" "$out" "1. 关闭 ECN"
assert_contains "TUI: 主动收发" "$out" "2. 主动收发"
assert_contains "TUI: 被动接受" "$out" "3. 被动接受"
assert_contains "TUI: 恢复" "$out" "恢复切换前的原值"
# 主动收发(2) 回车 返回(0) 退出(0)
out=$(APM_TUI_PAUSE=1 tui '8\n2\n\n0\n0\n')
assert_eq "TUI: 选主动收发后 tcp_ecn=1" 1 "$(cat "$P")"
assert_contains "TUI: 显示执行结果" "$out" "tcp_ecn：2 -> 1"
assert_contains "TUI: 切换后页面显示新值" "$out" "当前模式：主动收发"
out=$(tui '8\n1\n0\n0\n')
assert_eq "TUI: 关闭 ECN 后 tcp_ecn=0" 0 "$(cat "$P")"
out=$(tui '8\n4\n0\n0\n')
assert_eq "TUI: 恢复后回到原值 2" 2 "$(cat "$P")"
out=$(EUID_T=1000 tui '8\n3\n0\n0\n')
assert_eq "TUI 非 root: 值不变" 2 "$(cat "$P")"
assert_contains "TUI 非 root: 提示手动命令" "$out" "sudo sysctl -w net.ipv4.tcp_ecn=2"
# TUI 页面显示与实际内核状态一致 (有连接时)
{ conn 42001 ecn ecnseen; conn 42002; } > "$T_TMP/ss.out"
out=$(tui '8\n0\n0\n')
assert_contains "TUI: 连接统计与 ss 一致 (2 条 1 条协商)" "$out" "本次读到本机直接连接 2 条，1 条协商了 ECN"

# ---- V110-003: 状态区分 入口 取消路径 ----
printf '2\n' > "$P"; rm -f "$ORIG"
assert_contains "命令行默认页指向诊断与帮助" "$(ecn status)" "apm ecn detail"
assert_ok "命令行默认页不超过 12 行" test "$(ecn status | wc -l)" -le 12
assert_contains "命令行 help: 不保证改善" "$(ecn help)" "不保证速度或延迟改善"
out=$(tui '8\n5\n\n0\n0\n')
assert_contains "TUI: 详细诊断入口" "$out" "net.ipv4.tcp_ecn = 2"
out=$(tui '8\n6\n\n0\n0\n')
assert_contains "TUI: 帮助入口" "$out" "每段分别协商"
assert_eq "查看诊断与帮助不改值" 2 "$(cat "$P")"
if [ "$(id -u)" != 0 ]; then
    chmod 000 "$P"
    out=$(ecn status)
    assert_contains "读不到取值: 显示无法读取" "$out" "当前模式：无法读取"
    assert_not_contains "读不到取值: 不当作关闭" "$out" "当前模式：关闭"
    chmod 644 "$P"
else
    t_skip "以 root 运行时无法构造不可读参数 (跳过)"
fi
mv "$P" "$P.off"
out=$(tui '8\n0\n0\n')
assert_contains "内核不支持: 明确说明" "$out" "内核支持：不支持"
assert_not_contains "内核不支持: 不提供切换项" "$out" "关闭 ECN"
assert_contains "内核不支持: 仍有诊断入口" "$out" "1. 详细诊断"
mv "$P.off" "$P"
# 原值是 3 (新内核) 时切换后能原样恢复
printf '3\n' > "$P"; rm -f "$ORIG"
ecn set 1 >/dev/null
assert_contains "原值 3: 状态说可恢复" "$(ecn status)" "切换之前：其他取值 3"
ecn restore >/dev/null
assert_eq "原值 3: 实际恢复" 3 "$(cat "$P")"
assert_contains "帮助明确 ecnseen 不是 CE" "$(ecn help)" "ecnseen 不是 CE，不能据此判断发生过拥塞"
t_done
