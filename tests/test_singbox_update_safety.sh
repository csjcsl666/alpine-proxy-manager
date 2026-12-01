# shellcheck shell=sh
# sing-box 更新 降级与中断恢复的安全性: 真实二进制替换 配置与实例不被改动 被强杀后的恢复
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
t_load common environment state core model policy txn report client snell singbox sbhealth lowmem resource resource_singbox

PM="$T_ROOT/bin/proxy-manager"
if ! mk_elf_stub "$T_TMP/probe" "probe"; then
    t_skip "ELF 桩只支持 x86_64, test_singbox_update_safety.sh 全部跳过"
    t_done
    exit $?
fi
# shellcheck source=tests/sb_common.sh
. "$(dirname "$0")/sb_common.sh"

BIN() { printf '%s/usr/local/bin/sing-box' "$A"; }
reported() { "$(BIN)" version 2>/dev/null | sed -n 's/^sing-box version //p' | head -n 1; }
instsum() { (cd "$A/etc/alpine-proxy-manager/instances" && cksum -- *.conf); }
cfgsum() { cksum < "$A/etc/sing-box/config.json"; }
ready2() { # 目录名 安装版本 SHA
    new_s "$1"
    use_sha "$3"
    "$PM" sing-box install --release "$2" >/dev/null 2>&1
    "$PM" sing-box add anytls --name Alpha-01 --port 20443 >/dev/null 2>&1
    "$PM" sing-box add shadowsocks --name Beta-01 --port 20444 >/dev/null 2>&1
}

# ---- 正常升级再降级: 真实二进制替换 配置与实例保持不变 ----
ready2 s1 v1.13.14 "$SHA_D"
assert_eq "起点二进制自报" 1.13.14 "$(reported)"
assert_eq "起点有两个实例" 2 "$(ls "$A/etc/alpine-proxy-manager/instances" | wc -l | tr -d ' ')"
IS0=$(instsum); CF0=$(cfgsum)
use_sha "$SHA_N"
OUT=$("$PM" sing-box update v1.14.2 2>&1)
assert_eq "升级成功" 0 $?
assert_eq "升级后二进制自报" 1.14.2 "$(reported)"
assert_eq "升级后实例文件不变" "$IS0" "$(instsum)"
assert_eq "升级后配置不变" "$CF0" "$(cfgsum)"
assert_not_contains "升级没有降级提示" "$OUT" "这是降级"
assert_fail "升级后没有 .old" test -e "$(BIN).old"
use_sha "$SHA_D"
OUT=$("$PM" sing-box update v1.13.14 2>&1)
assert_eq "降级成功" 0 $?
assert_contains "降级有明确提示" "$OUT" "这是降级 (v1.14.2 -> v1.13.14)"
assert_eq "降级后二进制自报" 1.13.14 "$(reported)"
assert_eq "降级后元数据" v1.13.14 "$(kv_get "$(META)" exact_release)"
assert_eq "降级后实例文件不变" "$IS0" "$(instsum)"
assert_eq "降级后配置不变" "$CF0" "$(cfgsum)"
assert_ok "降级后运行中" running
assert_fail "降级后没有 .old" test -e "$(BIN).old"

# ---- 降级目标不接受当前配置: 指出具体实例 现状原样保留 ----
ready2 s2 v1.14.2 "$SHA_N"
use_sha "$SHA_D"
IS0=$(instsum); CF0=$(cfgsum); BIN0=$(cksum < "$(BIN)"); META0=$(cat "$(META)")
printf 'Beta-01' > "$K/check_reject_text"
: > "$K/calls"
OUT=$("$PM" sing-box update v1.13.14 2>&1)
assert_eq "降级被拒绝" 1 $?
assert_contains "指出出问题的实例" "$OUT" "实例 Beta-01 (类型 shadowsocks) 单独检查失败"
assert_not_contains "没有误报正常实例" "$OUT" "实例 Alpha-01 (类型"
assert_contains "说明现状未改" "$OUT" "现有版本与配置未改动"
assert_eq "拒绝时没有停服务" 0 "$(count_calls stop)"
assert_eq "拒绝时二进制不变" "$BIN0" "$(cksum < "$(BIN)")"
assert_eq "拒绝时元数据不变" "$META0" "$(cat "$(META)")"
assert_eq "拒绝时实例不变" "$IS0" "$(instsum)"
assert_eq "拒绝时配置不变" "$CF0" "$(cfgsum)"
assert_fail "拒绝时没有 .old" test -e "$(BIN).old"
assert_ok "拒绝后仍运行" running
# 全局配置问题: 每个实例单独都通过
printf 'Alpha-01\nBeta-01\n' > "$K/check_reject_text"
OUT=$("$PM" sing-box update v1.13.14 2>&1)
assert_eq "全局不兼容被拒绝" 1 $?
assert_contains "说明实例单独都通过" "$OUT" "每个实例单独检查都通过"
: > "$K/check_reject_text"

# ---- 被强杀后的恢复 (元数据是最后一个已验证版本的权威记录) ----
# 构造被打断的状态: 正式路径是未验证的新二进制 .old 是旧二进制 元数据还是旧版本
mkint() { # 目录名 起点版本 起点SHA 新版本 新SHA
    ready2 "$1" "$2" "$3"
    mv -f -- "$(BIN)" "$(BIN).old"
    W=$T_TMP/ex-$1; rm -rf "$W"; mkdir -p "$W"
    tar -xzf "$ZIPS/sing-box-${4#v}-linux-amd64-musl.tar.gz" -C "$W"
    cp -- "$W/sing-box-${4#v}-linux-amd64-musl/sing-box" "$(BIN)"
    chmod 755 "$(BIN)"
}
mkint i1 v1.13.14 "$SHA_D" v1.14.2 "$SHA_N"
assert_eq "构造: 正式路径是新版本" 1.14.2 "$(reported)"
IS0=$(instsum)
use_sha "$SHA_D"
OUT=$("$PM" sing-box update v1.13.14 2>&1)
assert_eq "中断后再次 update 成功" 0 $?
assert_contains "说明检测到中断" "$OUT" "检测到上次更新被中断"
assert_eq "已用 .old 恢复旧版本" 1.13.14 "$(reported)"
assert_fail "恢复后没有 .old" test -e "$(BIN).old"
assert_eq "恢复后元数据不变" v1.13.14 "$(kv_get "$(META)" exact_release)"
assert_eq "恢复后实例不变" "$IS0" "$(instsum)"
assert_ok "恢复后运行中" running

# 正式路径丢失 (mv 之后 新二进制尚未就位被杀)
ready2 i2 v1.13.14 "$SHA_D"
mv -f -- "$(BIN)" "$(BIN).old"
use_sha "$SHA_D"
OUT=$("$PM" sing-box update v1.13.14 2>&1)
assert_eq "正式路径缺失 update 成功" 0 $?
assert_contains "缺失时恢复" "$OUT" "检测到上次更新被中断"
assert_eq "缺失时已恢复" 1.13.14 "$(reported)"
assert_fail "缺失恢复后没有 .old" test -e "$(BIN).old"

# 更新已成功但 .old 没来得及删: 只清理残留 不动当前二进制
ready2 i3 v1.13.14 "$SHA_D"
cp -- "$(BIN)" "$(BIN).old"
BIN0=$(cksum < "$(BIN)")
OUT=$("$PM" sing-box update v1.13.14 2>&1)
assert_eq "残留 .old update 成功" 0 $?
assert_contains "清理残留" "$OUT" "清理了上次更新遗留的"
assert_eq "清理残留不动当前二进制" "$BIN0" "$(cksum < "$(BIN)")"
assert_fail "残留已清理" test -e "$(BIN).old"

# 两者都对不上元数据: 拒绝 两个文件都不动
ready2 i4 v1.13.14 "$SHA_D"
W=$T_TMP/ex-i4; rm -rf "$W"; mkdir -p "$W"
tar -xzf "$ZIPS/sing-box-1.14.2-linux-amd64-musl.tar.gz" -C "$W"
cp -- "$W/sing-box-1.14.2-linux-amd64-musl/sing-box" "$(BIN).old"
cp -- "$W/sing-box-1.14.2-linux-amd64-musl/sing-box" "$(BIN)"
tar -xzf "$ZIPS/sing-box-1.13.99-linux-amd64-musl.tar.gz" -C "$W"
cp -- "$W/sing-box-1.13.99-linux-amd64-musl/sing-box" "$(BIN)"
A0=$(cksum < "$(BIN)"); B0=$(cksum < "$(BIN).old")
OUT=$("$PM" sing-box update --force v1.13.14 2>&1)
assert_eq "对不上元数据时拒绝" 1 $?
assert_contains "说明不一致" "$OUT" "与元数据记录的 1.13.14 不一致"
assert_eq "拒绝时正式二进制不动" "$A0" "$(cksum < "$(BIN)")"
assert_eq "拒绝时 .old 不动" "$B0" "$(cksum < "$(BIN).old")"

# .old 是符号链接: 不跟随 不处理
ready2 i5 v1.13.14 "$SHA_D"
ln -s /etc/passwd "$(BIN).old"
OUT=$("$PM" sing-box update v1.13.14 2>&1)
assert_eq ".old 是符号链接时拒绝" 1 $?
assert_ok "符号链接没有被删除" test -L "$(BIN).old"

# ---- 只读命令提示被打断的更新 不处理 ----
ready2 i6 v1.13.14 "$SHA_D"
OUT=$("$PM" sing-box status 2>&1)
assert_not_contains "正常时没有警告" "$OUT" "上次更新可能被打断"
cp -- "$(BIN)" "$(BIN).old"
for c in status info; do
    OUT=$("$PM" sing-box $c 2>&1)
    assert_contains "$c 提示被打断的更新" "$OUT" "上次更新可能被打断"
done
assert_ok "只读命令没有处理 .old" test -f "$(BIN).old"

# ---- 实例文件损坏: 更新前明确拒绝 不下载 不改动 ----
ready2 c1 v1.13.14 "$SHA_D"
I=$A/etc/alpine-proxy-manager/instances
cp "$I/Alpha-01.conf" "$I/Bad-01.conf"
sed -i 's/^id=.*/id=Bad-01/; s/^name=.*/name=Bad-01/; s/^listen_port=.*/listen_port=notaport/' "$I/Bad-01.conf"
BIN0=$(cksum < "$(BIN)"); CF0=$(cfgsum); : > "$K/dl.log"; : > "$K/calls"
OUT=$("$PM" sing-box update --force --yes 2>&1)
assert_eq "实例文件损坏时更新被拒绝" 1 $?
assert_contains "指出损坏的实例文件" "$OUT" "实例 Bad-01"
assert_contains "说明原因与出路" "$OUT" "请先修复或用 sing-box delete 删除后再更新"
assert_eq "拒绝时没有下载" 0 "$(wc -l < "$K/dl.log" | tr -d ' ')"
assert_eq "拒绝时没有停服务" 0 "$(count_calls stop)"
assert_eq "拒绝时二进制不变" "$BIN0" "$(cksum < "$(BIN)")"
assert_eq "拒绝时配置不变" "$CF0" "$(cfgsum)"
assert_ok "拒绝后仍运行" running
# 重启同理: 坏实例文件会让重启后起不来 所以事先拒绝 运行中的服务保持不动
: > "$K/calls"
OUT=$("$PM" sing-box restart 2>&1)
assert_eq "实例文件损坏时重启被拒绝" 1 $?
assert_contains "重启拒绝指出损坏的实例文件" "$OUT" "实例 Bad-01"
assert_contains "重启拒绝说明出路" "$OUT" "请先修复或用 sing-box delete 删除后再重启"
assert_eq "拒绝重启时没有调用 restart" 0 "$(count_calls restart)"
assert_ok "拒绝重启后仍运行" running
# 不认识类型的实例不阻止更新 (更新不重新生成配置)
rm -f "$I/Bad-01.conf"
printf 'id=V-01\nname=V-01\ntype=trojan\nenabled=true\nlisten=::\nlisten_port=20999\n' > "$I/V-01.conf"
OUT=$("$PM" sing-box update --force v1.13.14 2>&1)
assert_eq "不认识类型的实例不阻止更新" 0 $?
assert_contains "更新完成" "$OUT" "更新完成并已验证"
assert_eq "更新没有重新生成配置" "$CF0" "$(cfgsum)"

# ---- 资源档位提示 (按有效内存上限) ----
MIB=1048576
assert_contains "64 MiB 档" "$(core_singbox_mem_note $((64 * MIB)))" "sing-box 64 MiB 档"
assert_contains "64 MiB 档含限制" "$(core_singbox_mem_note $((64 * MIB)))" "并发与大流量受限"
assert_contains "64 MiB 档指向资源管理" "$(core_singbox_mem_note $((64 * MIB)))" "proxy-manager resource"
assert_contains "128 MiB 档注明未经真实验证" "$(core_singbox_mem_note $((128 * MIB)))" "尚无真实 VPS 验证"
assert_eq "512 MiB 无提示" "" "$(core_singbox_mem_note $((512 * MIB)))"
assert_eq "未知上限无提示" "" "$(core_singbox_mem_note "")"
assert_eq "0 无提示" "" "$(core_singbox_mem_note 0)"
assert_eq "非数字无提示" "" "$(core_singbox_mem_note abc)"
new_s m1
use_sha "$SHA_LOW"
printf 'MemTotal: 65536 kB\nMemFree: 1000 kB\nMemAvailable: 30000 kB\nSwapTotal: 0 kB\nSwapFree: 0 kB\n' > "$A/proc/meminfo"
OUT=$("$PM" sing-box install 2>&1)
assert_eq "64 MiB 机器 install 成功" 0 $?
assert_contains "install 末尾显示档位说明" "$OUT" "sing-box 64 MiB 档"
assert_contains "info 显示档位说明" "$("$PM" sing-box info 2>&1)" "sing-box 64 MiB 档"
assert_not_contains "status 不显示档位说明" "$("$PM" sing-box status 2>&1)" "sing-box 64 MiB 档"
new_s m2
printf 'MemTotal: 1048576 kB\nMemFree: 1000 kB\nMemAvailable: 500000 kB\nSwapTotal: 0 kB\nSwapFree: 0 kB\n' > "$A/proc/meminfo"
OUT=$("$PM" sing-box install 2>&1)
assert_not_contains "1 GiB 机器没有档位说明" "$OUT" "sing-box 64 MiB 档"

# ---- 版本比较 ----
assert_ok "1.13.14 低于 1.14.2" _sb_ver_lt v1.13.14 v1.14.2
assert_ok "1.13.9 低于 1.13.14 (按数字而不是字符串)" _sb_ver_lt 1.13.9 1.13.14
assert_fail "相等不是低于" _sb_ver_lt v1.14.2 1.14.2
assert_fail "高于不是低于" _sb_ver_lt v1.14.2 v1.13.21

t_done
