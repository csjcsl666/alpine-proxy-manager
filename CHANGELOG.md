# 更新记录

## v1.2.0 (2026-12-22)

sing-box SOCKS5 上游健康监控

- 保留原有被动事件驱动监控 新增持续后台主动健康监控（`lib/sbhealth-active.sh`） 退出 TUI 与无业务流量时仍周期经回环 Clash API 探测
- 支持在 TUI 与 CLI（`sing-box health engine [status|passive|active]`）中自主选择被动或主动 两者严格互斥 默认保持被动 不强制迁移旧配置
- 严格遵守出口安全边界 仅对显式授权自动故障切换（`failover_on`）的 Profile 在 `unhealthy` 时触发切换并在恢复后复位 未授权 Profile 绝不回退 DIRECT
- 主动监控守护进程在 Alpine BusyBox ash 下常驻 RSS 约 1.1 MiB 5 FDs 结合 64 MiB 与 128 MiB cgroup v2 实测 保留 96 MiB 准入保护 低于门槛时启动自动安全回退被动模式
- 使用纯 POSIX URL 编码与 HTTP `200` + `"delay":[0-9]+` 校验 并在 SIGTERM/SIGINT 时回收后台 sleep 子进程与复位临时 DIRECT

内存统计与 TUI 展示

- `env_probe_memory` 单次读取 `memory.stat` 扩展字段与 `memory.swap.current` 仅在 cgroup v2 同组且 `inactive_file <= memory.current` 时计算估算工作集 缺字段或下溢留空 不改变任何既有资源控制阈值与行为
- 主菜单并列展示总占用与估算工作集（候选 C） 资源详情（候选 D）与 `apm doctor` 同步展示缓存 内核 Slab 与 cgroup Swap 修正 cgroup v1 来源标签

全 Core SOCKS5 分享链接兼容与 AnyTLS Gateway 线路管理

- 共享解析器 `tui_socks_uri_parse` 新增纯 POSIX `_tui_frag_decode` 全 Core 五处入口兼容原始与百分号编码 UTF-8 `%20` 空格 字面 `+` 与空 Fragment 保持认证 `%23`/`%2523` 单次解码 拒绝主体路径 查询 第二个 `#` 畸形编码 控制字符 方向控制符与无效 UTF-8
- AnyTLS Gateway 新增可选 `listener.<id>.name` 元数据 拒绝孤儿键与越界/控制字符 支持安装 添加 改出口与独立「修改线路名称」 仅改名不写 `config.json` 不重启服务 保持活动进程与 0600 权限
- 转发线路列表采用确认布局并在窄终端按 UTF-8 显示列宽安全截断长名称（极窄终端自动缩进续行） 保留稳定线路 ID 监听端口与完整出口地址

Snell 与 sing-box 安装及配置体验

- Snell 与 sing-box 未安装时取消冗余中间菜单 从主菜单直达安装/首次部署向导 取消返回主菜单 修复卸载后回环
- Snell 已安装菜单分离「服务端配置」与「客户端分享配置」 移除重复入口 `snell endpoint` 支持 `set-host`/`set-port`/`clear-host`/`clear-port` 独立覆盖与恢复自动 保留监听一致性检测
- sing-box 首次安装向导展示有效内存与推荐 Core 支持仅 Core 自定义版本与协议选择并复用实例添加与导出引导

动态资源管理依赖与测试框架

- 移除缺少 `prlimit` 时的硬阻断 改为在用户确认后通过 `client_dep_ensure` 自动检测并安装 `util-linux-misc` 安装失败或权限不足时安全降级回只观察模式
- 补充测试框架 `assert_ne` 辅助函数 修复 `test_tui_memory.sh` `test_anytlsgw.sh` `test_singbox_version_display.sh` `test_tui_flows.sh` `test_tui_reading.sh` `test_tui_render.sh` 等回归测试

已知限制

- 64 MiB 基础档仍为单 Core 单协议单实例基准 主动健康监控 96 MiB 准入保护基于 cgroup v2 64/128 MiB 实测保留 待后续真实长时 VPS 场景持续复核

## v1.1.0 (2026-12-08)

资源管理

- 动态资源管理新增主动连接控制 默认只观察 只有用户明确确认才启用 任何自动流程都不会替用户开启
- 主动控制按内存预算调整 sing-box 的文件描述符软限制 超出预算的新连接要等待 已建立的连接不受影响 不杀连接 不重启
- 启用条件 内存上限大于 96 MiB sing-box 1.14.2 或更新 有 prlimit 与权限 不满足时保持只观察并说明原因
- 启用时为 sing-box 写入 GODEBUG=disablethp=1 与 GOGC=50 下次启动生效 关闭 切换模式 卸载时移除 不覆盖管理员设置
- 新增 resource control resource release resource gc 与 resource status --kv 稳定状态契约 GC 辅助默认关闭
- 资源管理页分为日常状态 详细诊断 帮助说明三层 新增 resource detail 与 resource help
- 默认页显示当前内存压力与 OOM 记录的统计范围 不再因为没有 OOM 记录显示为正常 非 root 读不到设置时如实说明

ECN 管理

- ECN 页分为日常状态 详细诊断 帮助说明三层 新增 ecn detail 与 ecn help 标记当前模式
- 读不到取值与内核不支持分开显示 切换前原值为 3 到 5 时可以原样恢复

sing-box

- 管理页与状态 诊断只显示实际安装的 Core 版本
- Shadowsocks 添加与修改使用加密方式列表 支持方向键 数字键 回车 Esc 受限终端回退编号输入

兼容性

- resource.conf 为 schema 3 旧版本忽略新键 缺少 control_engine 一律视为只观察
- resource status 与 ecn status 的中文输出格式改变 脚本应使用 resource status --kv
- 降级到 1.0.0 前先执行 apm resource control observe 与 apm resource gc disable
- 从 1.0.0 升级不重启 Snell 与 sing-box 不改写已有实例

已知限制

- 容量与稳定性数据来自受限 cgroup 沙盒 不是支持的连接数 不保证不发生内存耗尽
- 主动控制没有在真实服务器上长时间运行验证
- 64 MiB 及 96 MiB 以下档位只提供观察
- 宿主机上读不到整体内存事件时 终止记录只覆盖页面标明的资源组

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
