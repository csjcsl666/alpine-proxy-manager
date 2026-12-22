#!/bin/sh
# shellcheck shell=sh
# V120-007 (01/02/03) 全 Core SOCKS5 分享链接 Fragment 解析兼容与 AnyTLS Gateway 线路名称管理测试
. "$(dirname "$0")/lib.sh"
t_load common environment state core model policy txn report client snell singbox sbhealth anytlsgw tui

export APM_TUI_ANSI=0

# ---- V120-007-03 & V120-007-01: 共享解析器 Fragment 兼容与安全校验 ----
tui_socks_uri_parse "socks5://user1:pass1@192.0.2.100:9102#台湾"
assert_eq "中文 Fragment 解析成功" 0 $?
assert_eq "主机" "192.0.2.100" "$TUI_SK_HOST"
assert_eq "端口" "9102" "$TUI_SK_PORT"
assert_eq "用户" "user1" "$TUI_SK_USER"
assert_eq "密码" "pass1" "$TUI_SK_PASS"
assert_eq "中文备注" "台湾" "$TUI_SK_FRAG"

tui_socks_uri_parse "socks5://user1:pass1@192.0.2.100:9102#%E5%8F%B0%E7%81%A3"
assert_eq "百分号编码中文 Fragment 成功" 0 $?
assert_eq "解码中文备注" "台灣" "$TUI_SK_FRAG"

tui_socks_uri_parse "socks5://user1:pass1@192.0.2.100:9102#Taiwan%20Home+1"
assert_eq "编码空格与字面 + 成功" 0 $?
assert_eq "备注空格与 +" "Taiwan Home+1" "$TUI_SK_FRAG"

tui_socks_uri_parse "socks5://user1:pass1@192.0.2.100:9102#"
assert_eq "空 Fragment 视为无名称" 0 $?
assert_eq "空备注" "" "$TUI_SK_FRAG"

tui_socks_uri_parse "socks5://u%231:p%2523x@192.0.2.100:9102#Node/1?a@b:80"
assert_eq "认证 %23/%2523 与 Fragment 内特殊字符" 0 $?
assert_eq "单次解码用户名" "u#1" "$TUI_SK_USER"
assert_eq "单次解码密码" "p%23x" "$TUI_SK_PASS"
assert_eq "主体主机不受 Fragment 内 @ 影响" "192.0.2.100" "$TUI_SK_HOST"
assert_eq "主体端口" "9102" "$TUI_SK_PORT"
assert_eq "Fragment 保留 /?@:" "Node/1?a@b:80" "$TUI_SK_FRAG"

tui_socks_uri_parse "socks5://user1:pass1@[2001:db8::1]:9102#IPv6节点"
assert_eq "IPv6 + Fragment" 0 $?
assert_eq "IPv6 主机" "[2001:db8::1]" "$TUI_SK_HOST"
assert_eq "IPv6 备注" "IPv6节点" "$TUI_SK_FRAG"

# 负例: 主体路径/查询、第二个 #、控制字符、畸形 %、方向控制符、非法 UTF-8
tui_socks_uri_parse "socks5://192.0.2.1:1080/path#ok"
assert_eq "主体路径仍被拒绝" 1 $?
tui_socks_uri_parse "socks5://192.0.2.1:1080?q=1#ok"
assert_eq "主体查询仍被拒绝" 1 $?
tui_socks_uri_parse "socks5://192.0.2.1:1080#a#b"
assert_eq "第二个未编码 # 被拒绝" 1 $?
tui_socks_uri_parse "socks5://192.0.2.1:1080#bad%2"
assert_eq "畸形百分号编码被拒绝" 1 $?
tui_socks_uri_parse "socks5://192.0.2.1:1080#a%00b"
assert_eq "NUL 字节被拒绝" 1 $?
tui_socks_uri_parse "socks5://192.0.2.1:1080#a%1Bb"
assert_eq "ESC 控制字符被拒绝" 1 $?
tui_socks_uri_parse "socks5://192.0.2.1:1080#a%E2%80%AEb"
assert_eq "Unicode 方向控制字符被拒绝" 1 $?
tui_socks_uri_parse "socks5://192.0.2.1:1080#%FF%FE"
assert_eq "无效 UTF-8 被拒绝" 1 $?

# ---- V120-007-02: AnyTLS Gateway 名称校验、状态校验与列表布局 ----
A="$T_TMP/v120_007_agw"
export APM_SYSROOT="$A"
mkdir -p "$A/etc/alpine-proxy-manager" "$A/etc/anytls-socks-gateway"
cat > "$A/etc/alpine-proxy-manager/anytlsgw.conf" <<'EOF'
next_id=4
listener.1.listen=0.0.0.0:10001
listener.1.password=AbCdEfGhIjKlMnOpQrStUvWx
listener.1.socks_server=192.0.2.10:443
listener.1.socks_username=u1
listener.1.socks_password=p1
listener.1.name=台湾家宽
listener.2.listen=0.0.0.0:10002
listener.2.password=BbCdEfGhIjKlMnOpQrStUvWx
listener.2.socks_server=192.0.2.20:443
listener.2.socks_username=u2
listener.2.socks_password=p2
listener.2.name=日本住宅
listener.3.listen=0.0.0.0:10003
listener.3.password=CbCdEfGhIjKlMnOpQrStUvWx
listener.3.socks_server=192.0.2.30:443
listener.3.socks_username=u3
listener.3.socks_password=p3
EOF

_agw_check_state "$A/etc/alpine-proxy-manager/anytlsgw.conf"
assert_eq "含合法 name 键通过状态校验" 0 $?

list_out=$(_tui_agw_list_pretty)
assert_contains "列表计数" "$list_out" "当前线路：3 条"
assert_contains "已命名线路 1" "$list_out" "  1. [台湾家宽] 10001 → 192.0.2.10:443"
assert_contains "已命名线路 2" "$list_out" "  2. [日本住宅] 10002 → 192.0.2.20:443"
assert_contains "未命名线路 3 无占位" "$list_out" "  3. 10003 → 192.0.2.30:443"

# 孤儿 name 键必须被拒绝
printf 'listener.99.name=孤儿\n' >> "$A/etc/alpine-proxy-manager/anytlsgw.conf"
_agw_check_state "$A/etc/alpine-proxy-manager/anytlsgw.conf" >/dev/null 2>&1
assert_eq "孤儿名称键被拒绝" 1 $?

# name 键不进入生成的 config.json
sed -i '/^listener\.99\.name=/d' "$A/etc/alpine-proxy-manager/anytlsgw.conf"
gen_json=$(agw_gen_json "$A/etc/alpine-proxy-manager/anytlsgw.conf")
assert_not_contains "config.json 不包含 name 字段" "$gen_json" "台湾家宽"
assert_not_contains "config.json 不包含 name 键" "$gen_json" '"name"'

# _agw_name_ok 校验
_agw_name_ok "合法名称 123"
assert_eq "合法名称通过" 0 $?
_agw_name_ok "超长名称超长名称超长名称超长名称超长名称超长名称超长名称"
assert_eq "超过 64 字节名称被拒绝" 1 $?
_agw_name_ok "$(printf 'bad\033[31m')"
assert_eq "含 ESC 控制符名称被拒绝" 1 $?

# _agw_set_opt_key 保留 0600 权限
chmod 600 "$A/etc/alpine-proxy-manager/anytlsgw.conf"
_agw_set_opt_key "$A/etc/alpine-proxy-manager/anytlsgw.conf" "listener.3.name" "香港中转"
assert_eq "改名后文件权限仍为 600" "600" "$(stat -c %a "$A/etc/alpine-proxy-manager/anytlsgw.conf" 2>/dev/null || stat -f %Lp "$A/etc/alpine-proxy-manager/anytlsgw.conf")"
assert_eq "改名后读取新名称" "香港中转" "$(_agw_get "$A/etc/alpine-proxy-manager/anytlsgw.conf" 3 name)"

# 安装入口支持 Fragment -> 线路名称
assert_contains "install 分支读取 TUI_SK_FRAG" "$(sed -n '3325,3375p' "$T_ROOT/lib/tui.sh")" "TUI_SK_FRAG"
assert_contains "install 分支传递 --name" "$(sed -n '3325,3375p' "$T_ROOT/lib/tui.sh")" "--name"

# 窄终端长中文名称截断 (保留 ID/端口/完整出口地址)
_agw_set_opt_key "$A/etc/alpine-proxy-manager/anytlsgw.conf" "listener.1.name" "这是一个非常非常长的中文线路名称用来测试窄终端截断"
narrow_out=$(APM_TUI_COLS=50 _tui_agw_list_pretty)
assert_contains "窄终端截断保留省略号" "$narrow_out" "…"
assert_contains "窄终端截断保留端口与完整地址" "$narrow_out" "10001 → 192.0.2.10:443"

# 极窄终端 (32 列) 自动缩进续行, 不截断地址
wrap_out=$(APM_TUI_COLS=32 _tui_agw_list_pretty)
assert_contains "极窄终端自动续行保留完整地址" "$wrap_out" "     10001 → 192.0.2.10:443"

t_done
