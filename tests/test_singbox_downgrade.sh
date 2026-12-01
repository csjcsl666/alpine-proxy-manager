# shellcheck shell=sh
# 降级保护: 实例目录里有本版本不认识的类型时 拒绝一切重新生成配置的写操作 不静默丢弃入站
# 背景 v0.9.7 实测 不认识的类型 list 显示启用且监听中 add 其他实例时重新生成配置会静默丢掉那个入站
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
t_load common environment state core model policy txn report client snell singbox sbhealth

PM="$T_ROOT/bin/proxy-manager"
if ! mk_elf_stub "$T_TMP/probe" "probe"; then
    t_skip "ELF 桩只支持 x86_64, test_singbox_downgrade.sh 全部跳过"
    t_done
    exit $?
fi
# shellcheck source=tests/sb_common.sh
. "$(dirname "$0")/sb_common.sh"

INST() { printf '%s/etc/alpine-proxy-manager/instances/%s.conf' "$A" "$1"; }
CFG() { cat "$A/etc/sing-box/config.json"; }
ready() { new_s "$1"; "$PM" sing-box install >/dev/null 2>&1; }
# 在实例目录里造一个不认识类型的实例 (模拟更新的 APM 创建了新协议后用户降级)
mkunknown() { # 实例ID 类型
    printf 'id=%s\nname=%s\ntype=%s\nenabled=true\nlisten=::\nlisten_port=20999\ncredential.password=PasswordNumberOne0123456789abc\ntransport.type=tcp\n' "$1" "$1" "$2" > "$(INST "$1")"
    chmod 600 "$(INST "$1")"
}

# ---- 纯函数 ----
G=$T_TMP/gen
mkdir -p "$G"
printf 'id=A-01\nname=A-01\ntype=anytls\nenabled=true\nlisten=::\nlisten_port=20001\ncredential.password=PasswordNumberOne0123456789abc\ntls.mode=self-signed\ntls.server_name=apm.local\ntls.certificate_path=/etc/sing-box/tls/A-01.crt\ntls.key_path=/etc/sing-box/tls/A-01.key\ntransport.type=tcp\n' > "$G/A-01.conf"
assert_eq "只有已知类型 没有未知" "" "$(_sb_unknown_types "$G")"
assert_contains "只有已知类型 生成成功" "$(sb_generate_config "$G" 2>&1)" '"tag": "A-01"'
printf 'id=V-01\nname=V-01\ntype=trojan\nenabled=true\nlisten=::\nlisten_port=20002\n' > "$G/V-01.conf"
assert_eq "识别出未知类型" "V-01:trojan" "$(_sb_unknown_types "$G")"
OUT=$(sb_generate_config "$G" 2>&1); RC=$?
assert_eq "有未知类型时生成失败" 1 "$RC"
assert_contains "说明原因" "$OUT" "不认识的实例类型"
assert_contains "列出实例与类型" "$OUT" "实例 V-01 类型 trojan"
assert_contains "给出出路" "$OUT" "sing-box delete"
assert_not_contains "失败时不输出半截配置" "$OUT" '"inbounds"'
printf 'id=E-01\nname=E-01\ntype=\nenabled=true\n' > "$G/E-01.conf"
assert_contains "类型为空也被识别" "$(_sb_unknown_types "$G")" "E-01:空"

# ---- 端到端 ----
ready d1
"$PM" sing-box add anytls --name Known-01 --port 20443 >/dev/null 2>&1
CFG_BEFORE=$(CFG)
assert_contains "已知实例在配置里" "$CFG_BEFORE" '"tag": "Known-01"'
mkunknown Future-01 trojan

OUT=$("$PM" sing-box list 2>&1)
assert_contains "list 标出类型未知" "$OUT" "类型未知"
assert_not_contains "list 不把未知类型显示成监听中" "$(printf '%s\n' "$OUT" | grep Future-01)" "监听中"

OUT=$("$PM" sing-box add anytls --name Known-02 --port 20444 2>&1); RC=$?
assert_eq "add 被拒绝" 1 "$RC"
assert_contains "add 说明原因" "$OUT" "不认识的实例类型"
assert_eq "add 没有创建实例文件" 0 "$(ls "$A/etc/alpine-proxy-manager/instances/" | grep -c Known-02)"
assert_eq "add 没有改配置" "$CFG_BEFORE" "$(CFG)"

OUT=$("$PM" sing-box disable Known-01 2>&1); RC=$?
assert_eq "disable 被拒绝" 1 "$RC"
assert_eq "disable 没有改实例文件" true "$(kv_get "$(INST Known-01)" enabled)"
assert_eq "disable 没有改配置" "$CFG_BEFORE" "$(CFG)"

OUT=$(printf 'x\n' | "$PM" sing-box set Known-01 port 20555 2>&1); RC=$?
assert_eq "set port 被拒绝" 1 "$RC"
assert_eq "set 没有改端口" 20443 "$(kv_get "$(INST Known-01)" listen_port)"

assert_ok "未知实例文件原样保留" test -f "$(INST Future-01)"
assert_eq "只读命令不受影响 check" 0 "$("$PM" sing-box check >/dev/null 2>&1; echo $?)"

# 出路 删除不认识的实例之后 写操作恢复
OUT=$("$PM" sing-box delete Future-01 2>&1); RC=$?
assert_eq "删除未知实例成功" 0 "$RC"
assert_eq "未知实例文件已删除" 0 "$(ls "$A/etc/alpine-proxy-manager/instances/" | grep -c Future-01)"
OUT=$("$PM" sing-box add anytls --name Known-02 --port 20444 2>&1); RC=$?
assert_eq "删除后 add 恢复" 0 "$RC"
assert_contains "新实例进入配置" "$(CFG)" '"tag": "Known-02"'
assert_contains "旧实例仍在配置" "$(CFG)" '"tag": "Known-01"'

t_done
