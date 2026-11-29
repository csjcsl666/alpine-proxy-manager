# shellcheck shell=sh
# 更新前的配置兼容性检查与迁移 (1.0.0 清理早期配置校验不严留下的历史问题)
# 真实历史配置: 1.0.0 之前的校验器只检查键名不检查取值 所以旧实例里可以有 dns-ip-preference = ipv4-first (官方二进制记录错误后静默回落 default 实例照常运行)
# 这些配置不能通过改旧测试数据来回避 下面直接写入这样的配置 再验证 检测 交互迁移 取消 失败回滚 不重复触发 跨版本 非交互安全退出
# 全部在模拟系统中进行 PSK 与密码均为虚构
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
t_load common environment state core model policy txn report client snell snellnet snellstls compat

PM="$T_ROOT/bin/proxy-manager"
if ! mk_elf_stub "$T_TMP/probe" "probe"; then
    t_skip "ELF 桩只支持 x86_64, test_compat_migrate.sh 全部跳过"
    t_done
    exit $?
fi
if ! command -v script >/dev/null 2>&1; then
    t_skip "没有 script 命令 无法分配伪终端 test_compat_migrate.sh 全部跳过"
    t_done
    exit $?
fi

MSG_OK='2026-01-01 00:00:00.000000 [server_main] <NOTIFY> snell-server v6.0.0 (Aug  7 2026)'
ZIPS=$T_TMP/zips
DL=$T_TMP/dl
mk_dl_shim "$DL"
mk_snell_zip "$ZIPS" v6.0.0 "$MSG_OK"

printf '== 适用规则 (版本触发 不是每次更新都检查)\n'
A_() { compat_applicable "$@"; }
assert_eq "0.9.7 到 1.0.0 适用" "snell|snell-config-1" "$(A_ manager 0.9.7 1.0.0)"
assert_eq "0.9.7 到 1.0.0-dev.1 适用 (开发版按数字部分)" "snell|snell-config-1" "$(A_ manager 0.9.7 1.0.0-dev.1)"
assert_eq "跳过中间版本 0.8.4 到 1.0.0 适用" "snell|snell-config-1" "$(A_ manager 0.8.4 1.0.0)"
assert_eq "更早的 0.5.2 到 1.2.0 适用" "snell|snell-config-1" "$(A_ manager 0.5.2 1.2.0)"
assert_eq "未知源版本按 0.0.0 适用" "snell|snell-config-1" "$(A_ manager '' 1.0.0)"
assert_eq "1.0.0 到 1.0.1 不适用 (已经越过)" "" "$(A_ manager 1.0.0 1.0.1)"
assert_eq "1.0.0-dev.2 到 1.0.0 不适用 (同一数字版本)" "" "$(A_ manager 1.0.0-dev.2 1.0.0)"
assert_eq "0.9.7 到 0.9.8 不适用 (没有越过)" "" "$(A_ manager 0.9.7 0.9.8)"
assert_eq "0.9.6 到 0.9.7 不适用" "" "$(A_ manager 0.9.6 0.9.7)"
assert_eq "Core 轴 (没有注册规则) 不适用" "" "$(A_ core v6.0.0rc2 v6.0.0)"
assert_eq "指定 Core 过滤" "" "$(A_ manager 0.9.7 1.0.0 singbox)"

# 模拟系统
new_s() {
    A=$T_TMP/$1
    rm -rf "$A"
    mk_sysroot "$A" alpine
    mk_sim_system "$A"
    K=$A/fake-rc
    mkdir -p "$K"
    echo stopped > "$K/state"
    : > "$K/dl.log"
    APM_SYSROOT=$A
    APM_FAKE_RC_DIR=$K
    APM_EUID=0
    APM_ARCH=x86_64
    APM_DOWNLOADER=$DL
    APM_TEST_ZIPS=$ZIPS
    APM_TEST_DL_LOG=$K/dl.log
    APM_SNELL_WAIT=1
    export APM_SYSROOT APM_FAKE_RC_DIR APM_EUID APM_ARCH APM_DOWNLOADER APM_TEST_ZIPS APM_TEST_DL_LOG APM_SNELL_WAIT
    unset APM_VAR APM_ETC APM_BACKUP_DIR APM_BACKUP_KEEP APM_ROOT
}
conf=/etc/snell/snell-server.conf
CONF() { printf '%s' "$A$conf"; }
calls() { cat "$K/calls" 2>/dev/null; }
# 在伪终端里运行 输入从标准输入给出 (回车 y n 等)
pty() { # 输入 命令...
    local _in
    _in=$1
    shift
    # SHELL 固定为 /bin/sh script 会用它启动命令 (开发机的 SHELL 可能是沙盒里不存在的 shell)
    printf '%b' "$_in" | SHELL=/bin/sh timeout 60 script -qec "$*" /dev/null 2>&1 | tr -d '\r'
}

printf '== 检测 (历史配置 dns-ip-preference = ipv4-first)\n'
new_s a
printf 'HistPskAbcdef0123456789\n' | "$PM" snell install --port 20000 --psk-stdin >/dev/null 2>&1
# 与 0.9.x 的安装结果一致的配置加上手工写入的非法取值
sed -i 's/^dns-ip-preference = .*/dns-ip-preference = ipv4-first/' "$(CONF)"
sed -i '/^mode = /d' "$(CONF)"
printf 'mode = default\n' >> "$(CONF)"
cp "$(CONF)" "$T_TMP/a.orig"
OUT=$("$PM" snell compat-check 2>&1); RC=$?
assert_eq "有可选择修复的问题 退出码 10" 10 $RC
assert_contains "展示参数名" "$OUT" "参数 dns-ip-preference 当前值 ipv4-first"
assert_contains "说明技术含义" "$OUT" "官方二进制记录错误后静默回落 default"
assert_contains "展示合法选项" "$OUT" "合法选项 default prefer-ipv4 prefer-ipv6 ipv4-only ipv6-only"
assert_contains "展示推荐值" "$OUT" "推荐 default"
assert_not_contains "不显示 PSK" "$OUT" "HistPskAbcdef0123456789"
assert_eq "检测不改文件" "$(cksum < "$T_TMP/a.orig")" "$(cksum < "$(CONF)")"
printf '== 历史异常下 管理功能的提示与修复入口 (不再让用户日后锁死)\n'
OUT=$("$PM" snell config set mode unshaped 2>&1); RC=$?
assert_eq "config set 被拒绝" 1 $RC
assert_contains "说明当前配置本身不兼容" "$OUT" "当前配置与校验规则不兼容"
assert_contains "给出修复入口" "$OUT" "snell compat-migrate"
assert_eq "拒绝时配置没有改动" "$(cksum < "$T_TMP/a.orig")" "$(cksum < "$(CONF)")"
OUT=$("$PM" snell export info 2>&1)
assert_contains "导出被拒绝并给出入口" "$OUT" "snell compat-migrate"
OUT=$("$PM" snell info 2>&1)
assert_contains "info 提示配置校验" "$OUT" "配置校验：! 有 1 项与当前规范不兼容"
printf '== 其他类型的问题\n'
for c in 'ipv6 = maybe|ipv6|10' 'mode = foo|mode|10' 'dns = 1.1.1.1:53|dns|10' 'obfs = http|unknown|10' 'egress-interface = aaaaaaaaaaaaaaaaaaaa|iface|10'; do
    line=${c%%|*}; rest=${c#*|}; typ=${rest%%|*}; want=${rest##*|}
    cp "$T_TMP/a.orig" "$(CONF)"; sed -i '/^dns-ip-preference/d; /^mode = /d' "$(CONF)"
    printf '%s\n' "$line" >> "$(CONF)"
    "$PM" snell compat-check >/dev/null 2>&1
    assert_eq "$line 检测退出码" "$want" $?
done
cp "$T_TMP/a.orig" "$(CONF)"; sed -i '/^dns-ip-preference/d' "$(CONF)"; printf 'ipv-preference = ipv4-only\ndns-ip-preference = prefer-ipv6\n' >> "$(CONF)"
"$PM" snell compat-check >/dev/null 2>&1; assert_eq "别名与主键冲突 退出码 10" 10 $?
cp "$T_TMP/a.orig" "$(CONF)"; sed -i 's/^psk = .*/psk = short/' "$(CONF)"
OUT=$("$PM" snell compat-check 2>&1); RC=$?
assert_eq "PSK 非法只能人工处理 退出码 11" 11 $RC
assert_contains "说明更换 PSK 的后果" "$OUT" "更换 PSK 会让所有客户端失效"
cp "$T_TMP/a.orig" "$(CONF)"; sed -i 's/^listen = .*/listen = 0.0.0.0/' "$(CONF)"
"$PM" snell compat-check >/dev/null 2>&1; assert_eq "listen 非法 (官方会回落 0.0.0.0:7177) 只能人工处理" 11 $?
cp "$T_TMP/a.orig" "$(CONF)"
printf '== 健康配置: 直接通过 不交互\n'
new_s b
printf 'HistPskAbcdef0123456789\n' | "$PM" snell install --port 20000 --psk-stdin >/dev/null 2>&1
OUT=$("$PM" snell compat-check 2>&1); RC=$?
assert_eq "健康配置退出码 0" 0 $RC
assert_eq "健康配置没有输出" "" "$OUT"
OUT=$("$PM" snell compat-migrate 2>&1 </dev/null); RC=$?
assert_eq "非交互 migrate 安全退出 退出码 4" 4 $RC
assert_contains "说明需要交互终端" "$OUT" "需要交互终端"
printf '== 写锁可重入: 锁由祖先进程持有 (旧版 manager update 持锁调用新版安装器 再调用迁移)\n'
new_s e
printf 'HistPskAbcdef0123456789\n' | "$PM" snell install --port 20000 --psk-stdin >/dev/null 2>&1
mkdir -p "$T_TMP/wbin"
# 持锁的祖先必须是 Manager 自己的进程 (命令行含 proxy-manager) 模拟旧版 manager update 持锁再调用子进程
cat > "$T_TMP/wbin/proxy-manager" <<'EOW'
#!/bin/sh
mkdir -p "$APM_SYSROOT/var/lib/alpine-proxy-manager/snell.lock"
printf '%s\n' "$$" > "$APM_SYSROOT/var/lib/alpine-proxy-manager/snell.lock/pid"
"$1" snell config set name 锁测试
echo CHILD_RC=$?
test -d "$APM_SYSROOT/var/lib/alpine-proxy-manager/snell.lock" && echo LOCK_STILL_HELD
EOW
chmod +x "$T_TMP/wbin/proxy-manager"
OUT=$("$T_TMP/wbin/proxy-manager" "$PM" 2>&1)
assert_contains "锁由 Manager 祖先进程持有时子进程可以继续" "$OUT" "CHILD_RC=0"
assert_contains "祖先持有的锁没有被子进程释放" "$OUT" "LOCK_STILL_HELD"
rm -rf "$A/var/lib/alpine-proxy-manager/snell.lock"
# 持有者是测试 shell 本身 (不是 Manager 的进程) 即使它是祖先也拒绝 (这与既有的并发写测试一致)
mkdir -p "$A/var/lib/alpine-proxy-manager/snell.lock"
printf '%s\n' "$$" > "$A/var/lib/alpine-proxy-manager/snell.lock/pid"
"$PM" snell config set name 锁测试x >/dev/null 2>&1
assert_eq "非 Manager 的祖先进程持锁时仍然拒绝" 4 $?
sleep 30 &
SLP=$!
printf '%s\n' "$SLP" > "$A/var/lib/alpine-proxy-manager/snell.lock/pid"
OUT=$("$PM" snell config set name 锁测试2 2>&1); RC=$?
assert_eq "锁由无关的存活进程持有时仍然拒绝" 4 $RC
assert_contains "说明另一个写操作" "$OUT" "另一个 Manager 写操作正在运行"
kill "$SLP" 2>/dev/null
wait "$SLP" 2>/dev/null
rm -rf "$A/var/lib/alpine-proxy-manager/snell.lock"
printf '== 非交互: 不等待输入 安全退出 不改任何东西\n'
new_s a
printf 'HistPskAbcdef0123456789\n' | "$PM" snell install --port 20000 --psk-stdin >/dev/null 2>&1
sed -i 's/^dns-ip-preference = .*/dns-ip-preference = ipv4-first/' "$(CONF)"
cp "$(CONF)" "$T_TMP/a.orig"
OUT=$("$PM" snell compat-migrate 2>&1 </dev/null); RC=$?
assert_eq "非交互 退出码 4" 4 $RC
assert_eq "配置没有改动" "$(cksum < "$T_TMP/a.orig")" "$(cksum < "$(CONF)")"
assert_contains "给出后续处理方式" "$OUT" "在交互终端执行 proxy-manager snell compat-migrate"

printf '== 交互迁移: 默认推荐值 备份 验证 不重启\n'
: > "$K/calls"
core_discover snell; PID0=$CF_PID
OUT=$(pty '\n\ny\n' "$PM snell compat-migrate")
assert_contains "展示异常参数" "$OUT" "参数 dns-ip-preference 当前值 ipv4-first"
assert_contains "展示推荐项" "$OUT" "default (推荐"
assert_contains "汇总将执行的修改" "$OUT" "设置 dns-ip-preference = default"
assert_contains "迁移完成" "$OUT" "配置已迁移并通过新校验器验证"
assert_contains "配置里是合法值" "$(cat "$(CONF)")" "dns-ip-preference = default"
assert_not_contains "不再有非法值" "$(cat "$(CONF)")" "ipv4-first"
BAK=$(ls "$A"/var/lib/alpine-proxy-manager/backups/snell-server.conf.bak.* | head -n 1)
assert_ok "原配置有备份" test -f "$BAK"
assert_contains "备份是原始内容" "$(cat "$BAK")" "dns-ip-preference = ipv4-first"
assert_eq "备份权限 0600" 600 "$(stat -c %a "$BAK")"
assert_eq "其余键原样保留 listen" "$(sed -n 's/^listen = //p' "$T_TMP/a.orig")" "$(sed -n 's/^listen = //p' "$(CONF)")"
assert_eq "其余键原样保留 psk" "$(sed -n 's/^psk = //p' "$T_TMP/a.orig")" "$(sed -n 's/^psk = //p' "$(CONF)")"
assert_eq "配置权限" 640 "$(stat -c %a "$(CONF)")"
assert_eq "没有重启 Snell" 0 "$(grep -c '^snell restart$' "$K/calls" 2>/dev/null || true)"
core_discover snell
assert_eq "PID 不变" "$PID0" "$CF_PID"
assert_ok "迁移后 compat-check 通过" "$PM" snell compat-check
assert_ok "迁移后 config set 恢复可用" "$PM" snell config set mode unshaped
assert_ok "迁移后导出恢复可用" "$PM" snell export info
OUT=$(pty '\n' "$PM snell compat-migrate");
assert_contains "再次执行不重复迁移" "$OUT" "无需迁移"

printf '== 交互迁移: 用户选择其他合法值\n'
new_s c
printf 'HistPskAbcdef0123456789\n' | "$PM" snell install --port 20000 --psk-stdin >/dev/null 2>&1
sed -i 's/^dns-ip-preference = .*/dns-ip-preference = ipv4-first/' "$(CONF)"
pty '4\ny\n' "$PM snell compat-migrate" >/dev/null
assert_contains "选了第 4 项 ipv4-only" "$(cat "$(CONF)")" "dns-ip-preference = ipv4-only"

printf '== 交互迁移: 用户取消 配置不变\n'
new_s d
printf 'HistPskAbcdef0123456789\n' | "$PM" snell install --port 20000 --psk-stdin >/dev/null 2>&1
sed -i 's/^dns-ip-preference = .*/dns-ip-preference = ipv4-first/' "$(CONF)"
cp "$(CONF)" "$T_TMP/d.orig"
OUT=$(pty '\nn\n' "$PM snell compat-migrate; echo RC=\$?")
assert_contains "汇总处回答 n 取消" "$OUT" "RC=3"
assert_eq "取消后配置没有改动" "$(cksum < "$T_TMP/d.orig")" "$(cksum < "$(CONF)")"
assert_eq "取消后没有备份文件" 0 "$(ls "$A"/var/lib/alpine-proxy-manager/backups/snell-server.conf.bak.* 2>/dev/null | wc -l | tr -d ' ')"

printf '== 更新 (install.sh): 非交互安全退出 交互迁移 取消 失败回滚 不重复触发 健康配置零交互\n'
INSTALLER=$T_ROOT/install.sh
SRC=$T_TMP/srcrepo
mkdir -p "$SRC"
git -C "$SRC" init -q
cp -R "$T_ROOT/bin" "$T_ROOT/lib" "$SRC/"
N=0
commit_src() {
    N=$((N + 1))
    printf '%s\n' "$1" > "$SRC/VERSION"
    printf '# %s\n' "$1" >> "$SRC/lib/common.sh"
    git -C "$SRC" add -A
    git -C "$SRC" -c user.name=t -c user.email=t@example.invalid commit -q -m "$1"
    ARCH_F="$T_TMP/archive.$N.tgz"
    git -C "$SRC" archive --format=tar --prefix=alpine-proxy-manager-main/ HEAD | gzip -n > "$ARCH_F"
    APM_TEST_ARCHIVE=$ARCH_F
    export APM_TEST_ARCHIVE
}
IDL=$T_TMP/idl
cat > "$IDL" <<'EOS'
#!/bin/sh
while [ $# -gt 1 ]; do
    case $1 in
        -O) dest=$2; shift 2 ;;
        -T) shift 2 ;;
        *) shift ;;
    esac
done
cp "$APM_TEST_ARCHIVE" "$dest"
EOS
chmod +x "$IDL"
ROOT=$T_TMP/instroot
LINKP=$ROOT/usr/local/bin/proxy-manager
ver() { "$LINKP" --version 2>&1 | sed -n 's/^Alpine Proxy Manager //p'; }
run_inst() { # 非交互 (不使用控制终端 否则在开发者的终端里跑测试会真的提问)
    OUT=$(APM_COMPAT_NO_DEVTTY=1 APM_ROOT=$ROOT APM_DOWNLOADER=$IDL APM_DOWNLOAD_TRIES=1 sh "$INSTALLER" 2>&1 </dev/null); RC=$?
}
# 准备: 旧版本 0.9.7 已安装 Snell 配置含历史非法值
prep() { # 配置问题 (sed 表达式 空表示健康)
    new_s "$1"
    rm -rf "$ROOT"
    commit_src 0.9.7
    APM_ROOT=$ROOT APM_DOWNLOADER=$IDL APM_DOWNLOAD_TRIES=1 sh "$INSTALLER" >/dev/null 2>&1 </dev/null
    printf 'HistPskAbcdef0123456789\n' | "$PM" snell install --port 20000 --psk-stdin >/dev/null 2>&1
    [ -z "$2" ] || sed -i "$2" "$(CONF)"
    cp "$(CONF)" "$T_TMP/$1.orig"
    : > "$K/calls"
}
BADPREF='s/^dns-ip-preference = .*/dns-ip-preference = ipv4-first/'

prep u1 "$BADPREF"
assert_eq "起点 版本 0.9.7" 0.9.7 "$(ver)"
commit_src 1.0.0
run_inst
assert_eq "非交互遇到必须由用户决定的问题 更新中止" 1 "$RC"
assert_contains "说明原因与后续处理" "$OUT" "需要你在交互终端重新选择合法值"
assert_contains "说明不会等待输入" "$OUT" "不会替你决定也不会等待输入"
assert_eq "当前安装版本不变" 0.9.7 "$(ver)"
assert_eq "配置不变" "$(cksum < "$T_TMP/u1.orig")" "$(cksum < "$(CONF)")"
assert_eq "没有残留 release 目录" 1 "$(ls "$ROOT/usr/local/lib/alpine-proxy-manager/releases" | wc -l | tr -d ' ')"
assert_eq "没有重启 Snell" 0 "$(grep -c '^snell restart$' "$K/calls" 2>/dev/null || true)"

OUT=$(pty '\ny\n' "APM_ROOT=$ROOT APM_DOWNLOADER=$IDL APM_DOWNLOAD_TRIES=1 sh $INSTALLER; echo RC=\$?")
assert_contains "交互更新成功" "$OUT" "RC=0"
assert_contains "展示不兼容项" "$OUT" "参数 dns-ip-preference 当前值 ipv4-first"
assert_contains "迁移后继续更新" "$OUT" "配置迁移完成 继续更新"
assert_eq "更新到 1.0.0" 1.0.0 "$(ver)"
assert_contains "配置已迁移" "$(cat "$(CONF)")" "dns-ip-preference = default"
assert_eq "更新没有重启 Snell" 0 "$(grep -c '^snell restart$' "$K/calls" 2>/dev/null || true)"
assert_ok "迁移后管理功能可用" "$PM" snell config set mode unshaped

printf '== 更新: 输出被捕获但有控制终端 (旧版 manager update 的调用方式) 仍能交互 一次完成\n'
prep u2b "$BADPREF"
commit_src 1.0.0
OUT=$(pty '\ny\n' "sh -c 'APM_ROOT=$ROOT APM_DOWNLOADER=$IDL APM_DOWNLOAD_TRIES=1 sh $INSTALLER > $T_TMP/captured.out 2>&1; echo RC=\$?'")
assert_contains "安装器退出码 0" "$OUT" "RC=0"
assert_contains "提问显示在控制终端上" "$OUT" "参数 dns-ip-preference 当前值 ipv4-first"
assert_contains "被捕获的输出里有更新记录" "$(cat "$T_TMP/captured.out")" "配置迁移完成 继续更新"
assert_eq "更新到 1.0.0" 1.0.0 "$(ver)"
assert_contains "配置已迁移" "$(cat "$(CONF)")" "dns-ip-preference = default"

printf '== 更新: 用户取消 版本与配置都不变\n'
prep u2 "$BADPREF"
commit_src 1.0.0
OUT=$(pty '\nn\n' "APM_ROOT=$ROOT APM_DOWNLOADER=$IDL APM_DOWNLOAD_TRIES=1 sh $INSTALLER; echo RC=\$?")
assert_contains "取消后更新中止" "$OUT" "已取消, 更新中止"
assert_eq "版本不变" 0.9.7 "$(ver)"
assert_eq "配置不变" "$(cksum < "$T_TMP/u2.orig")" "$(cksum < "$(CONF)")"

printf '== 更新: 迁移后更新失败 配置与版本都恢复\n'
prep u3 "$BADPREF"
commit_src 1.0.0
OUT=$(pty '\ny\n' "APM_FAULT=post_switch APM_ROOT=$ROOT APM_DOWNLOADER=$IDL APM_DOWNLOAD_TRIES=1 sh $INSTALLER; echo RC=\$?")
assert_contains "安装后自检失败回滚" "$OUT" "安装后自检失败"
assert_contains "提示配置已恢复" "$OUT" "已恢复迁移前的配置"
assert_eq "版本回滚到 0.9.7" 0.9.7 "$(ver)"
assert_eq "配置恢复到迁移前逐字节相同" "$(cksum < "$T_TMP/u3.orig")" "$(cksum < "$(CONF)")"
assert_eq "没有重启 Snell" 0 "$(grep -c '^snell restart$' "$K/calls" 2>/dev/null || true)"

printf '== 更新: 只能人工处理的问题 安全中止\n'
prep u4 's/^psk = .*/psk = short/'
commit_src 1.0.0
run_inst
assert_eq "中止" 1 "$RC"
assert_contains "说明需要人工处理" "$OUT" "只能人工处理"
assert_not_contains "不显示 PSK" "$OUT" "psk = short"
assert_eq "版本不变" 0.9.7 "$(ver)"
assert_eq "配置不变" "$(cksum < "$T_TMP/u4.orig")" "$(cksum < "$(CONF)")"

printf '== 更新: 健康配置 没有任何交互 直接更新\n'
prep u5 ''
commit_src 1.0.0
run_inst
assert_eq "非交互更新成功" 0 "$RC"
assert_eq "更新到 1.0.0" 1.0.0 "$(ver)"
assert_not_contains "没有迁移提示" "$OUT" "不兼容"
assert_eq "配置不变" "$(cksum < "$T_TMP/u5.orig")" "$(cksum < "$(CONF)")"
assert_eq "没有备份文件" 0 "$(ls "$A"/var/lib/alpine-proxy-manager/backups/snell-server.conf.bak.* 2>/dev/null | wc -l | tr -d ' ')"

printf '== 更新: 已越过规则版本的更新 不检查 即使配置有问题也不触发\n'
prep u6 ''
commit_src 1.0.0
run_inst
sed -i "$BADPREF" "$(CONF)"
commit_src 1.0.1
run_inst
assert_eq "1.0.0 到 1.0.1 不触发检查 正常更新" 0 "$RC"
assert_eq "版本 1.0.1" 1.0.1 "$(ver)"
assert_not_contains "没有迁移提示" "$OUT" "不兼容"

printf '== 更新: 跳过中间版本 0.8.4 直接到 1.0.0 同样触发\n'
new_s u7
rm -rf "$ROOT"
commit_src 0.8.4
APM_ROOT=$ROOT APM_DOWNLOADER=$IDL APM_DOWNLOAD_TRIES=1 sh "$INSTALLER" >/dev/null 2>&1 </dev/null
printf 'HistPskAbcdef0123456789\n' | "$PM" snell install --port 20000 --psk-stdin >/dev/null 2>&1
sed -i "$BADPREF" "$(CONF)"
commit_src 1.0.0
run_inst
assert_eq "跳过版本同样中止并说明" 1 "$RC"
assert_contains "说明" "$OUT" "需要你在交互终端重新选择合法值"

printf '== 全新安装与没有 Snell 的机器: 不检查\n'
new_s u8
rm -rf "$ROOT"
commit_src 1.0.0
run_inst
assert_eq "全新安装成功" 0 "$RC"
new_s u9
rm -rf "$ROOT"
commit_src 0.9.7
APM_ROOT=$ROOT APM_DOWNLOADER=$IDL APM_DOWNLOAD_TRIES=1 sh "$INSTALLER" >/dev/null 2>&1 </dev/null
commit_src 1.0.0
run_inst
assert_eq "没有 Snell 时直接更新" 0 "$RC"
assert_eq "版本 1.0.0" 1.0.0 "$(ver)"
printf '== 外部部署的 Snell (不是 Manager 安装的) 不检查不修改\n'
new_s u10
rm -rf "$ROOT"
commit_src 0.9.7
APM_ROOT=$ROOT APM_DOWNLOADER=$IDL APM_DOWNLOAD_TRIES=1 sh "$INSTALLER" >/dev/null 2>&1 </dev/null
mk_snell_init "$A" external
mkdir -p "$A/etc"
printf '[snell-server]\nlisten = 0.0.0.0:20000\npsk = HistPskAbcdef0123456789\ndns-ip-preference = ipv4-first\n' > "$A/etc/snell-server.conf"
cp "$A/etc/snell-server.conf" "$T_TMP/u10.orig"
commit_src 1.0.0
run_inst
assert_eq "外部部署不阻塞更新" 0 "$RC"
assert_eq "外部配置没有被改动" "$(cksum < "$T_TMP/u10.orig")" "$(cksum < "$A/etc/snell-server.conf")"

t_done
