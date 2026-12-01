#!/bin/sh
# shellcheck shell=sh
# 多实例异常 与 CLI TUI doctor 状态一致性: 同一份异常状态在 list status doctor TUI 卡片 与更新前预检里报告同一组事实
# 场景 实例文件损坏 手工造成的端口冲突 不认识的类型 运行配置缺少入站 (旧版降级后) 一个实例异常不影响另一个实例的显示
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
t_load common environment state core model policy txn report client snell singbox sbhealth manager tui

PM="$T_ROOT/bin/proxy-manager"
if ! mk_elf_stub "$T_TMP/probe" "probe"; then
    t_skip "ELF 桩只支持 x86_64, test_singbox_consistency.sh 全部跳过"
    t_done
    exit $?
fi
# shellcheck source=tests/sb_common.sh
. "$(dirname "$0")/sb_common.sh"
I() { printf '%s/etc/alpine-proxy-manager/instances' "$A"; }
ready() { new_s "$1"; "$PM" sing-box install >/dev/null 2>&1; "$PM" sing-box add anytls --port 20001 >/dev/null 2>&1; "$PM" sing-box add vless --port 20002 >/dev/null 2>&1; }

# ---- 健康基线: 没有任何界面报告问题 ----
ready c0
assert_eq "健康: 没有实例问题" "" "$(_sb_instance_problems)"
assert_contains "健康: list 两个实例都监听中" "$("$PM" sing-box list)" "AnyTLS-01  anytls  启用, 监听中"
assert_not_contains "健康: list 没有问题标记" "$("$PM" sing-box list)" "! "
assert_not_contains "健康: doctor 没有实例问题" "$("$PM" doctor 2>&1)" "实例问题"
assert_not_contains "健康: status 没有实例问题" "$("$PM" sing-box status 2>&1)" "实例问题"

# ---- 实例文件损坏: 另一个实例不受牵连 ----
ready c1
sed -i 's/^listen_port=20002/listen_port=notaport/' "$(I)/VLESS-01.conf"
P=$(_sb_instance_problems)
assert_contains "损坏: 问题指向 VLESS-01" "$P" "VLESS-01"
assert_contains "损坏: 原因是配置无效" "$P" "配置无效"
assert_not_contains "损坏: AnyTLS-01 不受牵连" "$P" "AnyTLS-01"
L=$("$PM" sing-box list)
assert_contains "损坏: list 标出 VLESS-01" "$L" "VLESS-01  vless  启用, ! 配置无效"
assert_contains "损坏: list 里 AnyTLS-01 照常显示监听中" "$L" "AnyTLS-01  anytls  启用, 监听中"
assert_contains "损坏: doctor 报告同一个实例" "$("$PM" doctor 2>&1)" "实例问题：警告 实例 VLESS-01 配置无效"
assert_contains "损坏: status 报告同一个实例" "$("$PM" sing-box status 2>&1)" "实例问题：警告 实例 VLESS-01 配置无效"
assert_contains "损坏: TUI 卡片同样标出" "$(_tui_inst_card "$(I)/VLESS-01.conf")" "配置无效"
assert_eq "损坏: 重启被预检拒绝" 1 "$("$PM" sing-box restart >/dev/null 2>&1; echo $?)"
assert_contains "损坏: 重启拒绝指出实例" "$("$PM" sing-box restart 2>&1)" "实例 VLESS-01"
assert_ok "损坏: 拒绝后服务仍在运行" running
assert_eq "损坏: doctor 只是警告 退出码不变" 0 "$("$PM" doctor >/dev/null 2>&1; echo $?)"

# ---- 手工造成的端口冲突 (add 与 set 会拒绝, 手工编辑实例文件才会出现) ----
ready c2
sed -i 's/^listen_port=20002/listen_port=20001/' "$(I)/VLESS-01.conf"
P=$(_sb_instance_problems)
assert_contains "冲突: 报告 VLESS-01 与 AnyTLS-01 冲突" "$P" "VLESS-01	与实例 AnyTLS-01 的 TCP 端口 20001 冲突"
assert_contains "冲突: 两个实例各报一次" "$P" "AnyTLS-01	与实例 VLESS-01 的 TCP 端口 20001 冲突"
L=$("$PM" sing-box list)
assert_contains "冲突: list 标出 VLESS-01" "$L" "VLESS-01  vless  启用, ! 与实例 AnyTLS-01 的 TCP 端口 20001 冲突"
assert_contains "冲突: list 标出 AnyTLS-01" "$L" "AnyTLS-01  anytls  启用, ! 与实例 VLESS-01 的 TCP 端口 20001 冲突"
assert_contains "冲突: doctor 报告" "$("$PM" doctor 2>&1)" "实例问题：警告 实例 VLESS-01 与实例 AnyTLS-01 的 TCP 端口 20001 冲突"
assert_contains "冲突: TUI 卡片" "$(_tui_inst_state "$(I)/VLESS-01.conf")" "冲突"
"$PM" sing-box restart >/dev/null 2>&1
assert_eq "冲突: 重启被预检拒绝 (不再声称已重启并验证)" 1 $?
"$PM" sing-box update --force >/dev/null 2>&1
assert_eq "冲突: 更新被预检拒绝" 1 $?
# 禁用其中一个后问题消失 各界面同步恢复
"$PM" sing-box disable VLESS-01 >/dev/null 2>&1
assert_eq "冲突: 禁用一个后没有问题" "" "$(_sb_instance_problems)"
assert_not_contains "冲突: 禁用后 doctor 没有实例问题" "$("$PM" doctor 2>&1)" "实例问题"
# 同端口不同传输层不是冲突 (TCP 与 UDP)
ready c2b
"$PM" sing-box add tuic --port 20001 >/dev/null 2>&1
assert_eq "TCP 与 UDP 同号端口不是冲突" "" "$(_sb_instance_problems)"

# ---- 不认识的类型: list 与 TUI 都不当作正常实例 ----
ready c3
printf 'id=Future-01\nname=Future-01\ntype=trojan\nenabled=true\nlisten=::\nlisten_port=20999\n' > "$(I)/Future-01.conf"
assert_eq "未知类型不算实例问题 (有专门的降级保护)" "" "$(_sb_instance_problems)"
assert_contains "未知类型: list 标明类型未知" "$("$PM" sing-box list)" "类型未知"
assert_contains "未知类型: TUI 卡片" "$(_tui_inst_card "$(I)/Future-01.conf")" "不认识该类型"
"$PM" sing-box add anytls --port 20003 >/dev/null 2>&1
assert_eq "未知类型: 写操作被拒绝" 1 $?

# ---- 运行配置缺少入站 ----
ready c4
mkdir -p "$T_TMP/v"; rm -f "$T_TMP/v"/*; cp "$(I)/AnyTLS-01.conf" "$T_TMP/v/"
sb_generate_config "$T_TMP/v" > "$A/etc/sing-box/config.json"
assert_contains "缺入站: doctor 警告" "$("$PM" doctor 2>&1)" "运行配置：警告 (已启用的实例 VLESS-01"
"$PM" sing-box sync >/dev/null 2>&1
assert_eq "缺入站: sync 后恢复" "" "$(_sb_config_drift)"
assert_not_contains "缺入站: 恢复后 doctor 没有警告" "$("$PM" doctor 2>&1)" "运行配置：警告"

t_done
