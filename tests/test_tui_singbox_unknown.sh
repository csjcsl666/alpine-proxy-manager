# shellcheck shell=sh
# TUI sing-box 页面 不认识的实例类型的卡片 (纯函数 不开终端)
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

t_done
