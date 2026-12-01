# 更新记录

## 1.0.0 开发中 (Snell 专项 未发布)

### 新增

- Snell 默认版本改为官方 v6.0.0 正式版 它与 v6.0.0rc2 的 zip 与二进制哈希相同 已有 rc2 实例不受影响 不需要重装
- 协议模式 `mode` 支持 `default` `unshaped` `unsafe-raw` 安装与修改都有明确选择 `unsafe-raw` 有风险警告
- DNS 地址族偏好 `dns-ip-preference` 五个官方取值 可在安装与修改时设置 自定义 DNS `dns` 可设置与移除 实例名称 `name`
- 配置键校验改为以官方 v6.0.0 为准 手工写入的官方合法键 `dns` `egress-interface` `ipv6` `ipv-preference` 不再使其无法管理 非法取值 未知键 别名与主键取值冲突一律拒绝 `dns` 带端口或非地址会使官方二进制崩溃 所以严格校验
- PSK 校验对齐官方 12 到 255 字节 限定可打印 ASCII 不含空白 旧的 16 到 128 位字母数字 PSK 仍然有效
- 实例查看展示 mode 与 DNS 偏好 来源区分配置文件值与官方默认值 磁盘配置在服务启动后被修改过时提示 不当作生效配置
- 导出 `snell export surge` `snell export url` 与 info 里的客户端配置 统一数据来源 Public Endpoint 优先 安装完成后自动给出 仅当 PSK 是本次生成并已显示时
- ShadowTLS v3 可选前置层 `snell shadowtls enable|disable|set|status` 独立 OpenRC 服务 JSON 配置文件传密码 事务式启用 禁用与修改 失败回滚
- TUI 安装流程逐项确认 mode DNS 偏好 实例名称 客户端连接地址 ShadowTLS 并在最终确认前显示部署配置 新增 ShadowTLS 菜单

### 更新兼容性 (历史技术债务清理)

- 更新跨过 Snell 配置规范的生效版本 (从 0.9.x 或更早升级到 1.0.0 跳过中间版本同样触发) 时 在新版接管之前检测已有 Snell 配置 合法直接通过 不合法则展示异常参数与合法选项 用户重新选择后自动备份 验证 再继续更新 取消或失败整体恢复 非交互环境安全中止
- 新增 `snell compat-check` 与 `snell compat-migrate` 以及规则注册入口 `proxy-manager compat` 更新之后仍保留修复能力
- 安装器在旧版 manager update 捕获输出时改用控制终端交互 Snell 写锁在祖先进程持有时可重入 (旧版 manager update 持锁调用新安装器)
- 实测 从真实历史 Tag v0.5.0 v0.5.1 v0.5.2 v0.6.0 v0.7.0 v0.8.0 v0.9.0 v0.9.7 直接升级到模拟的 1.0.0 与 1.0.1

### 兼容性

- 已有 Snell 实例与配置原样读取 不改写 升级 Manager 不重启 Snell
- 全新安装的配置会显式写入 `mode` 与 `dns-ip-preference` 默认值 (与官方向导生成的模板一致)
- 有 Public Endpoint 时 `snell export info` 以它为准 之前一律按需查询公网 IP

### ECN 管理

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
