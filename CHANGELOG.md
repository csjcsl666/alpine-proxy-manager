# 更新记录

## v1.1.0-dev (未发布 V110-001 开发中)

- V110-002 资源管理页分为日常状态 详细诊断 帮助说明三层 新增 resource detail 与 resource help status --kv 契约不变
- V110-002 默认页移除档位策略 模拟结论 开发计划和原始守护记录 新增当前内存压力读数 不再因为没有 OOM 记录显示为正常
- V110-004 资源管理与 ECN 页面统一字段排列 当前项标记 三层入口 新增 80 列与窄终端的真实终端测试
- V110-003 ECN 页分为日常状态 详细诊断 帮助说明三层 新增 ecn detail 与 ecn help 当前模式标记 读不到与内核不支持不再混同
- V110-002 内存保护按实际生效项显示 主动连接控制在本机不可启用时直接说明原因
- V110-005-01 sing-box 管理页与状态、诊断仅显示实际 Core 版本 更新入口继续按有效内存给出推荐版本
- V110-005-02 Shadowsocks 添加与修改提供加密方式列表 支持方向键、回车、数字键及编号回退 内核无 IPv6 的提示保留在选择页

- 动态资源管理新增主动连接准入控制 引擎分观察与主动 任何自动流程只得到观察 主动必须由用户明确确认
- 控制器 lib/rlctl-daemon.sh 以 sing-box 用户运行 用 prlimit 调整 RLIMIT_NOFILE soft 只收紧加受速率限制的放宽 压力判定为高水位且仍在增长或极高水位 空载基线只在连接退光时测量
- 新增 resource status --kv 稳定契约 resource control resource release resource gc 与 TUI 资源页最小入口
- GC 辅助默认关闭 启用只写只绑定回环的调试监听 不自动重启
- resource.conf 升级为 schema 3 旧版本读取忽略新键 缺少 control_engine 一律视为观察
- 启用主动控制时同时为 sing-box 写入 GODEBUG=disablethp=1 与 GOGC=50 (/etc/conf.d/sing-box 独立标记块) 下次启动生效 不自动重启 关闭 切换模式 卸载时移除 管理员已设置的同名变量不覆盖 status --kv 新增 core_env (none applied pending unknown)
- 内存上限不超过 96 MiB 时不提供主动控制 只观察 64 MiB 沙盒实测中过载日志与正常连接拒绝不达标
- 主动控制要求 sing-box 1.14.2 或更新 更早版本在文件描述符被限制时 accept 不退避 会空转并快速写满日志 版本过低或无法识别时保持观察模式 控制器对这类进程只报告降级 degraded:core-no-backoff 不改限制 120 MiB 以下默认的 1.13.21 因此只能观察
- 容量与稳定性数据全部来自受限 cgroup 沙盒 不是支持的连接数 不保证永不内存耗尽 高吞吐时的 socket 缓冲与大批连接同时断开仍可能超出控制范围
- 未发布 未打 tag
- 技术文档提交 b772ab7 (software-dev-notes alpine-proxy-manager) 含实现与测试报告 沙盒 A1 到 A9 与 hk-yd 实机证据 部分判据未达标 见报告第 3 节与第 7 节

## v1.0.0 (2026-12-02)

1.0.0 首个 1.x 正式版 以下是相对 v0.9.7 的全部变化 所有容量与资源数据来自受限 cgroup 模拟 不是真实 VPS 不得当作支持的连接数 真实验收环境是实际有效内存约 183 MiB 的 Alpine 3.23 LXC 容器 不是 64 MiB 或 128 MiB 整机 公网客户端验收与 Surge 6 人工验证没有完成 记录为已知限制 发布后继续验证

### 概览

- Snell 升级到官方 v6.0.0 并补全配置完整性 ShadowTLS 可选前置层 导出统一 更新兼容性迁移
- sing-box 五种协议 AnyTLS Hysteria2 TUIC Shadowsocks 与 VLESS (只支持 TCP 加 REALITY 加 `xtls-rprx-vision`)
- Core 版本管理 默认官方 v1.14.6 (D176) 仍可选择 v1.13.21 与更早版本 升级 降级 更新被强杀后恢复 降级保护
- 资源管理 一级入口 三种模式 动态 (只观察与记录) 静态 (GOMEMLIMIT) 关闭
- ECN 管理 一级入口
- 多实例异常统一检测 CLI TUI doctor 报告同一组事实
- 主菜单 8 个入口 (Snell sing-box AnyTLS Gateway 状态与诊断 日志 Manager 管理 资源管理 ECN 管理) 为适配 24 行终端的提示符位置 去掉了主菜单里的分隔线

### 默认 Core 与版本选择

- 默认 sing-box release 按首次安装时的实际有效内存字节数分档 (D176 D198) 低于 120 MiB 默认 v1.13.21 达到 120 MiB 及以上默认 v1.14.6 无法确定有效内存时按低档并说明 阈值是产品分档 不是实验确定的安全容量边界 用来容纳商家十进制 MB 与系统二进制 MiB 的差异 标称 128 MB 实际约 122 MiB 的机器默认 v1.14.6 并同时首次自动开启动态资源管理 全部按字节判断 不用标称规格 不用四舍五入后的显示值
- Core 默认版本阈值 (120 MiB) 与资源管理自动启用阈值 (60 MiB 到不足 128 MiB) 是两个独立的定义 Core 版本选择与资源管理模式选择互不影响
- 所有档位都可以用 `sing-box install --release 标签` 手动选择其他兼容版本 内置了 v1.14.6 v1.13.21 v1.14.2 v1.13.14 (amd64 与 arm64 musl) 的 sha256 其他 release 仍通过发布页资产 digest 校验 都取不到就拒绝安装
- 更新行为 APM 管理器自身的更新从不更换 Core `sing-box update` 不指定版本时按当前有效内存给出推荐版本 升级需要确认 (`--yes` 或 TUI) 当前高于推荐不静默降级 相同则提示已经是当前推荐版本 `--plan` 只显示推荐 指定版本标签按指定执行 保留配置校验 兼容性检查 回滚
- 64 MiB 基础支持保留 128 MiB 优先使用最新已验证的官方 Core 容量数据是模拟 没有真实 VPS 验证的连接数或阈值不作为支持声明

### Snell

- Snell 默认版本改为官方 v6.0.0 正式版 它与 v6.0.0rc2 的 zip 与二进制哈希相同 已有 rc2 实例不受影响 不需要重装
- 协议模式 `mode` 支持 `default` `unshaped` `unsafe-raw` 安装与修改都有明确选择 `unsafe-raw` 有风险警告
- DNS 地址族偏好 `dns-ip-preference` 五个官方取值 可在安装与修改时设置 自定义 DNS `dns` 可设置与移除 实例名称 `name`
- 配置键校验改为以官方 v6.0.0 为准 手工写入的官方合法键 `dns` `egress-interface` `ipv6` `ipv-preference` 不再使其无法管理 非法取值 未知键 别名与主键取值冲突一律拒绝 `dns` 带端口或非地址会使官方二进制崩溃 所以严格校验
- PSK 校验对齐官方 12 到 255 字节 限定可打印 ASCII 不含空白 旧的 16 到 128 位字母数字 PSK 仍然有效 sing-box 实例的密码规则保持原样
- 实例查看展示 mode 与 DNS 偏好 来源区分配置文件值与官方默认值 磁盘配置在服务启动后被修改过时提示 不当作生效配置
- 导出 `snell export surge` `snell export url` 与 info 里的客户端配置 统一数据来源 Public Endpoint 优先 安装完成后自动给出 仅当 PSK 是本次生成并已显示时
- ShadowTLS v3 可选前置层 `snell shadowtls enable|disable|set|status` 独立 OpenRC 服务 JSON 配置文件传密码 事务式启用 禁用与修改 失败回滚
- TUI 安装流程逐项确认 mode DNS 偏好 实例名称 客户端连接地址 ShadowTLS 并在最终确认前显示部署配置 新增 ShadowTLS 菜单
- 更新跨过 Snell 配置规范的生效版本 (从 0.9.x 或更早升级到 1.0.0 跳过中间版本同样触发) 时 在新版接管之前检测已有 Snell 配置 合法直接通过 不合法则展示异常参数与合法选项 用户重新选择后自动备份 验证 再继续更新 取消或失败整体恢复 非交互环境安全中止 新增 `snell compat-check` 与 `snell compat-migrate` 以及规则注册入口 `proxy-manager compat`
- 安装器在旧版 manager update 捕获输出时改用控制终端交互 Snell 写锁在祖先进程持有时可重入 实测从真实历史 Tag v0.5.0 v0.5.1 v0.5.2 v0.6.0 v0.7.0 v0.8.0 v0.9.0 v0.9.7 直接升级到模拟的 1.0.0 与 1.0.1
- 已有 Snell 实例与配置原样读取 不改写 升级 Manager 不重启 Snell 全新安装的配置会显式写入 `mode` 与 `dns-ip-preference` 默认值 有 Public Endpoint 时 `snell export info` 以它为准

### sing-box 协议实例

- 新增 VLESS 实例 撤销此前对 VLESS REALITY 的不支持决定 (D56 D196) 只支持原生 TCP 加 REALITY 加 `xtls-rprx-vision` 一种组合 使用官方 sing-box 不引入其他 Core 不修改 Core 生命周期 凭据是 UUID 加 REALITY 密钥对 加 short id 私钥自动生成并只保存在服务端 导出与显示都不含私钥 可手动提供 (私钥从标准输入 必须同时给出公钥) 用官方 sing-box 在本机做真实握手核对配对 握手目标默认 `www.cloudflare.com` 只是可编辑的默认候选值 不是推荐 `set` 支持 uuid handshake-server short-id reality-key server-name `--embed-cert` 与客户端单独设置 SNI 对它不适用
- doctor 对启用的 VLESS 实例诊断握手目标 Core 监听 DNS TCP TLS 1.3 加 X25519 与 SNI 并明确协议可用性未验证 不能代替真实客户端连接验收 只给警告 不改变退出码
- `sing-box show` 展示配置里没有写但官方文档明确了默认的项 Hysteria2 不限速 认证失败返回 404 页面 不启用混淆 TUIC 认证等待 3s 心跳 10s AnyTLS 使用官方默认 padding scheme

### Core 版本管理与更新安全

- 降级保护 实例目录里有本版本不认识的实例类型时 此前重新生成配置会静默丢弃这些入站 现在所有会重新生成 `config.json` 的写操作都拒绝执行 并列出实例与类型 给出出路 升级 APM 或用 `sing-box delete` 删除这些实例 旧版 APM (v0.9.7 及以前) 没有这个保护 有 VLESS 实例时不要降级到旧版 万一发生 升级回来后 doctor 会警告 执行 `sing-box sync` 用现有实例重新生成运行配置
- 更新被强杀 (断电 SIGKILL) 后 旧二进制备份 `sing-box.old` 会遗留 现在 `sing-box update` 开始时先恢复 以元数据记录的最后一个已验证版本为准 `status` 与 `info` 发现 `.old` 时提示
- 目标版本拒绝当前配置时 逐个实例单独检查 指出具体是哪个实例 配置与二进制都不改动 目标版本低于当前版本时明确提示这是降级
- `sing-box start` `restart` `update` 前先校验已启用实例 实例文件损坏或手工造成端口冲突时明确拒绝 指出实例与原因 不改动任何文件 此前会把无效端口当作必须监听 把一次正常的更新误判为失败并回滚
- `sing-box sync` 用现有实例重新生成运行配置 走与其他修改相同的事务 不修改实例文件 已一致时不做任何改动
- `sing-box info` 与 `status` 显示版本线的上游维护状态 例如 1.13 线官方已停止更新 (最后版本 v1.13.21) 数据来自本机常量表 不联网

### 多实例异常与状态一致性

- 单一来源报告 配置无效 与 手工编辑造成的同传输层同端口冲突 `sing-box list` `sing-box status` doctor TUI 实例卡片 与更新前预检使用同一组事实 一个实例异常不影响另一个的显示 doctor 只给警告 不改变退出码 不认识的类型保持降级保护的处理

### 资源管理

资源管理是 APM 自身的系统级功能 主菜单一级入口 命令 `proxy-manager resource status | mode dynamic|fixed|off | choose | recover | protect plan|enable|disable | log` 三种模式实际具备的能力

| 模式 | 实际做什么 | 不做什么 |
|---|---|---|
| 动态 | 后台观察守护 只读 /proc 与 /sys 记录内存与 cgroup oom_kill max 事件 状态正常 警告 危险 | 不是闭环自适应 不限制连接数 不改系统参数 不杀连接 不重启 Core 不改 nftables |
| 静态 | sing-box 的 GOMEMLIMIT 写入 conf.d 带标记块 64 MiB 档 62.5 percent 128 MiB 档 70 percent 下次启动生效 实验性 只约束 Go 堆 | 不约束内核 socket 内存 不是连接数上限 不保证不 OOM 其他档位不设 |
| 关闭 | 什么也不做 选择持久 更新 卸载 purge 重装 Core 都不覆盖 | |

- 首次安装 有效内存 60 MiB 到 128 MiB (不含) 自动开启动态 128 MiB 及以上不自动开启 提供一次性选择 低于 60 MiB 不自动启用 可手动开启 需要确认风险 全部按字节比较 标称 128 MB 实际约 122 MiB 仍自动开启动态 选择持久化 完成首次选择后更新不再询问 模式切换先安全停止并恢复旧模式 再应用新模式 被中断时可恢复
- 任何 Core 安装成功后都做一次首次检测 没有适配层的 Core (目前是 Snell) 页面明确显示暂不支持 基础适配与协议无关 动态闭环支持 (nftables 准入) 不在 1.0.0 (E3 的研究结果 D197 作为后续可选特权功能)
- 系统级保护与监控分离 64 与 128 MiB 档推荐开启低内存保护 修改 TCP 缓冲 sshd 的 oom_score_adj 之前必须先展示具体变更 管理员确认后才修改 (TUI 走统一确认 命令行必须显式 `--yes`) 256 MiB 及以上默认只监控 每次变更记录修改前后参数与执行日志 原值保存在 lowmem.orig 关闭时只恢复仍等于 APM 设置值的参数 `lowmem enable --light` 轻量模式不启动常驻进程 `--plan` 只预览
- `sing-box install` 结尾与 `sing-box info` 按有效内存上限显示资源档位说明 64 MiB 档说明基础功能可用 并发连接数与大流量并发受限 128 MiB 档注明模拟实测可运行最新稳定 Core 但未经真实 VPS 验证

### ECN 管理

- 主菜单一级入口 `ECN 管理` 与命令 `apm ecn status|set 0|1|2|restore` 系统级功能 不依赖任何代理 Core 只改运行时 `net.ipv4.tcp_ecn` 修改前保存原值并可恢复 显示 `tcp_ecn_fallback` 用 `ss -tie` 检查已建立连接的实际协商

### 测试与 CI

- 新增 `tests/test_singbox_vless.sh` `test_singbox_consistency.sh` 与 VLESS 官方 Core 真实流量验收 `tests/official-singbox-vless-smoke.sh` (真实 REALITY 握手 10 MiB 双向 并发 错误凭据拒绝 探测转发 握手目标故障 配对核对) 加入 CI 官方 Core 验证 job 官方 Core 的测试版本由 v1.13.14 与 v1.14.2 改为 v1.13.21 与 v1.14.6
- 单个测试文件超时从 20 分钟放宽到 30 分钟 alpine 作业超时从 40 分钟放宽到 60 分钟 (集成后 `test_tui.sh` 实测约 22 分钟)
- 修复测试 `test_resource.sh` 遗留子进程断言 它在 bash 下永远数到 1 (命令替换的子 shell 自己被计入) 在 Alpine 上因 busybox ps 不支持 --ppid 永远数到 0 (空转) 现在直接读 /proc 并有一个真有遗留进程时必须检出的反向对照 修复一处在主线上从未真正执行的测试步骤 只读浏览的升级兼容测试不再依赖版本恰好相同才不改动数据
- shellcheck 以 CI 同版本 (Alpine 3.24 shellcheck 0.11.0) 校验 零告警

### 已知限制

- 容量与资源数据是受限 cgroup 模拟 真实 64 MiB 与 128 MiB VPS 的数据另行验收
- VLESS 分享链接使用社区通用的 REALITY 格式 没有逐个第三方客户端验证导入 sing-box 客户端 JSON 已用真实客户端验证
- VLESS 握手目标可达性只在 doctor 里诊断 不持续监控 没有 IPv6 与多用户测试
- 旧版 APM 降级会丢失 VLESS 入站 新版有检测与恢复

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
