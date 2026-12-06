# shellcheck shell=sh
# 把产品生成的控制器服务脚本与 conf.d 渲染到指定根目录 (集成测试用 不启动服务)
# 用法 rlctl-render.sh ROOT [GC] [DBGPORT] [SERVICE_USER]
#   ROOT 目标根目录 (沙盒 rootfs 或真实机的 / 对应的测试前缀)
#   SERVICE_USER 覆盖 command_user 仅用于没有 sing-box 用户的测试环境 默认 sing-box:sing-box
set -u
T_ROOT=$(cd "$(dirname "$0")/../.." && pwd)
APM_HOME=$T_ROOT
export APM_HOME
ROOT=$1
GC=${2:-off}
PORT=${3:-}
SUSER=${4:-}
APM_SYSROOT=$ROOT
export APM_SYSROOT
for _m in common environment state core model policy txn report client snell singbox sbhealth lowmem resource resource_singbox; do
    # shellcheck source=/dev/null
    . "$T_ROOT/lib/$_m.sh"
done
_rsb_rl_write_init || exit 1
_rsb_rl_write_confd "$GC" "$PORT" || exit 1
if [ -n "$SUSER" ]; then
    sed -i "s|^command_user=.*|command_user=\"$SUSER\"|" "$(env_path "$RSB_RL_INIT")"
fi
mkdir -p "$(env_path "$(dirname "$RSB_RL_DAEMON")")"
cp "$T_ROOT/lib/rlctl-daemon.sh" "$(env_path "$RSB_RL_DAEMON")"
chmod 755 "$(env_path "$RSB_RL_DAEMON")"
printf 'rendered init=%s confd=%s daemon=%s\n' "$RSB_RL_INIT" "$RSB_RL_CONFD" "$RSB_RL_DAEMON"
