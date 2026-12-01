# shellcheck shell=sh
# TUI sing-box 页面 不认识的实例类型的卡片 与 版本线维护状态行 (纯函数 不开终端)
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
t_load common environment state core model policy txn report client snell singbox sbhealth manager tui

D=$T_TMP/inst
mkdir -p "$D"
printf 'id=Future-01\nname=Future-01\ntype=trojan\nenabled=true\nlisten=::\nlisten_port=20999\n' > "$D/Future-01.conf"
OUT=$(_tui_inst_card "$D/Future-01.conf")
assert_contains "未知类型卡片带实例 ID 与类型" "$OUT" "Future-01  类型 trojan"
assert_contains "未知类型卡片说明不管理并拒绝写操作" "$OUT" "拒绝所有重新生成配置的写操作"
assert_not_contains "未知类型卡片不显示监听端口 (不能显示成正常)" "$OUT" "监听端口"

CF_VERSION_EXACT=v1.13.14
CF_VERSION_REPORTED=1.13.14
OUT=$(_tui_singbox_line_status)
assert_contains "1.13.14 显示版本线与落后个数" "$OUT" "版本线：1.13 线 官方已停止更新"
assert_contains "落后 7 个" "$OUT" "7 个补丁版本"
CF_VERSION_EXACT=unknown
CF_VERSION_REPORTED=1.14.2
OUT=$(_tui_singbox_line_status)
assert_contains "回退到自报版本 1.14 线维护中" "$OUT" "官方维护中"
CF_VERSION_EXACT=
CF_VERSION_REPORTED=9.9.9
assert_eq "没有信息的版本不显示" "" "$(_tui_singbox_line_status)"
t_done
