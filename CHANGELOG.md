# 更新记录

## 未发布

### 新增

- ECN 管理 主菜单一级入口 `ECN 管理` 与命令 `apm ecn status|set 0|1|2|restore` 系统级功能 不依赖任何代理 Core 只改运行时 `net.ipv4.tcp_ecn` 修改前保存原值并可恢复 显示 `tcp_ecn_fallback` 用 `ss -tie` 统计已建立连接的 ECN 协商 区分 `ecn` 与 `ecnseen` 没有活动连接时显示无可检测连接

## v0.9.7

Snell 多地址监听 IPv4 IPv6 双栈完整支持

### 修复

- 监听状态只比较端口集合 配置了 `0.0.0.0:P,[::]:P` 而实际只有 IPv4 时 端口相同 被写成 地址范围的写法不同 IPv6 缺失不会被指出 现在按 地址加端口 逐项比对 明确显示 IPv6 监听缺失 或 IPv4 监听缺失 TUI 状态页与 `snell status` `snell info` 一致
- 重启 更新 配置修改后的健康检查只按端口判断 双栈配置只起来 IPv4 也算健康 现在每个配置的监听项都必须在监听 否则按失败处理 并恢复旧配置
- IPv6 地址校验过松 方括号里只有冒号或点 多个 `::` 组数不对的写法都会被接受 现在按 IPv6 字面量规则校验 非法地址明确拒绝 不写入配置

### 新增

- `snell config set port N` 只改端口 所有监听地址与顺序原样保留 不再需要手敲整串 listen 避免漏掉 IPv6
- `snell config set family ipv4|ipv6|dual` 切换监听方式 沿用当前端口 本机没有全局 IPv6 地址时拒绝 含多个端口时拒绝自动生成
- `snell install --ip-family ipv4|ipv6|dual` 明确选择监听方式 不指定时按本机环境决定 检测到可用的全局 IPv6 地址 不含内网 ULA 地址 时默认双栈 否则只监听 IPv4 只影响全新安装 明确要求 IPv6 而本机没有全局 IPv6 地址时拒绝并说明原因
- TUI 的 Snell 修改配置菜单增加 修改端口 与 切换监听方式
- 新增回归测试 `tests/test_snell_multilisten.sh` 覆盖校验 读取 显示 修改 PSK mode 其他字段 改端口 切换监听方式 重启 失败恢复 卸载后重装 IPv6 缺失 IPv4 缺失

### 兼容性

- 已有的 IPv4 单监听 IPv6 单监听 IPv4 加 IPv6 双栈配置都原样读取 不会被升级改写
- 默认监听方式只影响全新安装 已有部署 沿用保留配置的重装 Manager 升级都不会改变已有的监听配置
- 升级 Manager 不会改写 Snell 配置 不会重装或重启 Snell
- 修改 PSK mode 时 监听项与未知字段原样保留
- IPv6 监听只代表本机已监听 公网 IPv6 能否到达取决于路由 防火墙与上游网络 不在 Manager 的检测范围内
