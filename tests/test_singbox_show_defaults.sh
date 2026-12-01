# shellcheck shell=sh
# 查看页展示 sing-box 官方文档明确的默认行为 只列文档写了默认的项
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
t_load common environment state core model policy txn report client snell singbox sbhealth

PM="$T_ROOT/bin/proxy-manager"
if ! mk_elf_stub "$T_TMP/probe" "probe"; then
    t_skip "ELF 桩只支持 x86_64, test_singbox_show_defaults.sh 全部跳过"
    t_done
    exit $?
fi
# shellcheck source=tests/sb_common.sh
. "$(dirname "$0")/sb_common.sh"
new_s sd1
"$PM" sing-box install >/dev/null 2>&1
"$PM" sing-box add anytls --name A-01 --port 20443 >/dev/null 2>&1
"$PM" sing-box add hysteria2 --name H-01 --port 20444 >/dev/null 2>&1
"$PM" sing-box add tuic --name T-01 --port 20445 >/dev/null 2>&1
"$PM" sing-box add shadowsocks --name S-01 --port 20446 >/dev/null 2>&1
OUT=$("$PM" sing-box show H-01 2>&1)
assert_contains "hysteria2 不限速" "$OUT" "不限速"
assert_contains "hysteria2 认证失败 404" "$OUT" "404 页面"
assert_contains "hysteria2 不启用混淆" "$OUT" "不启用混淆"
OUT=$("$PM" sing-box show T-01 2>&1)
assert_contains "tuic 认证等待" "$OUT" "auth_timeout"
assert_contains "tuic 心跳" "$OUT" "heartbeat"
assert_contains "tuic 拥塞控制仍显示默认" "$OUT" "默认 (cubic)"
OUT=$("$PM" sing-box show A-01 2>&1)
assert_contains "anytls 默认 padding" "$OUT" "默认 padding scheme"
OUT=$("$PM" sing-box show S-01 2>&1)
assert_not_contains "shadowsocks 没有官方默认行 (文档没有可列的项)" "$OUT" "官方默认"
t_done
