# shellcheck shell=sh
# 资源管理的 sing-box 适配层 只提供事实与说明 不调用公共层的启用与关闭
# 数据来源 research/SINGBOX_CORE_VERSION_STRATEGY.md 第 11 到 16 节 (cgroup 整机模拟 不含内核 socket 内存 真实机器未验证)
# 这些数据只用于 sing-box 不得套用到其他 Core

resource_adapter_singbox_present() {
    core_discover singbox
    [ "$CF_INSTALLED" = yes ] && [ "$CF_MANAGED" = yes ]
}

resource_adapter_singbox_note() { # TIER
    case $1 in
        64) printf 'sing-box 64 MiB 档: 基础功能可用 (模拟) 并发与大流量受限 真实容量待验证 不提供连接数建议 持续传输每条连接内存是空闲持有的数倍 低内存保护见 资源管理 (proxy-manager resource)' ;;
        128) printf 'sing-box 128 MiB 档: 最新稳定 Core 在模拟中可运行 余量约 20 MiB 模拟通过点不是建议连接数 尚无真实 VPS 验证' ;;
        256|512|1024) printf 'sing-box 该档位不预设连接数上限 设计方向 没有实测' ;;
    esac
}
