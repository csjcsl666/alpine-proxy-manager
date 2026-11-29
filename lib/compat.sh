# shellcheck shell=sh
# 配置兼容性检查与迁移的轻量入口 (按需触发 不是迁移框架)
#
# 目的 Manager 或 Core 更新带来配置规范变化时 (字段废弃 取值规范变化 默认行为变化) 在新版接管已有实例之前
#   一 检测已有配置是否仍然合法 二 不合法时交互式让用户重新选择合法值 三 备份 验证 事务式替换 四 失败或取消时不留下部分状态
#   不是每次更新都做 只有存在适用规则时才触发 没有规则的更新零开销 沿用原有流程
#
# 规则注册 compat_rules 每行 作用轴|Core|规则编号|生效版本
#   作用轴 manager 表示按 Manager 版本判断 (Manager 更新时) core 表示按 Core 的 release 判断 (Core 更新时)
#   适用条件 源版本 小于 生效版本 并且 目标版本 大于等于 生效版本 (只比较数字部分 1.0.0-dev.3 按 1.0.0 v6.0.0rc2 按 6.0.0)
#   这样跳过中间版本直接升级也会触发 已经越过生效版本的实例不会重复触发
# 新增规则的步骤 在 compat_rules 加一行 并在 compat_run 的 case 里接入该规则的检测与迁移函数 没有实际需求不要预先加规则
#
# 约定的接口
#   检测函数 无参数 退出码 0 兼容或不适用 10 有可由用户选择修复的问题 11 含只能人工处理的问题 输出人类可读说明
#   迁移函数 交互式 退出码 0 已迁移并验证 3 用户取消 (没有改任何文件) 4 需要交互终端 11 只能人工处理 其他 失败
#   迁移成功时把 APM-COMPAT-BACKUP=备份路径 与 APM-COMPAT-CONF=配置路径 追加到 $APM_COMPAT_REPORT 文件 (设置了的话 否则输出到 stdout)
#   调用方 (安装器) 在迁移之后的任何失败里据此恢复原配置 保证 兼容性检查 迁移 与版本更新 事务一致
#
# 入口 proxy-manager compat check|migrate --axis manager|core --from 版本 --to 版本 [--core snell]

compat_rules() {
    printf 'manager|snell|snell-config-1|1.0.0\n'
}

# 只保留数字与点 去掉前导 v 与后缀 (1.0.0-dev.3 得 1.0.0 v6.0.0rc2 得 6.0.0)
compat_base() { printf '%s' "$1" | sed 's/^v//; s/[^0-9.].*//'; }

# A 小于 B (数字比较 最多三段)
compat_ver_lt() {
    awk -v a="$1" -v b="$2" 'BEGIN {
        split(a, x, "."); split(b, y, ".")
        for (i = 1; i <= 3; i++) {
            if ((x[i] + 0) < (y[i] + 0)) exit 0
            if ((x[i] + 0) > (y[i] + 0)) exit 1
        }
        exit 1 }'
}

# 输出适用的规则 每行 Core|规则编号
compat_applicable() { # AXIS FROM TO [CORE]
    local _ax _core _rule _since _f _t
    _f=$(compat_base "${2:-}")
    _t=$(compat_base "${3:-}")
    [ -n "$_f" ] || _f=0.0.0
    [ -n "$_t" ] || return 0
    compat_rules | while IFS='|' read -r _ax _core _rule _since; do
        [ "$_ax" = "$1" ] || continue
        [ -z "${4:-}" ] || [ "$_core" = "$4" ] || continue
        if compat_ver_lt "$_f" "$_since" && ! compat_ver_lt "$_t" "$_since"; then
            printf '%s|%s\n' "$_core" "$_rule"
        fi
    done
}

# 对适用的规则逐条执行检测或迁移 返回最严重的退出码 (11 大于 10 大于其他非零 大于 0)
compat_run() { # check|migrate AXIS FROM TO [CORE]
    local _mode _rules _core _rule _rc _worst _rf
    _mode=$1
    shift
    _rules=$(compat_applicable "$@")
    [ -n "$_rules" ] || return 0
    _worst=0
    # 规则列表从文件描述符 3 读取 迁移函数需要读真正的终端 标准输入不能被替换
    _rf=$(mktemp) || return 1
    printf '%s\n' "$_rules" > "$_rf"
    while IFS='|' read -r _core _rule <&3; do
        [ -n "$_rule" ] || continue
        _rc=0
        case $_rule in
            snell-config-1)
                if [ "$_mode" = check ]; then snell_compat_check; else snell_compat_migrate; fi
                _rc=$?
                ;;
            *) apm_err "未知的兼容性规则: $_rule"; _rc=1 ;;
        esac
        if [ "$_rc" != 0 ]; then
            case $_worst:$_rc in
                0:*) _worst=$_rc ;;
                11:*) ;;
                *:11) _worst=11 ;;
            esac
        fi
    done 3< "$_rf"
    rm -f -- "$_rf"
    return "$_worst"
}

# 是否有适用规则 (不做检测) 退出码 0 有 1 没有
compat_has_rules() { [ -n "$(compat_applicable "$@")" ]; }

compat_cli() {
    local _mode _axis _from _to _core
    _mode=${1:-}
    [ $# -eq 0 ] || shift
    case $_mode in check|migrate|applicable) ;; *) apm_err "用法: compat check|migrate|applicable --axis manager|core --from 版本 --to 版本 [--core snell]"; return 2 ;; esac
    _axis=manager
    _from=
    _to=
    _core=
    while [ $# -gt 0 ]; do
        case $1 in
            --axis) [ $# -ge 2 ] || return 2; _axis=$2; shift ;;
            --from) [ $# -ge 2 ] || return 2; _from=$2; shift ;;
            --to) [ $# -ge 2 ] || return 2; _to=$2; shift ;;
            --core) [ $# -ge 2 ] || return 2; _core=$2; shift ;;
            *) apm_err "未知参数: $1"; return 2 ;;
        esac
        shift
    done
    case $_axis in manager|core) ;; *) apm_err "--axis 取值无效"; return 2 ;; esac
    if [ "$_mode" = applicable ]; then compat_applicable "$_axis" "$_from" "$_to" "$_core"; return 0; fi
    compat_run "$_mode" "$_axis" "$_from" "$_to" "$_core"
}
