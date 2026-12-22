# shellcheck shell=sh
# 实际版本与元数据不一致或无法自报时 CLI 和 TUI 共用同一口径
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
t_load common environment state core model policy txn report client snell singbox sbhealth manager tui

PM="$T_ROOT/bin/proxy-manager"
if ! mk_elf_stub "$T_TMP/probe" "probe"; then
    t_skip "ELF 桩只支持 x86_64"
    t_done
    exit $?
fi
# shellcheck source=tests/sb_common.sh
. "$(dirname "$0")/sb_common.sh"

display() { # CLI TOPIC 或 TUI
    if [ "$1" = tui ]; then
        printf '0\n' | ( _tui_init; tui_singbox_menu )
    else
        "$PM" sing-box "$1"
    fi
}

new_s display
for view in info status; do
    OUT=$(display "$view" 2>&1)
    assert_contains "$view 未安装" "$OUT" "未安装"
    assert_not_contains "$view 未安装没有版本行" "$OUT" "版本："
done
# V120-004-01: sing-box 未安装时 TUI 直接进入首次部署向导
OUT=$(display tui 2>&1)
assert_contains "tui 未安装" "$OUT" "首次部署"
assert_not_contains "tui 未安装没有版本行" "$OUT" "版本："

use_sha "$SHA_D"
assert_ok "安装指定的兼容版本" "$PM" sing-box install --release v1.13.14
for view in info status tui; do
    OUT=$(display "$view" 2>&1)
    assert_contains "$view 显示实际版本" "$OUT" "版本：1.13.14"
    assert_not_contains "$view 没有版本线说明" "$OUT" "版本线："
    assert_not_contains "$view 没有静态最新版本" "$OUT" "v1.14.7"
done

core_discover singbox
B=$(env_path "$CF_BINARY")
# 保留安装元数据 使用另一份可运行的 ELF 验证真正读取的是二进制
mk_elf_stub "$B" "sing-box version 1.14.2-rc.1"
for view in info status tui; do
    OUT=$(display "$view" 2>&1)
    assert_contains "$view 显示实际版本及后缀" "$OUT" "版本：1.14.2-rc.1"
    assert_not_contains "$view 不把元数据当实际版本" "$OUT" "1.13.14"
done

for reported in 'unexpected' ''; do
    mk_elf_stub "$B" "sing-box version $reported"
    for view in info status tui; do
        OUT=$(display "$view" 2>&1)
        assert_contains "$view 版本无法识别 ($reported)" "$OUT" "版本：未知"
    done
done
t_done
