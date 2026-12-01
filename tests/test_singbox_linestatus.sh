# shellcheck shell=sh
# sing-box 版本线维护状态: 本机常量表 不联网 显示在 sing-box info
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
t_load common environment state core model policy txn report client snell singbox sbhealth

PM="$T_ROOT/bin/proxy-manager"
assert_contains "1.13.14 落后 7 个" "$(core_singbox_line_status v1.13.14)" "落后该线最后版本 7 个补丁版本"
assert_contains "1.13.14 已停止更新" "$(core_singbox_line_status 1.13.14)" "官方已停止更新"
assert_contains "1.13.21 是最后版本" "$(core_singbox_line_status v1.13.21)" "最后版本 v1.13.21"
assert_not_contains "1.13.21 不说落后" "$(core_singbox_line_status v1.13.21)" "落后"
assert_contains "1.14.6 维护中" "$(core_singbox_line_status v1.14.6)" "官方维护中"
assert_eq "1.15 没有信息 不猜" "" "$(core_singbox_line_status v1.15.0-alpha.15)"
assert_eq "非 1.x 没有信息" "" "$(core_singbox_line_status v2.0.0)"
assert_eq "空版本没有信息" "" "$(core_singbox_line_status "")"
assert_eq "垃圾输入没有信息" "" "$(core_singbox_line_status 'abc')"
assert_eq "1.13 的补丁位带后缀" 1 "$(core_singbox_line_status 1.13.20-rc1 | grep -c '落后该线最后版本 1 个')"

if ! mk_elf_stub "$T_TMP/probe" "probe"; then
    t_skip "ELF 桩只支持 x86_64, 端到端部分跳过"
    t_done
    exit $?
fi
# shellcheck source=tests/sb_common.sh
. "$(dirname "$0")/sb_common.sh"
new_s ls1
"$PM" sing-box install >/dev/null 2>&1
OUT=$("$PM" sing-box info 2>&1)
assert_contains "info 显示版本线 (默认 1.14.6 维护中)" "$OUT" "版本线：1.14 线 官方维护中"
# 仍可选择的 1.13 线 (D176 保留版本选择能力)
new_s ls2
use_sha "$SHA_D"
"$PM" sing-box install --release v1.13.14 >/dev/null 2>&1
OUT=$("$PM" sing-box info 2>&1)
assert_contains "info 显示版本线 (选择 1.13.14)" "$OUT" "版本线：1.13 线 官方已停止更新"
assert_contains "info 显示落后个数" "$OUT" "落后该线最后版本 7 个补丁版本"
t_done
