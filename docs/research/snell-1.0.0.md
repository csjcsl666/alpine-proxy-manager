# Alpine Proxy Manager 1.0.0 Snell 专项技术调研

调研日期 2026-11-29
基线 公开仓库 main 5c9d7c0 (v0.9.7 发行提交 20bf991 之后的 README 提交)
范围 只含 Snell 及其相关组件 (ShadowTLS 与客户端导出) 不含 sing-box AnyTLS Gateway 与其他协议
性质 只调查与方案设计 没有修改任何业务源码 安装脚本 配置文件与运行逻辑 本文是唯一新增文件

证据标记

- S 当前源码 (文件与行号取自 5c9d7c0)
- D 项目开发文档 (私有仓库 software-dev-notes/alpine-proxy-manager 下的路径 提交 c0dc1aa)
- O 官方资料 (Surge 知识库与手册 ShadowTLS 官方仓库 客户端官方文档)
- R 参考项目 jinqians/snell (提交 378ac44 2026-11-06)
- V 本次调研亲自核验 (只做了下载 哈希 readelf 与 strings 静态分析 没有运行任何下载的二进制 见 1.2)
- 待验证 没有足够证据 不得当作已支持或不支持


---

## 修订记录 2026-11-29 开发阶段 (以本节为准 正文保留调研时的原始结论)

维护者在调研之后确定了 1.0.0 的 Snell 范围 并允许在隔离沙盒运行官方二进制 以下结论已被修订或验证 正文与本节冲突时以本节为准 开发过程与测试见 research/SNELL_1_0_0_DEVELOPMENT.md 官方行为实测见 research/SNELL_OFFICIAL_BEHAVIOR_V600.md

| 编号 | 调研时的结论 | 修订后的结论 | 依据 |
|---|---|---|---|
| R1 | snell:// 没有稳定的通用 URI 不建议实现 (正文 12.2 与 14) | 必须实现 Surge 6 (iOS 6.0.0 Mac 6.12.0 起) 的分享链接导入明确支持 snell:// 官方手册只记录导入为 Snell 且缺省 version 为 4 Potatso 文档记录基础格式 snell://psk@host:port?version=N#name 本项目只生成基础格式 并总是显式写 version mode 与 ShadowTLS 的链接参数没有官方记录 保守拒绝生成 等维护者在真实 Surge 6 导入测试后再决定 样例见 research/SNELL_URI_COMPAT.md | Surge 手册 policies/overview 与 Potatso 文档 |
| R2 | ShadowTLS 密码只能通过命令行传递 会暴露在进程列表 (正文 11.8) | 不成立 shadow-tls v0.2.25 的 config -c JSON 配置文件可用 实测进程命令行与环境变量里没有密码 JSON 结构 tls_addr 是对象 不是字符串 已用官方二进制实测启动 | 沙盒实测 |
| R3 | 范围按优先级表 (正文 14) | 以维护者确定的范围为准 做 v6.0.0 mode DNS 偏好 官方合法键 PSK 安装 查看 修改 Surge 单行 snell:// ShadowTLS 自定义 DNS 不做 Mihomo YAML sing-box JSON 其他客户端格式 v4 v5 多版本 egress-interface 交互 | 维护者决定 |
| R4 | 官方 PSK 12 到 255 字节 (正文 10.2) | 实测 11 字节被拒 12 字节接受 255 接受 256 字节也被接受 官方帮助文本写 255 APM 仍按 255 限制 可打印 ASCII 含 + / = # % & * 等启动正常 含空格的写法行为不明 APM 不接受空白 | 沙盒实测 |
| R5 | dns-ip-preference 取值未验证 非法值行为待验证 (正文 6 C2 18.3) | 五个取值全部接受 非法值静默回落 default 只在日志里报错 进程照常运行 别名 ipv-preference 生效 与 dns-ip-preference 同时出现时后者生效 ipv6 false 映射 ipv4-only true 映射 default ipv6 取其他值被当作 ipv4-only | 沙盒实测 |
| R6 | 官方二进制对配置的容错未知 (正文 18.3) | 非法 mode 启动失败 退出码 1 非法 listen 静默回落 0.0.0.0:7177 dns 带端口或非地址导致段错误 (退出码 139) 未知键 重复键静默忽略 egress-interface 不存在的网卡也能启动 listen 端口 0 与 70000 回落 7177 PSK 11 字节启动失败 | 沙盒实测 所以 APM 必须严格校验 |
| R7 | v4.1.1 v5.0.1 在 Alpine 运行待验证 (正文 10.3 18.3) | 本轮不做 (维护者决定 作为后续储备) 仍待验证 | |
| R8 | 没有可用的 Snell v6 客户端 (历史文档) | sing-box 1.14.2 的 snell 出站可作为 v6 客户端 本轮用它对 default unshaped unsafe-raw 三个 mode 做了真实流量验证 客户端 mode 与服务端不一致时失败 | 沙盒实测 |
| R9 | sing-box 的 shadowtls 出站可与 snell 组合 (正文 12.1 未验证) | 按 detour 写法组合 ShadowTLS 握手认证成功 但数据没有回应 超时 原因未查明 属于客户端侧写法问题 服务端用官方 shadow-tls 客户端加 sing-box snell 客户端的链路真实流量通过 所以 sing-box 与 ShadowTLS 的组合写法仍待验证 不影响 APM | 沙盒实测 |
| R10 | ShadowTLS 的内存开销未测 (正文 11.10) | 已实测 见 research/SNELL_SHADOWTLS_DESIGN.md 空闲约 5.8 MB 常驻 单进程 负载下基本不变 | 沙盒实测 |
| R11 | 前置层依赖 snell 的联动行为待验证 (正文 11.4) | 真实 OpenRC 实测 停止 snell 会停止 snell-shadowtls 重启 snell 会带动 snell-shadowtls 重启 单独 start snell 不会拉起 snell-shadowtls (所以 APM 的 start restart update 路径显式确认前置层在运行) 两个服务各自崩溃 (SIGABRT) 后 supervise-daemon 都能拉起 | 沙盒实测 |
| R12 | 一键安装静默失败 T1 在 1.0.0 前修复 (正文 5) | 与 Snell 范围无关 本轮没有处理 仍是遗留项 | |

正文第 14 节的功能优先级表只作调研时的记录 实际范围见 R3 正文第 17 节的路线图被 research/SNELL_1_0_0_DEVELOPMENT.md 取代

---

---

## 0 结论摘要

1. 当前 Snell 功能缺失大多不是遗漏 而是历史上主动收窄 mode 只接受 default 配置键白名单只有 4 个 只支持 v6 都有明确的证据依据 (D DECISIONS D33 与 SNELL-MANAGED) 当时官方资料不全 现在证据变了 应当有选择地放开
2. 本次用官方 v6.0.0 二进制的静态分析 (V) 补齐了此前文档标为 未调查 的内容 官方配置键共 8 个 (listen psk mode dns dns-ip-preference ipv-preference ipv6 egress-interface) mode 有 3 个取值 dns-ip-preference 有 5 个取值 PSK 长度是 12 到 255 字节 而当前校验器是 16 到 128 位且字符集更窄
3. 官方 v6.0.0 正式版已存在 它的 zip 与 v6.0.0rc2 的 zip 哈希完全一致 解出的二进制也完全一致 (V) 所以默认版本从 rc2 改为 v6.0.0 不改变任何二进制 风险接近零 这是 1.0.0 最划算的一项
4. 客户端条件已变 此前文档写 没有可用的 Snell v6 开源客户端 (D research/SNELL_SOCKS5_FEASIBILITY.md) 现在 Mihomo v1.19.34 (2026-11-11) 起支持 Snell v6 与 mode 并支持 ShadowTLS (V 对比 v1.19.32 v1.19.33 v1.19.34 三个 tag 的 snell.go) sing-box 1.14.0 起有 Snell 出站 (O) 因此 Snell 的 sing-box JSON 导出与 Mihomo YAML 导出可以做 当前 snell export 对 sing-box 的拒绝文案 (lib/client.sh:1077) 已经过时
5. ShadowTLS 推荐作为 Snell Core 的可选前置层 独立 OpenRC 服务 独立模块 独立配置文件 不作为第四个 Core 也不并入 Snell 进程树 理由见 11
6. 参考项目 jinqians/snell 的 ShadowTLS 只有 systemd 实现 没有 OpenRC 没有校验和 (V) 不能照搬 可借鉴的是参数集合与客户端配置写法
7. 现有架构能承接大部分新功能 不需要重构 需要局部调整的有三处 配置校验器 (白名单与取值校验) 导出器 (多客户端渲染) 监听模型 (ShadowTLS 启用后 Snell 后端改为回环 与 D162 的双栈策略交互) 见 15
8. 有三个已发现的现存缺陷应在 1.0.0 一并处理 见 5 与 6 手工加入官方合法键 (dns egress-interface ipv6) 会使 snell export 与 config set 全部拒绝 PSK 校验比官方窄 snell export sing-box 文案过时
9. 调研的限制 没有运行下载的二进制 因此 ShadowTLS 的内存与 CPU 开销 v4 v5 静态二进制在 Alpine 上的直接运行 tfo 的服务端行为 都标为待验证 并在 18 给出沙盒验证计划

---

## 1 调研方法与限制

### 1.1 做了什么

- 通读源码 lib/snell.sh (1181 行) lib/snellnet.sh lib/snellnet-run.sh 中与 Snell 生命周期相关部分 lib/client.sh 的 Snell 导出 (947 到 1100 行) lib/tui.sh 的 Snell 菜单 (1935 到 2311 行) lib/core.sh 的 Snell 发现 (702 起) CI 工作流 与 tests 目录清单
- 阅读历史文档 见 2
- 克隆 jinqians/snell 与它的 Wiki 阅读 src/lib/release.sh src/snell-alpine.sh src/shadowtls.sh src/multi-user.sh 与协议介绍页 并核对 118 个提交的时间线
- 阅读官方资料 Surge 知识库 Snell 页 (含 llms-full 与 .md 版本) Surge 手册 Snell 页与 TLS 和 Shadow TLS 页 Surge 博客 Snell v6 文章 ShadowTLS 仓库 README 协议文档 Wiki 与 Release 元数据 Mihomo 文档与源码 sing-box 文档 Stash 文档
- 下载官方 snell-server v4.1.1 v5.0.1 v6.0.0 v6.0.0rc2 的 amd64 包 与 shadow-tls v0.2.25 的 x86_64 与 aarch64 musl 二进制 只做 sha256 readelf strings 静态分析

### 1.2 没有做什么

- 没有运行任何下载的二进制 尝试用 unshare 隔离运行官方 snell-server 的 --help 时 被本机的自动权限分类器拒绝 本次不绕过 因此所有 官方行为 都来自 官方文档 与 二进制字符串 而不是运行输出 字符串能证明键名 取值集合与帮助文本 不能证明运行时行为
- 没有连接任何服务器 没有修改任何已有文件
- 历史文档的阅读深度见 2.2 没有逐字阅读全部 210 个文件

### 1.3 冲突处理规则

文档与源码冲突时 以源码和可复现验证为准 并记录在 6

---

## 2 历史开发文档阅读与总结

### 2.1 仓库状态

- 文档仓库 software-dev-notes 的 alpine-proxy-manager 目录 本机克隆与远程 origin/main 一致 (HEAD c0dc1aa 2026-11-27) 可访问 目录共 210 个文件 约 2.0 MB 其中文本文档约 0.9 MB 其余是实验脚本与 CI 证据日志
- 该目录有 90 个提交 最早 2026-10-05 (20e34f3) 最近 2026-11-27 (c0dc1aa) 与公开仓库的开发节奏逐版本对应

### 2.2 阅读覆盖 (如实记录)

| 类别 | 文件 | 阅读方式 |
|---|---|---|
| 入口与规则 | AGENTS.md ROADMAP.md RESEARCH.md | 全文 |
| 架构 | ARCHITECTURE.md | 全文 |
| 决策 | DECISIONS.md (D1 到 D162) | 目录全览 加 D1 到 D14 D27 D32 到 D40 D81 到 D97 D99 到 D101 D141 到 D150 D162 全文 其余按标题与 Snell 相关性取舍 |
| 交接 | HANDOFF.md V097_DEVELOPMENT_HANDOFF.md | HANDOFF 的已完成 已知问题 未完成 下一步 提交记录各节 V097 全文 |
| 其他交接 V090 到 V096 | 各文件 | 只读首段范围说明 未逐节读 内容是 TUI 低内存保护 测试基础设施 监听检测 与 Snell 协议能力无关 |
| Snell 专项 | research/SNELL-AS-IS.md SNELL-MANAGED.md SNELL_SOCKS5_FEASIBILITY.md SNELL_GATEWAY_COMPARISON.md SNELL_NET_IMPLEMENTATION.md INCIDENT_SNELL_IPV6_LISTEN_20261115.md ACCEPT_0.9.7_SNELL_DUALSTACK.md HK-IXP2-SNELL.md | FEASIBILITY GATEWAY_COMPARISON NET_IMPLEMENTATION 全文 SNELL-MANAGED 与 AS-IS 与 HK-IXP2-SNELL 按关键词与关键节 INCIDENT 读到事实与结论部分 ACCEPT 读到方法与结论 |
| 客户端导出 | research/CLIENT-EXPORT.md V084_CLIENT_QR_SNI.md | 只读 Snell 相关段 V084 是 sing-box TLS 服务名 与 Snell 无关 |
| 事故 | HK-Hytron2 四份 JP-HOME TW-HOME 测试 CPU 负载 raw GitHub 503 | 读结论摘要与根因 (Snell 内存与 OOM 的因果链) 未逐段读时间线 |
| 发行记录 | RELEASE_0.5.0_AUDIT 与 RELEASE_0.6.1 到 0.9.7 | RELEASE_0.9.4 读 Snell 部分 其余只读标题与首段 |
| sing-box AnyTLS Gateway TUI 稳定性 健康监控 故障切换 SOCKS | 约 40 个文件 | 只读标题与首段 按任务范围不展开 |
| 实验脚本与 CI 证据日志 | tools evidence-snell-ci 与各 REPORT 的 src scripts | 未读 只确认存在与用途 |

结论 Snell 相关的决策 事实与约束已覆盖 没有覆盖的部分与 Snell 协议能力没有直接关系 如需要可以补读 不影响本文的结论 但本文不声称完整阅读了全部文件

### 2.3 项目时间线 (与 Snell 相关的节点)

| 日期 | 提交或版本 | 事件 | 来源 |
|---|---|---|---|
| 2026-10-05 | 20e34f3 | 文档体系建立 | D git log |
| 2026-10-05 | 1dc9679 | Snell AS-IS 调查 通读 Snell-Alpine 并只读调查真机 | D SNELL-AS-IS.md |
| 2026-10-05 | 70e2175 | Core Discovery v1 与 Snell 只读 Adapter | D DECISIONS D27 到 D31 |
| 2026-10-05 | 3c811b1 | Snell Managed Core 完整生命周期 install start stop restart config update uninstall | D SNELL-MANAGED.md D33 到 D40 |
| 2026-10-07 | v0.5.0 | 范围冻结 Snell 与 sing-box 两个 Core | D D85 |
| 2026-10-08 | v0.5.2 | Snell 客户端信息简化 公网 IP 按需查询 | D D91 |
| 2026-10-09 | v0.6.0 | TUI 重组 Snell SOCKS5 出口先判不实现 (D95) | D D93 到 D95 |
| 2026-10-09 | v0.6.1 | 改判 graftcp 方案 实现 SOCKS5 出口与目标访问限制 | D D97 D99 到 D101 |
| 2026-10-22 | v0.9.0 | 低内存保护 针对 Snell 的 OOM 与 socket 缓冲 | D V090_LOWMEM_PROTECTION D148 到 D150 |
| 2026-10-31 | v0.9.4 | 修复 Snell UDP 转发临时端口被误报为监听 | D RELEASE_0.9.4.md |
| 2026-11-04 | v0.9.6 | 受限权限环境下监听检测降级 config-port | D D161 |
| 2026-11-15 | v0.9.7 | Snell IPv4 IPv6 双栈监听 默认策略 地址级比对 | D D162 V097_DEVELOPMENT_HANDOFF.md |
| 2026-11-27 | c0dc1aa | 最近一次文档归档 防假死 与 Socket TCP 优化研究 结论均为不开发 | D research/proxy-stall-recovery-2026-11-27 research/socket-tcp-optimization-2026-11-27 |

---

## 3 项目架构演进及关键技术决策

### 3.1 定位与硬约束 (始终有效)

- 只支持 Alpine Linux 加 OpenRC 加 musl 加 BusyBox 不为其他发行版加逻辑 不默认依赖 systemd (D D1)
- 安装阶段峰值内存目标 64 MiB (D D2) 128 MB 容器是真实运行环境 (D HK-Hytron2 事故)
- Snell 与 sing-box 是两个独立 Core 可只装其一 (D D3)
- 存储格式是逐行 key=value 不 source 不引入 YAML 或 JSON 解析器 (D D10) POSIX sh 不重写为编译型 (D D12 待评估 但 D85 之后没有再启动)
- 发现不等于接管 外部部署只读 不实现 adopt 与 migrate (D D27 D28 S lib/snell.sh:1175)
- 所有写操作走 事务 候选文件 校验 备份 原子替换 重启并验证 失败回滚 (D ARCHITECTURE 配置生成与事务 S lib/txn.sh)
- 持锁期间忽略 HUP INT TERM (D D86)
- 凭据只在 0600 或 0640 文件 命令行不接受 PSK 明文 只接受 --stdin 与 --generate (D D32)
- 二进制属主 root (D D87)
- 日常操作零确认 破坏性操作一次确认 (D D141)
- 用户明确终止 稳定性探针 外部可达性 监控 (D D84 补充) 不做防假死模块 (D 2026-11-27 研究)
- Release 用带注释的未签名 tag 签名不是待办 (D D90 AGENTS.md)
- 开发文档不使用句号与表情 提交信息中文 (D AGENTS.md)

### 3.2 Snell 相关架构的演进

1. v0.1 只读 Adapter 发现事实 CF_* 变量 OpenRC 状态优先 不看 /proc/*/comm (gcompat 下 comm 是加载器名) (D D30 S lib/core.sh)
2. v0.1 Managed Core 元数据 cores/snell.meta 最后写入 之前失败整体回滚 PSK 不进元数据 (D D31 D32 S lib/snell.sh:426)
3. v0.5.2 客户端信息不再依赖 Public Endpoint 公网 IP 按需查询 (D D91 S lib/client.sh:1041)
4. v0.6.1 Snell 网络功能 SOCKS5 出口与目标访问限制 互斥 可选 关闭时零辅助进程 用 graftcp ptrace 接管 Snell 进程树 (D D97 D99 到 D101 S lib/snellnet.sh)
5. v0.9.0 低内存保护 TCP 缓冲 sshd OOM 优先级 取证 (D D148 D149 S lib/lowmem.sh)
6. v0.9.7 多监听地址 IPv4 与 IPv6 双栈为新装默认 地址级监听比对 (D D162 S lib/snell.sh:208 299 315)

形态总结 Snell 在 APM 中是 单实例 Core 一个二进制 一份配置 一个 OpenRC 服务 一份元数据 一个客户端 endpoint 文件 (D CLIENT-EXPORT.md 第 15 行 S lib/snell.sh:30 到 35) 这与 sing-box 的多实例模型不同 本文所有方案都以此为前提 不引入 Snell 多实例

### 3.3 已确定且与本次直接相关的决策

| 决策 | 内容 | 对 1.0.0 的含义 |
|---|---|---|
| D33 | 布局固定 release 标签用官方下载地址写法 v6.0.0rc2 接受 v6.0.0-rc2 并规范化 | 默认标签可改为 v6.0.0 标签规范化逻辑不用动 |
| D32 | PSK 只显示一次 之后只显示已配置 | 新增导出 (Mihomo YAML sing-box JSON) 含 PSK 必须走 secret 显式路径 |
| D36 | 配置备份含旧 PSK 0700 目录 0600 文件 只保留 2 份 | 备份与恢复功能设计要沿用 |
| D74 D75 D116 | Public Endpoint 与监听地址分离 NAT 下客户端地址不等于监听地址 | ShadowTLS 的对外端口同样要区分 监听端口与对外端口 |
| D78 | 只实现有依据的分享 URL | Snell 没有稳定 URI 结论维持 见 12 |
| D95 到 D101 | Snell 网络功能用 graftcp 与 tinyproxy 不改官方二进制 | ShadowTLS 不得与它抢 ptrace 与进程树 见 11.6 |
| D141 | 日常操作零确认 | 新增修改项直接执行 只有 unsafe-raw 这类明显危险的选择保留一次确认 见 13 |
| D157 与 AGENTS | 测试不得制造空转负载 测试进程要登记与回收 | ShadowTLS 的内存与压力验证只能用 tests/tools/cpuload.sh 与登记机制 |
| D162 | 新装默认双栈 IPv6 可用判定排除 ULA | ShadowTLS 启用后要重新定义哪个进程监听哪个地址 见 11.5 |

---

## 4 历史问题与解决方案清单 (Snell 相关)

| 问题 | 根因 | 解决 | 来源 |
|---|---|---|---|
| gcompat 下运行中的 Snell 被报告为未运行 | 进程 comm 是 ld-musl 加载器名 | 状态以 OpenRC 为准 进程按 argv 精确匹配 | D D30 D37 |
| stop 误报失败 | 版本查询的 timeout 瞬时进程与 sh -c 文本里的路径子串被当作服务进程 | 排除 timeout 与 supervise-daemon argv 元素精确相等 | D HK-IXP2-SNELL.md D37 |
| 卸载后误导性警告 | Alpine 的 deluser 会顺带删同名空用户组 | 先确认再删 | D HK-IXP2-SNELL.md |
| 官方 rc2 与正式版 -v 输出相同 | 二进制只自报 v6.0.0 | 元数据 exact_release 记录安装标签 | D SNELL-AS-IS.md D33 S lib/snell.sh:426 |
| IPv6 客户端连不上 状态页还显示一致 | 安装固定 IPv4 状态比对只比端口集合 | 地址级比对 默认双栈 family 与 port 配置键 | D INCIDENT_SNELL_IPV6_LISTEN_20261115.md D162 |
| 状态页把 UDP 转发临时端口当监听 | Snell 转发 UDP 时临时开未连接 udp6 socket | 端口不在配置里的 UDP 归为转发临时端口 | D RELEASE_0.9.4.md |
| 受限容器读不到进程 fd 导致监听误报 | root 无 CAP_SYS_PTRACE | 降级为按配置端口匹配 并如实标注证据强度 | D D161 |
| 128 MB 容器内 Snell 与 sshd 被 OOM 连续杀死 | 宿主给了 1 MB 起步的 TCP 缓冲 cgroup v2 计入 socket 内存 慢客户端积压 | 低内存保护 默认关闭 不承诺 | D INCIDENT_HK_HYTRON2_20261021_ROOT_CAUSE.md D148 到 D150 |
| 官方 Snell 无 SOCKS5 出口 | 协议与配置键里没有 | graftcp ptrace 加 unbound 或 tinyproxy 不改二进制 | D D97 D99 D100 |
| Snell 网络端到端 CI 持续失败 | 宿主 AppArmor 的 tinyproxy 配置按路径附着到容器内同路径二进制 | 只修 CI 不改业务代码 | D D147 evidence-snell-ci |
| 一键安装在 raw 返回错误时静默退出码 0 | sh -c 执行空命令 | 未修复 | D INCIDENT_INSTALL_RAW_GITHUB_503_20261115.md |

---

## 5 当前技术债务及遗留问题

| 编号 | 内容 | 位置 | 与 Snell 1.0.0 的关系 |
|---|---|---|---|
| T1 | 一键安装命令在 raw 返回错误时静默失败 | install.sh 与 README | 影响所有新用户 1.0.0 前应单独修复 与 Snell 功能无关 |
| T2 | DNS 不能通过 APM 修改 dns-ip-preference 取值没有校验 | lib/snell.sh:249 | 本次必须解决 见 14 |
| T3 | 配置键白名单过窄 官方合法键 dns ipv6 ipv-preference egress-interface 会被判为未确认 | lib/snell.sh:249 | 手工加入这些键后 export 与 config set 全部拒绝 (见 8.3) |
| T4 | PSK 校验是 16 到 128 位 字符集 A-Za-z0-9_- 官方是 12 到 255 字节 | lib/snell.sh:226 | 严格窄于官方 不是缺陷但限制了自定义 |
| T5 | mode 只接受 default | lib/snell.sh:26 | 官方有 unshaped 与 unsafe-raw |
| T6 | 没有 latest release 发现 默认版本写死 v6.0.0rc2 | lib/snell.sh:20 | 官方已发 v6.0.0 |
| T7 | Snell 的 aarch64 与 i386 没有任何真机验证 graftcp 只有 x86_64 | D HANDOFF 已知限制 D SNELL_NET_IMPLEMENTATION | 官方 v6 提供 amd64 aarch64 i386 |
| T8 | 日志轮转未实现 error.log 含目标域名 | D D39 | 无变化 仍可不做 |
| T9 | 无 adopt 与 migrate 外部部署只读 | lib/snell.sh:1175 | 保持 不属于本次 |
| T10 | 配置备份没有用户可见的恢复入口 备份保留 2 份 | lib/snell.sh:946 | 需求 4.5 要求配置备份与恢复 |
| T11 | TUI 安装流程只问端口与 PSK 不问监听方式 | lib/tui.sh:2044 | 见 13 |
| T12 | Snell 导出只有 info show secret 没有任何客户端配置格式 | lib/client.sh:1041 | 见 12 |
| T13 | HANDOFF.md 与 ARCHITECTURE.md 部分章节过时 | 见 6 | 文档债 |
| T14 | 测试接缝存在于生产脚本 | D D24 | 无变化 |
| T15 | 默认双栈但 IPv6 绑定失败时回滚没有在真实内核验证 | D V097 第 7 节 | 与 ShadowTLS 双栈监听相关 |
| T16 | 2001:db8 文档保留前缀会被判为全局 IPv6 | lib/snell.sh:299 | 实机不出现 不处理 |

---

## 6 历史文档与当前源码一致性检查

结论按 文档说法 源码事实 处理 三列给出 冲突以源码为准

| 编号 | 文档说法 | 源码或验证事实 | 判断与处理 |
|---|---|---|---|
| C1 | SNELL-MANAGED.md 记 2026-10-05 探测 v6.0.0 不存在 只有 rc2 | 今天 v6.0.0 的 amd64 aarch64 i386 包都存在 (V HTTP 200) zip sha256 8a9c4463ca87cfa5eaa37c6af0d37ab93ea275aa12391985bb2a375ca3abd7f2 与 rc2 完全相同 解出二进制 sha256 27d8bead8dd7a33f2207b58c7bb6b4c274f67f537b621dcbee7112ffd22e23e6 也相同 | 文档在当时正确 现已过时 默认标签改 v6.0.0 无二进制变化 |
| C2 | V097 handoff 3.3 写 dns-ip-preference 现有证据只有 default 其他取值未验证 | 官方二进制字符串与 Surge 手册与博客一致给出 5 个取值 default prefer-ipv4 prefer-ipv6 ipv4-only ipv6-only (V O) | 证据已补齐 可以实现修改 |
| C3 | SNELL-AS-IS.md 写 官方完整配置键集合 本轮没有调查 | SNELL_SOCKS5_FEASIBILITY.md 已列出 --help 的 8 个键 本次又用 strings 复核一致并补出每个键的帮助文本 (V) | 文档之间有时间差 以后者为准 |
| C4 | SNELL_SOCKS5_FEASIBILITY 与 D97 写 当前没有可用的 Snell v6 客户端 mihomo 1.19.32 最高 v5 | 1.19.32 与 1.19.33 无 v6 1.19.34 有 (V) 同一份 SNELL_GATEWAY_COMPARISON 已改用 sing-box 1.14.2 作为 v6 客户端 | 前提已变化 属于文档演进 不是错误 允许重新评估客户端导出 |
| C5 | CLIENT-EXPORT.md 与 lib/client.sh:1077 写 Snell 没有 sing-box 出站 | sing-box 1.14.0 起有 snell 出站 支持 version 4 与 6 mode psk userkey network reuse (O sing-box 文档) 项目自己的 e2e 测试就用它 (D SNELL_GATEWAY_COMPARISON) | 源码文案过时 1.0.0 应修正 |
| C6 | ARCHITECTURE.md OpenRC 一节写 未实现 目前只检测 | lib/snell.sh:454 起已生成并管理 OpenRC 脚本 lib/singbox.sh 与 lib/anytlsgw.sh 同理 | 文档过时 |
| C7 | ARCHITECTURE.md 在 Relay Access Policy 与 SOCKS Profile 处写 Snell Adapter 未实现 | 0.6.1 起 Snell 有目标访问限制与 SOCKS5 出口 但实现是另一套机制 (snellnet) 不是同一个 Adapter | 措辞需要更新 说明 Snell 走 snellnet |
| C8 | HANDOFF.md 第 17 行写 当前最新正式版 v0.5.2 下一步优先 仍是 Snell 写操作设计 | 实际是 v0.9.7 Snell 写操作早已完成 同文件文末提交记录写到 v0.9.7 | 文档自相矛盾 以 V097_DEVELOPMENT_HANDOFF.md 与 VERSION 为准 |
| C9 | D95 决定 Snell 不实现 SOCKS5 出口 | D97 修订 D99 实现 lib/snellnet.sh 存在 README 有说明 | 属于已记录的修订链 不是冲突 |
| C10 | README 写 Snell 默认 v6.0.0rc2 官方二进制自报 v6.0.0 | 与源码一致 | 一致 |
| C11 | D162 写 v6only 是推断 | 无新证据 | 保持 待验证 |
| C12 | 文档 SNELL_SOCKS5_FEASIBILITY 写 v4.1.1 与 v5.0.1 在 Alpine 无法执行 报 Not a valid dynamic program | readelf 显示这两个二进制没有 INTERP 与 DYNAMIC 段 即静态链接 (V) 静态可执行文件通常不需要 gcompat 而 APM 的 OpenRC 脚本统一 export LD_PRELOAD (lib/snell.sh:484) 报错可能来自 LD_PRELOAD 的存在而不是二进制本身 | 待验证 需在沙盒不设 LD_PRELOAD 直接运行 见 18 |

---

## 7 1.0.0 需要继承的技术约束

1. 单实例 Core 模型不变 不做 Snell 多实例 多用户 多版本共存
2. 元数据 schema=1 保持兼容 新增状态放独立文件 (仿 snell-egress.conf 与 snell-endpoint.conf) 不改 snell.meta 的已有键 老元数据必须继续可读
3. 配置事务 候选 校验 备份 原子替换 重启并验证 失败恢复 不得绕开 所有新修改项只增加键与校验 不新增写入路径
4. 健康检查的定义 运行中 有服务进程 配置里每个监听项在监听 (D162 地址级) 新增 ShadowTLS 后 健康应包含前置层 但不得让 Snell 自己的健康判断依赖 ShadowTLS
5. 不得放宽 [::] 覆盖 0.0.0.0 的规则 (D V097 第 3.4 与第 9 节)
6. 凭据规则 PSK 与 ShadowTLS 密码都不进命令行 不进元数据 不进日志 自动生成只显示一次 文档与测试只用虚构凭据
7. 外部部署只读 不接管 jinqians 或 Snell-Alpine 安装的实例不做迁移
8. 不引入常驻守护进程 不引入重型运行环境 新增组件必须按需安装 关闭时零进程零内存 (D D99 的验收标准)
9. 第三方二进制必须固定版本与 SHA256 来源于本项目 Release 或官方 digest (仿 graftcp D99 D101 与 sing-box D42)
10. 默认行为变化只影响全新安装 升级 Manager 不改写 Snell 配置 不重启 Snell (D D162 的原则)
11. TUI 与 CLI 共用业务入口 TUI 不复制业务规则 (D D81)
12. 测试规则 不制造空转负载 登记并回收进程 全量测试期间不并行 CI 触发前告知用户 (AGENTS.md D157)
13. 文档与提交规范 无句号 无表情 提交信息中文 类型加冒号
14. 真机边界 只有指定测试机可写 凭据不进会话 (AGENTS.md)

---

## 8 当前实现审查

### 8.1 功能清单

状态 已实现 部分实现 未实现 设计缺陷

| 能力 | 状态 | 说明与依据 |
|---|---|---|
| 安装 (七步 事务 回滚) | 已实现 | lib/snell.sh:580 到 786 依赖 下载 校验 用户 配置 二进制与 OpenRC 启动验证 元数据 |
| 版本选择 | 部分实现 | 只有 --release 且正则限定 v6.x (lib/snell.sh:348) 默认 v6.0.0rc2 (:20) 没有 v4 v5 没有 latest 发现 |
| 下载与校验 | 部分实现 | wget 加 unzip 加 ELF 头检查 加试运行 -v 要求自报 v6 (:398 到 421) 没有固定 SHA256 (官方未发布校验值来源 D SNELL-AS-IS) |
| 架构 | 部分实现 | amd64 aarch64 i386 (:350) 只有 x86_64 真机验证 |
| 监听 | 已实现 | listen 逗号分隔多地址 IPv4 与 [IPv6] 校验 (:208) install --listen --port --ip-family config set listen port family (:580 :873) 新装按本机 IPv6 默认双栈 (D162) |
| 端口 | 部分实现 | 范围 1025 到 65535 (:172) 随机端口 10240 到 31999 避开已监听 (:268) 没有 NAT 外部端口概念 外部端口放在 endpoint 文件 |
| PSK | 部分实现 | 自动生成 32 位字母数字 或 --psk-stdin 校验 16 到 128 位 A-Za-z0-9_- (:226) 官方 12 到 255 字节 |
| 协议模式 mode | 设计受限 | 只接受 default (:26 :228) 官方有 3 个取值 |
| 加密 | 无独立选项 | Snell 的加密由 mode 决定 没有单独的加密算法选项 (O) |
| DNS 地址族偏好 | 未实现 | 校验器允许 dns-ip-preference 键存在 但取值不校验 不可设置 (:249 D V097 3.3) |
| 自定义 DNS 服务器 dns | 未实现 | 键不在白名单 手工加入会使后续写操作与导出被拒绝 |
| egress-interface | 未实现 | 同上 且与 Snell 网络功能 (graftcp) 的关系待评估 |
| UDP | 隐式支持 | Snell v3 起 UDP over TCP 无配置键 (O) 状态页识别转发临时端口 (D RELEASE_0.9.4) |
| ShadowTLS | 未实现 | 对 lib tests bin install.sh README.md 搜索 shadowtls 与 shadow-tls 零命中 没有任何相关代码 |
| 安装前环境检测 | 部分实现 | root 检查 依赖 端口占用 IPv6 可用性 没有 glibc 兼容性预检 没有内存预检提示 (doctor 另有) |
| 安装完成信息 | 部分实现 | 显示 release 监听 配置路径 PSK (一次) 不显示客户端配置 不显示公网 IP |
| 快速安装与自定义安装 | 未实现 | 只有一种流程 TUI 只问端口与 PSK (lib/tui.sh:2044) |
| 修改端口 PSK 监听 | 已实现 | config set port psk listen family mode 走事务与回滚 (:873) |
| 修改 mode DNS | 未实现 | mode 只能设 default |
| 启停重启 | 已实现 | :790 到 836 |
| 更新 | 部分实现 | 同主版本内替换二进制 备份 旧版 失败回滚 (:991) 没有降级到 v4 v5 |
| 配置迁移 | 未实现 | 没有 schema 迁移机制 当前只有 schema=1 |
| 卸载与清理 | 已实现 | 普通 保留 purge 删除 创建标记 元数据最后删除 (:1075) |
| OpenRC | 已实现 | supervise-daemon respawn 5 秒 5 次 60 秒 need net after firewall (:465) 网络功能下换成带 apm-net 标记的脚本 |
| 服务运行权限 | 已实现 | snell 专用用户 降权运行 配置 640 root:snell 二进制 root (D D87) |
| 重启恢复 | 已实现 | rc-update add default |
| 实例管理 | 不适用 | 单实例 Core |
| 导出 | 部分实现 | export info show secret endpoint (lib/client.sh:986 1041) 只有人类可读文本 没有 Surge 行 Mihomo YAML sing-box JSON 二维码 |
| 备份与恢复 | 部分实现 | 事务备份存在 保留 2 份 (:946) 没有 restore 命令 |
| 失败自动回滚 | 已实现 | txn_commit 返回 12 时恢复旧配置并重启验证 (:956) 安装失败整体回滚 (:549) 更新失败回滚二进制 (:1053) |
| SOCKS5 出口与目标访问限制 | 已实现 | lib/snellnet.sh 互斥 可选 仅 x86_64 |
| 低内存保护 | 已实现 | lib/lowmem.sh 针对 Snell |
| 异常处理 | 已实现 | 锁 信号 暂存清理 (D D86) |
| 测试 | 已实现 | tests/test_snell.sh test_snell_managed.sh test_snell_listen.sh test_snell_multilisten.sh test_snellnet.sh test_snell_* 与 e2e (net_access net_egress) 以及 CI 的 snell-official 冒烟 (tests/official-snell-smoke.sh) 与 snell-net-e2e |

### 8.2 设计上的关键事实

- 配置校验器 snell_validate_config 同时是 txn_commit 的校验器 与 导出前的读取校验 (lib/client.sh:955 调用) 所以它的白名单会同时限制写入与导出
- mode 取值集合集中在 SNELL_MODES 常量 注释写明是扩展点 (D SNELL-MANAGED.md 第 54 行) 放开不需要改结构
- 默认标签集中在 SNELL_DEFAULT_RELEASE 一处 smoke 测试与 CI 另有一处 v6.0.0rc2 (tests/official-snell-smoke.sh:7)
- 导出器 lib/client.sh 的渲染层是 事实加载 加 渲染函数 两段式 sing-box 四协议已用同一模式输出 JSON 与 URL (D CLIENT-EXPORT.md) Snell 可以复用这个结构增加渲染函数 不需要新框架

### 8.3 已发现的现存缺陷

| 编号 | 缺陷 | 复现路径 (源码推导 未在真机执行) | 严重度 |
|---|---|---|---|
| B1 | 手工加入官方合法键 dns egress-interface ipv6 后 snell config set 与 snell export 全部拒绝 | snell_validate_config 对未知键返回 1 (lib/snell.sh:249) 导出前调用它 (lib/client.sh:955) txn_commit 用它校验候选 | 中 用户手工调优后被工具锁死 |
| B2 | snell export 对 sing-box 的拒绝文案已过时 | lib/client.sh:1077 | 低 |
| B3 | PSK 校验过窄 | lib/snell.sh:226 官方 12 到 255 字节 | 低 |
| B4 | dns-ip-preference 取值不校验 手工写错值会让 Snell 启动失败 (官方帮助文本说明取值 5 选 1 具体报错行为待验证) | lib/snell.sh:249 只校验键名 | 低 |

---

## 9 成熟项目功能对比 jinqians/snell

### 9.1 项目概况 (R O)

- 许可 GPL-3.0 118 个提交 2026-03 到 2026-11-06 最近提交 378ac44 Snell v6.0.0 no longer a release candidate
- 形态 一组 bash 脚本 (snell.sh 4593 行 snell-alpine.sh 1116 行 shadowtls.sh 2670 行 multi-user.sh 2383 行) 加 Docker 镜像 加 Wiki 支持 Debian Ubuntu CentOS RHEL Alpine
- 多个提交说明范围演进 b54792b 适配 v6.0.0rc2 f2699a1 v6 安装与升级可选 mode 与 dns-ip-preference 68fd56a v4 v5 v6 多版本共存且每个端口可选版本 a2cc07e 与 1a6c911 供应链与输入校验加固 0a06ed7 ShadowTLS 监听同时接受 IPv4 与 IPv6
- 不能直接照搬 理由 bash 依赖 (APM 约束 POSIX sh BusyBox) Alpine 3.19 以上推荐走 Docker (R README 表格) 与 APM 的原生 OpenRC 方向不同 ShadowTLS 只有 systemd 单元

### 9.2 逐项对比

| 功能 | jinqians/snell 实现 | 优势 | 局限 | 适合 APM |
|---|---|---|---|---|
| 版本发现 | src/lib/release.sh 抓取 Surge 知识库发布页 用 grep 提取 snell-server-vN.x.y 排序 beta 小于 rc 小于 正式 失败回落到内置 v4.1.1 v5.0.1 v6.0.0 | 自动取最新 排序规则正确 有兜底 | 依赖页面 HTML 结构 没有官方 latest 接口 发布页在 v6 正式后去掉了 v5 的下载链接 (R 注释) 但 v5.0.1 的包今天仍可下载 (V) | 可借鉴思路 APM 应用更稳的实现 见 13.4 |
| 版本通道 | v4 v5 v6 三个通道 多版本同机共存 每个端口选版本 | 兼容旧客户端 | 需要多二进制多服务多配置 与单实例 Core 模型冲突 | 不引入 P2 |
| 安装向导 | 选版本 选端口 v6 选 mode 与 dns-ip-preference (Alpine 版 snell-alpine.sh:158 到 235) | 交互完整 每项带建议 | 全部串行提问 没有快速模式 | 借鉴选项文案 APM 另分快速与自定义 |
| 配置生成 | v6 写 listen psk mode dns-ip-preference v4 v5 写 ipv6 tfo 版本标记写成注释 (snell-alpine.sh:343 到 361) | 键集合与官方一致 | PSK 用 openssl rand -base64 16 含 + / = 字符 与 APM 校验不兼容 listen 只写 0.0.0.0 | 借鉴 v6 键集合 PSK 不借鉴 |
| 监听 | Wiki 明确写 多地址监听 本项目脚本暂未提供交互配置 | 无 | 双栈靠系统兼容行为 | APM 已更强 (D162) |
| ShadowTLS | shadowtls.sh 只有 v3 systemd 单元 --fastopen --v3 server --listen --server 127.0.0.1:port --tls domain --password 可选 --wildcard-sni Snell 改为仅监听 127.0.0.1 | 参数与客户端行完整 后端回环隔离 | 无 OpenRC 无校验和 (源码注释自承 上游未发布哈希或签名 只做非空检查) 下载失败可选第三方镜像 ghproxy 无握手服务器 TLS 1.3 检测 | 参数集合借鉴 实现重写 |
| 客户端导出 | 输出 Surge 行 带 reuse=true tfo=true 以及 shadow-tls-password shadow-tls-sni shadow-tls-version=3 另有 Clash Meta 片段 (shadowtls.sh:563) 国家前缀取自 IP 查询 | 直接可粘贴 | 没有 URI 没有二维码 | 借鉴 Surge 行与 Mihomo 段 |
| 多用户 | multi-user.sh 多份配置 多端口 多进程 | 简单 | 不是协议内多用户 与官方二进制的 userkey 概念不同 (userkey 在 Mihomo 与 sing-box 文档中出现 服务端用法待验证) | 不引入 P3 |
| 防火墙 | firewall.sh 自动开端口 | 省事 | 修改系统防火墙 违背 APM 不改防火墙的原则 NAT VPS 上无意义 | 不引入 P3 |
| BBR 与流量管理 规则分流 PSM | bbr.sh routing.sh | 附加功能 | 与 Snell 协议无关 且 D 的研究已证明 socket 级调参无吞吐收益 | 不引入 P3 |
| Docker | 多架构镜像 | 隔离 | APM 不依赖 Docker | 不引入 |
| 卸载 | 删除配置与日志 | 简单 | 没有归属保护 没有 purge 与保留之分 | APM 已更强 |
| 事务与回滚 | 无 | | | APM 已更强 |
| 供应链 | 2026-09 加固提交 | 有改进 | Snell 包仍无校验 | APM 同样没有官方校验值 |

### 9.3 对比结论

APM 在 生命周期 事务 归属保护 双栈监听 状态诊断 上强于参考项目 参考项目在 协议参数覆盖 (mode dns-ip-preference) 客户端配置输出 ShadowTLS 参数 上强于 APM 1.0.0 的差距集中在后三项

---

## 10 Snell 版本及参数兼容矩阵

### 10.1 官方版本与特性 (O 与 V)

| 项 | v4.1.1 | v5.0.1 | v6.0.0 (等同 rc2) |
|---|---|---|---|
| 官方下载 amd64 aarch64 i386 | 有 | 有 | 有 |
| armv7l | 有 | 有 | 无 (V HTTP 404) |
| 下载状态 | 200 | 200 | 200 |
| UDP | UDP over TCP | UDP over TCP 加 QUIC Proxy | UDP over TCP QUIC Proxy 已移除 |
| 连接复用 reuse | 有 (v4 起) | 有 | 有 |
| 流量混淆 | http obfs (v4 v5 http) | 同 | 无 obfs 由 PSK 派生的流量整形 (13 类填充与整形策略 42 个特征参数) |
| mode | 无 | 无 | default unshaped unsafe-raw |
| Dynamic Record Sizing | 无 | 有 (服务端) | 有 |
| egress-interface | 无 | 有 | 有 |
| dns 自定义 DNS | v4.1.0 起 | 有 | 有 |
| dns-ip-preference | 无 | 无 | 有 5 个取值 |
| 多地址 listen | 无 | 无 | 有 |
| ipv6 键 | 有 | 有 | 已废弃兼容键 false 映射 ipv4-only true 映射 default (除非设了 dns-ip-preference) |
| 与客户端版本的关系 | 客户端 version 与服务端须匹配 | v5 服务端向下兼容 v4 客户端 | 只接受 v6 客户端 (Surge 手册 版本必须与服务端一致 参考项目亦如此说明) |
| 链接 | 静态 (readelf 无 INTERP 与 DYNAMIC 段 V) | 静态 (同左 V) | 动态 glibc 需要 libdl libstdc++ libm libgcc_s libpthread (V readelf) 在 Alpine 靠 gcompat 运行 |

来源 O Surge 知识库 Snell 页的发布说明 (v4.0.1 v4.1.0 v4.1.1 v5.0.0 v5.0.1 v6.0.0) V 对 v6.0.0 二进制的字符串与 readelf 分析 R 对 v4 v5 键集合的补充 (ipv6 tfo obfs 为参考项目的使用方式 非官方文档 标注 次级证据)

### 10.2 v6.0.0 官方配置键 (V 来自二进制帮助文本 与 O Surge 博客 知识库)

| 键 | 取值与说明 (官方帮助原文大意) | 默认 | APM 现状 | 建议 |
|---|---|---|---|---|
| listen | TCP 监听地址列表 host:port 或 [ipv6]:port 逗号分隔 | 向导生成 0.0.0.0:端口 | 支持 | 保持 |
| psk | 预共享密钥 必填 长度 12 到 255 字节 | 向导生成 32 位 | 16 到 128 位 A-Za-z0-9_- | 放宽到官方范围 字符集需要待验证 (官方帮助未限制字符集 但含空白或 = 的写法在 ini 解析下的行为待验证) |
| mode | default unshaped unsafe-raw | default | 只有 default | 放开 unsafe-raw 需确认 |
| dns | 自定义 DNS 服务器列表 逗号分隔 支持 IPv4 与 IPv6 | 系统 | 白名单拒绝 | 高级菜单 |
| dns-ip-preference | default prefer-ipv4 prefer-ipv6 ipv4-only ipv6-only | default | 键保留 取值不校验 不可设置 | 快速安装按环境自动选 自定义安装可选 |
| ipv-preference | dns-ip-preference 的别名 (字符串证据 帮助文本写 Alias of dns-ip-preference) | | 拒绝 | 不暴露 校验器可识别并拒绝重复定义 |
| ipv6 | 废弃兼容键 | | 拒绝 | 不暴露 校验器应允许并保留 (不修改) |
| egress-interface | 把出站 TCP UDP 与 DNS socket 绑定到指定网卡 需要 root 或 CAP_NET_RAW 或 CAP_NET_ADMIN 且该网卡有到目标与 DNS 的路由 | 无 | 拒绝 | 高级菜单 P2 与 NAT VPS 关系待验证 |
| tfo | 没有配置键 字符串 TCP Fast Open enabled 说明服务端自动启用 是否取决于内核 net.ipv4.tcp_fastopen 待验证 | | 不适用 | 客户端行可选 tfo 见 12 |
| obfs obfs-host | v6 没有 | | 不适用 | 不暴露 |

PSK 的官方安全建议 O 推荐使用向导生成的 32 位随机 PSK 12 位以上随机字符已足够 (知识库安全细节段)

### 10.3 兼容性与共存

| 问题 | 结论 | 依据 |
|---|---|---|
| v6 服务端接受 v4 v5 客户端吗 | 否 | Surge 手册 版本必须与服务端一致 v5 对 v4 的向下兼容是 v5 服务端的特性 |
| v5 服务端接受 v4 客户端吗 | 是 | Surge 知识库 v5.0.0 说明 |
| 多版本共存 | 技术上可行 每版本独立二进制 配置 端口 服务 参考项目已实现 | R 68fd56a |
| 在 APM 里共存 | 不建议 1.0.0 | 单实例 Core 模型 固定路径 单个 OpenRC 服务 元数据只有一个 exact_release |
| 升级 v4 到 v5 | 配置键兼容 可替换二进制 | O 推断 待验证 |
| 升级到 v6 | 配置需要改键 (obfs 移除 新增 mode dns-ip-preference) 且客户端必须同步升级 | O R |
| 降级 v6 到 v5 | 配置里 mode dns-ip-preference 多地址 listen 在 v5 不被识别 (官方未说明 v5 对未知键的行为 待验证) | 待验证 |
| v4 v5 在 Alpine 运行 | readelf 为静态二进制 理论上不需要 gcompat 历史记录的 Not a valid dynamic program 可能来自 LD_PRELOAD 待验证 | V D SNELL_SOCKS5_FEASIBILITY |

### 10.4 参数分层建议

| 层级 | 参数 | 理由 |
|---|---|---|
| 快速安装自动处理 | 版本 (最新稳定 v6) 端口 (随机 避开占用) PSK (32 位随机) listen (按 D162 自动双栈或 IPv4) mode (default) dns-ip-preference (按环境推导 见 13.3) | 经验证的默认值 减少提问 |
| 自定义安装开放 | 版本 (v6.x 标签) 端口或 listen 监听方式 (ipv4 ipv6 dual) PSK (自定义或生成) mode dns-ip-preference ShadowTLS (是否启用与其参数) | 影响客户端兼容或网络行为的必要项 |
| 高级配置菜单 | dns 服务器 egress-interface 配置备份与恢复 | 影响面广 需要环境知识 |
| 不开放 | ipv6 废弃键 ipv-preference 别名 obfs | 官方已废弃或 v6 不支持 |

---

## 11 ShadowTLS 集成方案

### 11.1 ShadowTLS 事实 (O V)

- 项目 ihciah/shadow-tls 最新 Release v0.2.25 (2023-12-13) 最后一次代码提交 2025-04-25 (TLS 1.2 测试套件修复) 没有 2026 年的活动 项目处于低频维护状态
- 作用 在客户端与服务端之间做真实的 TLS 握手 借用握手服务器的受信证书 握手完成后转发数据 不做数据加密与代理封装 必须搭配加密代理 (官方 README)
- 协议 v1 v2 v3 官方 Wiki 说明 --v3 参数必须两端一致 v3 针对流量劫持与主动探测做了加固 v3 的严格模式只支持握手服务器为 TLS 1.3 非严格模式允许 TLS 1.2 (官方 v3 协议文档)
- 服务端参数 (官方 How-to-Run) --listen 监听地址 --server 数据服务器地址 --tls 握手服务器 可写 域名 域名:端口 SNI:主机:端口 多个用分号 最后一个是回退 --password 与客户端一致 全局参数 --v3 --threads --disable-nodelay 参考项目另用 --fastopen --wildcard-sni
- Release 资产 无 SHA256 digest (GitHub API 的 digest 字段为空 V) 官方没有发布校验和或签名 提供的 Linux 二进制有 x86_64 aarch64 arm armv7 的 musl 构建
- 本次下载并计算 v0.2.25 musl 版哈希 (V 本地计算 不是官方值) x86_64 a173f5f2d57f45211b68e10ceeddc15b1791077b914fa89747bc705fddc71532 aarch64 3295476b37f549a68906519d3eaecb74bf3b6eaf9094cebb16ee84f0151373c6 x86_64 版没有 INTERP 段 (静态 PIE V) 不需要 gcompat
- 运行时 基于 Monoio 与 io_uring 官方说明受限环境可能报 unable to build monoio runtime OutOfMemory 用 MONOIO_FORCE_LEGACY_DRIVER=1 回退 epoll (CPU 略高) 容器与 NAT VPS 上这很可能遇到 必须作为默认处理
- 官方与客户端 Surge 与 Clash Meta 与 sing-box 与 Shadowrocket 都有实现 (官方 Wiki 列举 版本支持以各客户端文档为准 见 12)
- 内存与 CPU 开销 未测 Rust 加 monoio 加 io_uring 的常驻内存没有公开数据 待验证 (见 18)

### 11.2 与 Snell 版本的兼容性

ShadowTLS 工作在 TCP 之上 对 Snell 版本没有要求 官方协议文档与 Snell 版本无关 Surge 手册给出的示例本身用 Snell v4 加 ShadowTLS Mihomo 的 Snell obfs-opts 支持 shadow-tls 并注明 v6 不可用 http 与 tls 简单混淆 但 shadow-tls 可用 (O)

需要注意

- UDP 转发 Snell 的 UDP 走 TCP 隧道 (UDP over TCP) 所以 ShadowTLS 能覆盖 UDP 业务 v5 的 QUIC Proxy 模式需要服务端开 UDP 端口 不经过 ShadowTLS 而 v6 已移除该模式 因此 v6 加 ShadowTLS 不存在 UDP 绕过
- Surge 的 udp-port 参数是 v3 之后的 UDP 另用端口 与 ShadowTLS 组合 待验证
- mode 建议 参考项目与 Wiki 建议 ShadowTLS 外层已存在时用 unshaped 吞吐约高 10% 这是第三方建议 不是官方结论 且 unshaped 的流量特征完全随机 被 ShadowTLS 包裹后外部看到的是 TLS 应用数据 不过安全收益与性能收益都需要自己的数据支持 待验证 APM 不应替用户做这个选择 默认保持 default

### 11.3 部署方式比较与架构推荐

三种可行形态

| 方案 | 描述 | 优点 | 缺点 |
|---|---|---|---|
| A 并入 Snell 进程树 | 像 snellnet 一样在 Snell 的 supervise-daemon 下用包装脚本同时启动 ShadowTLS 与 Snell | 单一服务单一生命周期 | 已有 snellnet 包装脚本只允许 graftcp tinyproxy unbound 三种 且任何组件退出就拆整套 ShadowTLS 崩溃会连带 Snell 重启 网络功能与 ShadowTLS 的组合矩阵爆炸 ptrace 追踪范围需要避开 ShadowTLS |
| B Snell Core 的可选前置层 独立 OpenRC 服务 独立模块 独立配置文件 | 新增 /etc/init.d/snell-shadowtls 依赖 snell 服务 模块 lib/snellstls.sh 状态文件 snell-shadowtls.conf | 与 snellnet 相同的 可选功能 模式 关闭时零进程 故障域独立 ShadowTLS 崩溃不影响 Snell 本体 代码边界清晰 以后要升格也容易 | 两个服务需要顺序与依赖管理 导出与状态页要感知两层 |
| C 第四个独立 Core | 与 snell sing-box anytlsgw 并列 | 理论上可前置任意协议 | 范围外 (sing-box 与其他协议暂不涉及) 发现 归属 菜单 元数据全套重复 与 D3 D55 的最小 Core 原则相比收益不足 ShadowTLS 本身不是代理 单独成 Core 对用户没有意义 |

推荐 B

理由

1. ShadowTLS 不加密不封装 只在已有加密代理前面存在 其生命周期天然从属于 Snell 与 D93 的 按真实依赖组织 一致
2. 项目已有同构先例 snellnet 是 Snell 的可选功能 状态独立存放 关闭即零开销 (D D99 D100) B 沿用这套语言 只是进程模型不同
3. 故障域独立 参考 D 中记录的 128 MB 容器 OOM 事故 Snell 与 ShadowTLS 内存行为不同 独立服务便于单独观察与重启
4. 允许后续升格 状态文件与服务脚本自成一体 即使将来要支持别的后端 也只是把 Snell 依赖换成通用后端字段
5. 对 Core Discovery 的影响最小 Snell 的发现逻辑不变 前置层是新增的只读发现项

B 的约束

- ShadowTLS 二进制独立路径 /usr/local/lib/alpine-proxy-manager/ext/shadow-tls 与 graftcp 同目录 (D lib/snellnet.sh 的 SNN_EXT_DIR) 避免与 PATH 冲突
- 独立系统用户 shadowtls 或复用 snell 用户 推荐独立用户 最小权限 监听特权端口 (443) 需要 CAP_NET_BIND_SERVICE 或 sysctl 或改用高位端口 NAT VPS 通常本来就用高位内部端口 待验证 Alpine 下 OpenRC 的 capabilities 写法
- 不新增 Core 键 CORE_KEYS 保持 snell singbox anytlsgw

### 11.4 服务依赖 启动与停止顺序 恢复

| 项 | 方案 | 状态 |
|---|---|---|
| 依赖 | snell-shadowtls 的 depend() 写 need net 与 need snell after firewall | OpenRC 语义 待在 Alpine 3.21 到 3.24 沙盒验证 |
| 启动顺序 | snell 先 shadowtls 后 因为 ShadowTLS 的 --server 指向 Snell 回环端口 即使顺序反了 ShadowTLS 只在收到连接时才连后端 | 推断 待验证 |
| 停止顺序 | shadowtls 先停 snell 后停 OpenRC 的 need 依赖会让停止 snell 时先停依赖它的服务 | 待验证 |
| 重启 Snell | 会连带重启 shadowtls 这是否是期望要明确 推荐接受并在输出写明 | 待验证 |
| 进程异常退出 | supervise-daemon respawn 与 snell 服务相同参数 | 沿用 lib/snell.sh:474 |
| Snell 异常退出 | OpenRC 对 need 依赖的联动在 supervise-daemon 下的行为 待验证 不能假设 | 待验证 |
| 开机恢复 | rc-update add snell-shadowtls default | 沿用 |
| 孤儿进程 | ShadowTLS 是单进程 无 ptrace 关系 | |
| io_uring | 启动前设 MONOIO_FORCE_LEGACY_DRIVER=1 并在文档说明 CPU 略高 | 官方 Wiki 待实测 |

### 11.5 监听 端口 网络与 D162 的关系

启用 ShadowTLS 后的拓扑

```
客户端 --TLS 外观--> ShadowTLS 监听 (对外端口 双栈或按需) --明文--> Snell 监听 127.0.0.1:后端端口
```

- Snell 的 listen 变为 127.0.0.1:P 回环 (参考项目同样如此 R shadowtls.sh:296) 校验器已接受 IPv4 回环 无需新语法
- ShadowTLS 的 --listen 是单个地址 双栈有两种做法 一是 [::]:P 依赖内核 net.ipv6.bindv6only=0 的默认行为 参考项目 0a06ed7 采用 二是两个实例 前者简单 但与 D162 为什么不用 V6ONLY 推断的结论冲突 D162 刻意不依赖系统兼容行为 因此 1.0.0 应先验证 Alpine 与容器内 bindv6only 的实际值 再决定 待验证
- 与 D162 的交互 启用 ShadowTLS 时 snell config set listen port family 的语义必须改为 修改前置层的对外监听还是后端 必须有明确定义 否则 family dual 会把后端重新暴露到公网 建议规则 启用 ShadowTLS 期间 Snell 后端监听被锁定为回环 对 listen family 的修改针对 ShadowTLS 对外监听 对 port 的修改针对对外端口 后端端口独立保持 或随同修改 但永不改为非回环
- NAT VPS 内部端口与外部端口不同 前置层的对外端口同样要在 endpoint 里区分 现有 snell-endpoint.conf 记录 host 与 port 可以直接承载 前置层对外端口 (D D74 D116)
- 端口冲突 现有 _snell_port_in_use 读 /proc/net 的 TCP 与 UDP 监听 前置层端口与后端端口都要纳入 且后端端口只与回环地址冲突检查
- 多地址 Snell 的 listen 在启用 ShadowTLS 时只保留一个回环项

### 11.6 与 Snell 网络功能的关系

- SOCKS5 出口与目标访问限制作用于 Snell 的 出站 连接 (graftcp 追踪 Snell 进程树) ShadowTLS 是独立进程 不在该进程树里 因此 ShadowTLS 到 Snell 的回环连接不会被重定向 理论上互不影响
- 但是 目标访问限制模式下 Snell 只允许名单目标 ShadowTLS 到握手服务器的连接发生在 ShadowTLS 进程里 不受限 这是设计上的 前置层握手外连 与 访问限制 的语义差异 需要在文档说明 待验证
- 出口模式 graftcp ignore_local 为 false 回环全部走上游 但这是 Snell 的出站 ShadowTLS 到 Snell 的是入站 不经过 待验证
- 低内存保护 的 Snell 优先终止 (oom_score_adj 提高) 与 sshd 保护 只针对 Snell 的 supervise-daemon 后代 ShadowTLS 不在其中 是否要纳入需要决定 见 20

### 11.7 握手服务器 选择与检测

官方要求 (How-to-Run) 低延迟 被防火墙信任 合法常用服务 最好支持 TLS 1.3 v3 严格模式只支持 TLS 1.3

APM 应提供的检测 (均在 VPS 本机执行 只做 TLS 握手 不下载内容)

1. TCP 443 可连与耗时
2. 是否支持 TLS 1.3 (BusyBox 环境没有 openssl 时 openssl 按需安装 D D137 已有先例 或用 ShadowTLS 自己 未提供检测功能)
3. 证书 SAN 是否覆盖所填 SNI

默认值 不应硬编码某个大厂域名 参考项目的默认域名是第三方选择 官方 Wiki 的例子是 captive.apple.com 与 cloud.tencent.com 这些只是示例 默认值需要产品决策 见 20 本文建议 无默认 强制用户输入或从一个短候选列表选择并提示检测结果

不应做 公网可达性与封锁探测 (D D84)

### 11.8 密码与配置

- 密码 自动生成 32 位字母数字 只显示一次 之后只显示已配置 与 PSK 同规则 不进命令行 经 --password-stdin 传入 (D D32)
- (已修订 见 R2 配置文件可用 实测无泄漏) 原结论 ShadowTLS 的 --password 只能通过命令行参数传给二进制 (官方 CLI 没有配置文件读取密码的选项描述 README 提到 Feat Add config file support 提交 2023-05-16 具体格式待验证) 命令行参数会出现在进程列表 这违背 D32 的精神 这是 ShadowTLS 集成的一个真实设计问题 缓解 (a) 确认 config file 支持并使用 (b) 若不支持 用包装脚本经 exec 传参 密码仍在 /proc/PID/cmdline 对 root 可见 对其他用户不可见 (hidepid 不一定开) 待验证 需要决定是否接受

### 11.9 客户端与导出

见 12 Surge 与 Mihomo 有完整参数 参考项目输出 Surge 行 APM 应输出 Surge 行与 Mihomo YAML 并标注 ShadowTLS 版本与 SNI 必须一致

### 11.10 额外开销 (未测)

没有实测数据 不得编造 验证计划见 18 需要测量 空闲 RSS 20 并发峰值 CPU 在 64 MiB 与 128 MiB cgroup 下的行为 io_uring 与 legacy 驱动对比

### 11.11 卸载与清理

- 禁用 ShadowTLS 停止服务 rc-update del 删除服务脚本 (仅带标记的) 恢复 Snell 的 listen 为之前保存的对外监听 (需要在启用时保存原监听值) 这是 独立 Snell 与组合模式切换 的核心 必须事务化 失败回滚
- 卸载 Snell 时 若 ShadowTLS 启用 先禁用 ShadowTLS
- purge 删除 ShadowTLS 状态文件 服务脚本 不删除 ext 下的二进制 (可能被其他功能共享 与 graftcp 一致 卸载不移除依赖)
- 二进制是否随禁用而删除 建议保留 理由 重新启用不再下载 且 ext 下占用约 10 MB 低磁盘环境可在 purge 时删除 见 20

### 11.12 IPv6 与 NAT VPS

- IPv6 only VPS 握手服务器必须有 IPv6 可达 (多数大厂域名有) 待验证
- NAT VPS 外部端口映射到内部前置层端口 Snell 后端回环 不需要映射
- 回环 IPv4 后端在 IPv6 only 容器里 127.0.0.1 仍可用 因为回环接口总是有 (一般) 但 IPv6 only 的极端环境待验证

---

## 12 客户端兼容及导出矩阵

### 12.1 客户端支持 (O V)

| 客户端 | Snell 版本 | mode | ShadowTLS | 备注 |
|---|---|---|---|---|
| Surge (Mac 与 iOS) | 1 到 6 | v6 支持 default unshaped unsafe-raw 对低于 6 设置 mode 是配置错误 | v2 与 v3 (参数 shadow-tls-password shadow-tls-sni shadow-tls-version 默认 2 v3 要求 sni) 不能与 TUIC WireGuard Tailscale 组合 | Snell v6 需要 iOS 5.20.0 以上 Mac 6.7.0 以上 ShadowTLS v3 需要 iOS 5.5.0 Mac 5.0.3 以上 (Surge 手册) reuse tfo udp-port 为客户端参数 |
| Mihomo (Clash Meta) | 1 到 6 | v6 支持 | obfs-opts mode shadow-tls host password version 1 2 3 alpn client-fingerprint | v6 自 v1.19.34 (2026-11-11) 起 v1.19.33 之前没有 (V 比对 tag) 还有 userkey |
| Stash | 1 到 6 | v6 支持 | Snell 小节只列了 obfs-opts http tls 页面里 shadow-tls 出现在其他协议的描述 Snell 加 ShadowTLS 待验证 | 官方文档标注 iOS 与 tvOS 3.6 以上 macOS 4.3 以上 (V 文档) |
| sing-box | 4 与 6 (v5 按 v4) | v6 支持 | 通过独立的 shadowtls 出站与 detour 组合 版本 1 到 3 | 自 1.14.0 起 字段 version psk userkey reuse network obfs_mode obfs_host mode 与 Snell 的组合写法 待验证 |
| Shadowrocket | 参考项目称支持 Snell | 待验证 | 参考项目称有 ShadowTLS 待验证 | 非官方文档 不列入支持矩阵 |
| Loon 等其他 | 待验证 | | | 不列入 |

### 12.2 导出形式评估

| 形式 | 是否有依据 | 建议 |
|---|---|---|
| Surge 单行 | 有 官方手册 Name = snell, host, port, psk=, version=, 可选 reuse tfo mode udp-port 与 shadow-tls-* | P0 |
| Mihomo YAML 片段 | 有 官方文档与源码 type snell server port psk version udp reuse mode obfs-opts | P1 注明最低版本 v1.19.34 对 v6 |
| sing-box JSON 出站 | 有 官方文档 1.14.0 起 | P1 项目已有 sing-box JSON 渲染模式 注意字段名 server_port 与 mode 加 version 6 |
| Stash YAML | 有 官方文档 与 Mihomo 近似 | P2 ShadowTLS 组合待验证 |
| 标准 URI 分享链接 (已修订 见修订记录 R1 必须实现 Surge 官方导入 snell://) | 没有官方定义 没有被 Surge 与 Mihomo 与 sing-box 文档采用的通用 snell:// 格式 部分客户端的私有格式未核实 | 不实现 P3 与 D78 一致 |
| 二维码 | 无标准可扫描的 Snell 载荷 可以把 Surge 行或 Mihomo YAML 编成文本二维码 但客户端并不能原生扫码导入 | P3 不建议 避免误导 |
| 完整连接参数 | 有 | P0 扩展 export info 与 show |
| 剪贴板友好格式 | 终端没有剪贴板 一行一项的纯文本即可 Surge 行本身就是 | P0 随 Surge 行 |

### 12.3 导出字段规则

- 版本 必须写 version=6 服务端是 v6 时 (Surge 手册 始终显式写 否则默认 v1)
- mode 非 default 时写明 (default 可以省略 但为便于对照可在说明里提示) 且客户端 mode 必须与服务端一致
- 服务器地址 沿用 Public Endpoint 或公网 IP 查询 (D D91 D129) NAT 下提示以对外端口为准
- ShadowTLS 启用时 端口写对外端口 并带 shadow-tls-password shadow-tls-sni shadow-tls-version=3 Mihomo 写 obfs-opts
- reuse 与 tfo 是可选的客户端优化 不是服务端要求 参考项目默认都写 true APM 默认可以不写 并在说明里提示 Surge 的 reuse 在 Smart 策略组里不生效 (Surge 知识库) tfo 需要服务端内核与服务端 TCP Fast Open 支持 待验证
- 凭据 PSK 与 ShadowTLS 密码只在显式 secret 路径输出 (D D32 D76) 默认只显示已配置
- 脱敏 导出到会话与日志的真机验证只用虚构凭据 (AGENTS.md)

---

## 13 新安装交互流程设计

### 13.1 三种模式

| 模式 | 入口 | 提问数 | 目标 |
|---|---|---|---|
| 快速安装 | TUI 安装 Snell 默认项 CLI snell install | 0 到 1 | 立刻可用 输出连接信息与 Surge 行 |
| 自定义安装 | TUI 自定义安装 CLI 加参数 | 按需 | 开放必要的协议 网络 与 ShadowTLS 参数 |
| 已有实例修改 | TUI 修改配置 CLI snell config set ... | 单项 | 不重装 事务 失败回滚 |

TUI 层只收集输入后调用既有 CLI 入口 (D D81) 新增能力先在 CLI 层落地

### 13.2 快速安装 (默认值)

| 项 | 默认 | 依据 | 影响客户端 | 需要重启 |
|---|---|---|---|---|
| 版本 | 最新稳定 v6 (无法解析时回落内置 v6.0.0) | 官方稳定版 与 rc2 同二进制 | 客户端必须是 v6 | 不适用 |
| 端口 | 随机 10240 到 31999 避开占用 | 现状 | 是 | 不适用 |
| PSK | 32 位随机 | 官方建议 | 是 | 不适用 |
| 监听 | 有全局 IPv6 就双栈 否则 IPv4 | D162 | 否 | 不适用 |
| mode | default | 官方默认 | 是 | 不适用 |
| dns-ip-preference | 双栈环境 default 只有 IPv4 出口 ipv4-only 只有 IPv6 出口 ipv6-only (需要出口探测 见 13.3) | 避免连接不可达地址族时白等超时 | 否 | 不适用 |
| ShadowTLS | 关闭 | 可选组件 | 开启后是 | 不适用 |
| 结束输出 | release 监听 PSK (一次) Surge 行 下一步提示 | 现状加 12 | | |

### 13.3 DNS 偏好的自动推导

- 目标 避免 Snell 在没有 IPv6 出口的机器上先解析到 AAAA 再超时
- 推导依据 本机能力而不是公网探测 全局 IPv6 地址存在 (沿用 _snell_ipv6_usable) 且存在默认 IPv6 路由 (/proc/net/ipv6_route) 才认为有 IPv6 出口 否则 ipv4-only 这条判断 只做本机路由表读取 不联网 与 D84 不冲突 但有 IPv6 默认路由不等于真有 IPv6 出口 (D162 同样说明) 因此建议默认值保守为 default 而不是强制 only 仅在 明确缺少 IPv6 默认路由且 IPv6 不可用 时选 ipv4-only 或让用户在自定义里选
- 待验证 Snell 在 dns-ip-preference=default 且只有 IPv4 出口时的实际行为 官方日志 IPv6 target rejected 字样表明 IPv6 禁用时会拒绝 (V 字符串) 的触发条件待验证

### 13.4 自定义安装的提问清单

按顺序 每项有默认 回车接受

| 序号 | 项 | 默认 | 可选值 | 适用版本 | 依赖 | 验证 | 影响客户端 | 需重启 |
|---|---|---|---|---|---|---|---|---|
| 1 | 版本 | 最新 v6 | v6.x 标签 (列出已知标签) 或手输 | v6 | 无 | 正则 ^v6\.[0-9]+\.[0-9]+([a-z]+[0-9]*)?$ 加 HEAD 探测存在 | 是 | 不适用 |
| 2 | 监听方式 | 自动 | ipv4 ipv6 dual 或自定义 listen | v6 | 本机 IPv6 可用 (ipv6 与 dual) | 沿用 _snell_valid_listen 与 _snell_ipv6_usable | 否 (除非客户端用域名解析 IPv6) | 是 |
| 3 | 端口 | 随机 | 1025 到 65535 | v6 | 未被占用 | 沿用 _snell_valid_port 与占用检查 | 是 | 是 |
| 4 | PSK | 生成 32 位 | 自定义 12 到 255 字节 | v6 | 无 | 放宽后的长度 字符集待验证 自定义仍建议字母数字 | 是 | 是 |
| 5 | mode | default | default unshaped unsafe-raw | v6 | unsafe-raw 需要二次确认并提示不加密 | 取值白名单 | 是 客户端必须一致 | 是 |
| 6 | DNS 地址族偏好 | 见 13.3 | default prefer-ipv4 prefer-ipv6 ipv4-only ipv6-only | v6 | ipv6-only 需要 IPv6 出口 | 取值白名单 | 否 | 是 |
| 7 | ShadowTLS | 否 | 是 否 | 所有 | 见 13.5 | | 是 | 是 |

高级配置 (不在安装向导里) dns 服务器 egress-interface 备份与恢复

### 13.5 ShadowTLS 子流程

| 项 | 默认 | 可选 | 验证 | 影响客户端 |
|---|---|---|---|---|
| 对外端口 | 随机 或 443 如果可用 | 1025 到 65535 以及特权端口 (需要能力) | 端口占用 且不等于后端端口 | 是 |
| 对外监听方式 | 跟随 Snell 的监听方式 | ipv4 ipv6 dual | 同 Snell 且 待验证 单实例双栈 | 否 |
| 握手服务器 | 无默认 必须选择 | 域名 加 端口 | 解析成功 443 可连 TLS 1.3 支持检测 | 是 (shadow-tls-sni) |
| 密码 | 生成 32 位 | 自定义 | 字符集 长度 | 是 |
| 协议版本 | 3 | 固定 3 (v2 不暴露) | | 是 |
| 严格模式 | 开 (握手服务器支持 TLS 1.3 时) | 关 | 与握手服务器检测联动 | 否 |
| 后端 | 自动设为回环 | 不可选 | | 否 |

完成后输出 对外端口 SNI 密码 (一次) Surge 行 Mihomo 片段

### 13.6 已有实例修改

| 项 | 命令形态 | 事务 | 是否重启 | 备注 |
|---|---|---|---|---|
| 端口 PSK listen family | 已有 | 已有 | 是 | 启用 ShadowTLS 后语义见 11.5 |
| mode | snell config set mode VALUE | 校验器放开取值 | 是 | 提示客户端必须同步 |
| dns-ip-preference | snell config set dns-preference VALUE | 同上 | 是 | 键名对外用 dns-preference 或沿用官方键名 待决定 |
| dns | snell config set dns 列表 | 同上 | 是 | 高级 |
| egress-interface | snell config set egress-interface 名称 | 同上 | 是 | 高级 先确认网卡存在 |
| 启用或关闭 ShadowTLS | snell shadowtls enable 或 disable | 两个服务加一份配置 整体事务 | 是 | 切换时 Snell 监听与服务依赖同时变化 |
| 修改 ShadowTLS 端口 密码 握手服务器 | snell shadowtls set ... | 事务 | 仅重启前置层 不重启 Snell | |
| 升级 降级二进制 | snell update TAG | 已有 | 是 | 限 v6.x |
| 重新导出 | snell export surge mihomo sing-box info show secret | 只读 | 否 | |
| 备份 恢复 | snell config backup restore | 恢复也走事务 | 是 | 备份保留份数需要产品决定 见 20 |

---

## 14 功能差距及优先级

优先级 P0 1.0.0 必须 P1 建议 P2 后续 P3 不建议
难度 低 中 高

| 功能 | 当前项目 | 参考项目 | 官方支持情况 | 是否建议引入 | 优先级 | 难度 | 依据 |
|---|---|---|---|---|---|---|---|
| 默认版本改为 v6.0.0 | rc2 | v6.0.0 | 稳定版已发布 同二进制 | 是 | P0 | 低 | V C1 lib/snell.sh:20 tests/official-snell-smoke.sh:7 |
| 版本列表与 latest 发现 | 无 | 抓取知识库页 | 无官方 latest 接口 知识库有 .md 与 llms-full | 是 只做提示与手输 失败回落内置 | P1 | 中 | R release.sh 11.2 D SNELL-AS-IS |
| 已知版本 SHA256 固定表 | 无 | 无 | 官方无校验值发布 | 是 记录我方首次下载的哈希作为固定值 (已知 v6.0.0 zip 8a9c4463...) | P1 | 低 | V D D42 先例 |
| mode 可选三取值 | 只有 default | 有 | 官方 | 是 unsafe-raw 二次确认 | P0 | 低 | lib/snell.sh:26 O |
| dns-ip-preference 可设置与校验 | 键保留不可设 | 有 | 官方 5 取值 | 是 | P0 | 低 | V O |
| 配置键白名单补全 (dns ipv6 ipv-preference egress-interface) 与取值校验 | 4 键 | 全键 | 官方 8 键 | 是 修复 B1 | P0 | 低 | lib/snell.sh:249 V |
| PSK 校验对齐官方 12 到 255 字节 | 16 到 128 | | 官方 | 是 保留默认生成 32 位 | P1 | 低 | V |
| dns 自定义 DNS 可设置 | 否 | 有 (Wiki 示例) | 官方 | 是 高级菜单 | P1 | 低 | V |
| egress-interface | 否 | 无 | 官方 需要权限 | 暂缓 与网络功能关系待验证 | P2 | 中 | O |
| 快速安装与自定义安装分离 | 单一流程 | 单一流程但选项多 | | 是 | P0 | 中 | 13 |
| 安装前环境检测扩展 (IPv6 出口 glibc 兼容 端口 NAT 提示) | 部分 | 有系统检测 | | 是 | P1 | 中 | lib/snell.sh:299 |
| 安装结束输出客户端配置 (Surge 行) | 无 | 有 | | 是 | P0 | 低 | 12 |
| Mihomo YAML 导出 | 无 | Clash Meta 片段 (ShadowTLS 场景) | 官方文档 | 是 | P1 | 低 | V O |
| sing-box JSON 导出 | 拒绝 | 无 | 1.14.0 起 | 是 | P1 | 中 | O C5 |
| Stash 导出 | 无 | 无 | 官方文档 | 否 暂缓 | P2 | 低 | O |
| 标准 URI 分享链接 | 无 | 无 | 无标准 | 否 | P3 | | D D78 |
| 二维码 | 无 | 无 | 无标准载荷 | 否 | P3 | | 12.2 |
| ShadowTLS 可选前置层 | 无 | 有 (systemd) | 官方项目 v3 | 是 方案 B | P1 (见 20 若用户要求则升 P0) | 高 | 11 |
| ShadowTLS 握手服务器检测 | 无 | 无 | 官方建议 | 是 随 ShadowTLS | P1 | 中 | 11.7 |
| 配置备份恢复入口 | 备份存在无入口 | 无 | | 是 | P1 | 中 | T10 |
| 版本降级到 v4 v5 与共存 | 否 | 有 | | 否 | P2 | 高 | 10.3 |
| 多用户 | 否 | 有 (多进程) | 无官方多用户配置键 | 否 | P3 | | 9.2 |
| 防火墙自动开端口 | 否 | 有 | | 否 | P3 | | 9.2 |
| BBR 与分流 | 否 | 有 | | 否 | P3 | | D 研究 |
| aarch64 真机验证 | 无 | | 官方有包 | 是 | P1 | 中 | T7 |
| 一键安装静默失败修复 | 否 | | | 是 (与 Snell 无关但属于 1.0.0 阻塞) | P0 | 低 | T1 |
| 文档同步 (HANDOFF ARCHITECTURE) | 过时 | | | 是 | P1 | 低 | 6 |

---

## 15 架构调整建议与兼容性评估

### 15.1 模块划分

| 模块 | 现状 | 调整 | 级别 |
|---|---|---|---|
| lib/snell.sh | 1181 行 生命周期与配置 | 校验器改为 键表加取值表 (数据驱动) 新增 mode 与 dns-preference 取值集中常量 install 参数扩展 | 局部 |
| lib/snellnet.sh | 网络功能 | 不动 仅确认与前置层共存 | 无 |
| 新增 lib/snellstls.sh | | ShadowTLS 前置层 生命周期 配置 服务脚本 检测 参照 snellnet 的结构 | 新增 |
| lib/client.sh | 事实加载加渲染函数 | 新增 Snell 渲染函数 (surge mihomo singbox) 与 ShadowTLS 字段 复用既有渲染模式 | 局部 |
| lib/tui.sh | 3764 行 | Snell 安装拆为快速与自定义 配置菜单增加项 新增 ShadowTLS 菜单 | 局部 |
| lib/core.sh | 发现 | Snell 发现增加前置层只读事实 (服务 状态 监听) 不改 CORE_KEYS | 局部 |
| lib/txn.sh | 事务 | 不动 | 无 |
| lib/state.sh | 路径 | 增加前置层状态文件路径 | 局部 |

### 15.2 数据结构

- snell.meta schema=1 不变 不新增键
- 新增 /etc/alpine-proxy-manager/snell-shadowtls.conf 0600 key=value 键 enabled public.port listen_family handshake.host handshake.port version strict password backend_port saved_listen (用于禁用时恢复) 全部走 kv_check_syntax 与专用校验器
- 新增 /etc/init.d/snell-shadowtls 带 apm-managed 标记 仿 lib/snell.sh:465
- 导出事实 CX_* 增加 CX_VERSION CX_STLS_* 变量 (D lib/client.sh 的变量约定)
- 旧版本配置 无 snell-shadowtls.conf 即视为未启用 零迁移

### 15.3 配置生成器与校验器

- 校验器改为表驱动 键名 取值类型 取值集合 版本范围 每个键一行 这是现有 case 语句的自然扩展 不是重构
- 未知键策略 保持拒绝但错误提示给出哪个官方键未被支持 对官方 8 键全部放行 取值能校验的校验 不能校验的 (dns 列表 egress-interface 名称) 只做语法校验
- 键写入沿用 awk 只替换目标行 保留未知字段与注释 (D V097 3.3 已验证)

### 15.4 服务管理

- Snell 服务脚本保持不变 前置层是独立脚本
- Snell 与前置层的启动验证 沿用 _snell_wait_healthy 前置层另有自己的健康判断 (进程存在 对外端口监听)
- 联动重启 由 OpenRC need 关系承担 由 Manager 在结果行说明

### 15.5 TUI 与 CLI 共用

沿用现有 TUI 调 snell_cli 的模式 新命令先有 CLI 再有菜单 测试沿用 tests/test_tui_flows.sh 的方法

### 15.6 旧版本兼容

- 老 Snell 配置只有 3 到 4 个键 完全合法 不改写
- 已安装 rc2 的实例 exact_release 仍是 v6.0.0rc2 snell update 可更新到 v6.0.0 二进制相同 update 会判定为不同标签 并重装同一字节 这是可接受的 但应在 update 输出里说明 同一二进制 (可用哈希比较提前判断 并提示 已是相同二进制 仅更新标签记录 无需重启) 待设计

### 15.7 新功能与历史架构的兼容性评估

| 新功能 | 与既有机制 | 评估 | 风险再现点 |
|---|---|---|---|
| mode 与 dns 偏好可设 | 事务加校验器 | 直接扩展 | 取值写错导致 Snell 起不来 靠校验器与健康检查回滚 (D D162 已有回滚路径) |
| 键白名单放开 | 校验器 | 直接扩展 | 放得过宽会让拼写错误通过 采用已知键表 未知键仍拒绝 |
| ShadowTLS 前置层 | snellnet 先例 OpenRC 事务 导出 监听模型 | 新增模块加局部调整 | D162 监听比对 (后端回环) _snell_listen_missing 对回环的处理 双栈 状态页 TUI 需同步 |
| 前置层与低内存保护 | lowmem 只处理 Snell 后代 | 需决定是否纳入 | 128 MB 容器 OOM 时前置层成为新受害者 |
| 导出多格式 | client.sh 两段式 | 直接扩展 | 凭据泄漏路径 沿用 secret 显式路径与脱敏测试 |
| 版本发现 | 无 | 新增小函数 | 页面结构变化 失败时必须回落内置 不得阻塞安装 |
| 备份恢复 | txn 备份 | 新增命令 | 备份含旧 PSK 的存放策略 (D D36) |

可以直接扩展 mode dns 键白名单 导出格式 版本默认值 PSK 校验
需要局部重构 校验器表驱动化 TUI 安装拆分 监听模型 (前置层)
涉及架构层面 无 (方案 B 不新增 Core)

### 15.8 应借 1.0.0 一并解决的历史债务

T1 一键安装静默失败 T3 与 B1 键白名单 T6 默认版本 T10 备份恢复入口 T13 文档同步 C5 过时文案 T7 aarch64 验证 (至少在沙盒)

不建议借此处理 T8 日志轮转 T9 adopt 与 migrate T14 测试接缝

---

## 16 风险与向后兼容性

| 风险 | 说明 | 缓解 |
|---|---|---|
| 默认值变化 | 默认版本标签变更 | 二进制相同 无行为变化 只影响新装 老实例不动 |
| 客户端不一致 | 修改 mode 后客户端未同步会立即断连 | 修改成功后输出客户端必须同步的提示 与 Surge 行 Mihomo 片段 |
| unsafe-raw | 明文 | 二次确认 状态页常驻警告 |
| ShadowTLS 项目维护 | 上游 2023-12 之后无新 Release | 固定版本与 SHA256 来自本项目 Release 提供源码包 (与 graftcp 同样的 GPL 与合规流程 若 ShadowTLS 许可证不同需单独核对 待验证) 不依赖上游持续更新 |
| ShadowTLS 供应链 | 上游无校验值 参考项目仅做非空检查 | APM 下载后与固定表比对 仓库内记录 哈希来源是首次下载 不是上游官方值 如实标注 |
| ShadowTLS 内存 | 未测 | 18 的验证 通过前不作为默认推荐 |
| io_uring 失败 | OutOfMemory | 默认 MONOIO_FORCE_LEGACY_DRIVER=1 |
| 切换回滚 | 启用与禁用涉及 Snell 监听改写与两个服务 | 整体事务 失败恢复旧监听与旧服务状态 沿用 txn 与既有回滚函数结构 |
| 后端暴露 | 启用期间误把 Snell 后端改回公网 | 校验器规则 启用期间 listen 必须是回环 |
| 双栈 | 前置层单地址监听 | 验证 bindv6only 与容器行为 或两实例 |
| NAT 端口 | 对外端口与内部端口不同 | 沿用 Public Endpoint |
| 低内存环境 | 前置层增加常驻 | 默认关闭 低内存保护页提示 |
| 版本降级 | v6 到 v5 配置键不兼容 | 1.0.0 不支持 |
| 文档 | 历史文档过时 | 6 的同步任务 |
| CI | Snell 网络端到端 CI 曾因宿主 AppArmor 失败 (D147) | 新增 ShadowTLS e2e 要避开 tinyproxy 路径问题 触发前按规则告知用户 |

---

## 17 分阶段开发路线图

阶段之间不依赖未验证的结论 每阶段结束都应可发布

| 阶段 | 内容 | 前置 | 产出 |
|---|---|---|---|
| 0 验证 | 在沙盒执行 18 中的待验证项 (不设 LD_PRELOAD 运行 v4 v5 静态二进制 官方 v6 的 help 与错误行为 dns-ip-preference 取值错误时的启动行为 ShadowTLS 内存与 bindv6only 与 need 依赖语义) | 用户允许在沙盒运行官方二进制 | 补全 10 与 11 的待验证项 |
| 1 基础对齐 | 默认 v6.0.0 校验器表驱动与键补全 mode dns-preference PSK 对齐 B1 B2 B3 B4 一键安装静默失败 | 无 | 1.0.0-rc 前的协议能力对齐 |
| 2 安装重设计 | 快速安装与自定义安装 结束输出客户端行 安装前环境检测 | 阶段 1 | 新安装流程 |
| 3 导出 | Surge 行 Mihomo YAML sing-box JSON 说明文案 (ShadowTLS 字段留接口) | 阶段 1 | 导出矩阵 |
| 4 配置管理 | 备份恢复 高级配置 dns egress-interface (若验证通过) | 阶段 1 | 无需重装的调整 |
| 5 ShadowTLS | lib/snellstls.sh 服务 检测 导出 TUI | 阶段 0 与 3 | 可选前置层 |
| 6 收尾 | aarch64 沙盒验证 文档同步 全量测试 真机验收 发布流程 | 全部 | 1.0.0 |

若用户决定 ShadowTLS 不进 1.0.0 则阶段 5 顺延 其余不受影响

---

## 18 测试与验收标准

### 18.1 单元与集成 (沿用现有 sh 测试框架 tests/lib.sh)

- 校验器 表驱动后 每个键 每个取值 每个版本范围各一组正反用例 官方 8 键全部放行 未知键拒绝 重复键拒绝 取值非法拒绝
- mode 与 dns-preference 修改 成功 校验失败不改文件 重载失败自动恢复 逐字节相同
- PSK 12 位 255 位边界 非法字符
- 默认版本 与 版本发现 页面解析 (用固定快照做输入) 失败回落 不阻塞
- 导出 Surge 行 Mihomo YAML sing-box JSON 的字段与官方文档逐项对照 用虚构凭据 泄漏扫描 沿用 tests/test_client_export.sh 的方式
- 变异验证 把修复回退后新测试必须失败 (D V097 第 5 节的做法)

### 18.2 官方二进制验证 (CI 与沙盒)

- 更新 tests/official-snell-smoke.sh 的默认标签 并增加一项 用生成的配置启动 (含 mode dns-ip-preference 的各取值) 并确认 snell-server 不报错 (运行官方二进制 在沙盒内 不在开发机)
- 端到端 用官方 sing-box 1.14.x 与 Mihomo 1.19.34 作为 v6 客户端 对每个 mode 跑 TCP 与 UDP 经 Snell 的真实流量 (D 已有 e2e 框架 tests/e2e/net_access.sh 等)
- ShadowTLS 端到端 客户端用 Mihomo 或 sing-box 的 ShadowTLS v3 与 Snell v6 组合 验证握手 数据 UDP over TCP

### 18.3 待验证项清单与方法

| 项 | 方法 | 通过标准 |
|---|---|---|
| v4.1.1 与 v5.0.1 在 Alpine 直接运行 | 沙盒 不设 LD_PRELOAD 运行 -v | 输出版本 |
| 官方 v6 对非法 dns-ip-preference 与 mode 的行为 | 沙盒用隔离网络命名空间运行 | 记录退出码与报错文本 |
| v6 对 ini 里 PSK 含特殊字符的行为 | 同上 | 记录 |
| tfo 的服务端行为 | 沙盒内核参数 | 记录 |
| ShadowTLS 空闲与负载内存 CPU | cgroup 64 MiB 128 MiB 使用 tests/tools/cpuload.sh 与登记回收 (AGENTS.md) | 数据入档 |
| MONOIO legacy 与 io_uring 对比 | 同上 | 数据入档 |
| ShadowTLS 命令行密码可见性 与 config file 格式 | 阅读源码与沙盒 | 决定集成方式 |
| bindv6only 默认值与 [::] 单实例双栈 | Alpine 容器 | 记录 |
| OpenRC need 依赖的联动停止与 supervise-daemon 下的行为 | Alpine 3.21 3.22 3.24 沙盒 (D 沙盒测试法 需要 apk add openrc) | 与 11.4 表格逐行对照 |
| 目标访问限制与出口模式下前置层的行为 | e2e | 与 11.6 对照 |
| Stash 与 Shadowrocket 对 Snell 加 ShadowTLS 的支持 | 官方文档或真机 | 不确认则不进矩阵 |

### 18.4 验收

- CI 全部任务通过 逐任务看 conclusion (D apm-v092 的教训) 触发前告知
- 真机 只在指定测试机 新装 升级 修改 回滚 卸载 purge 各一轮 凭据不入会话
- 升级演练 旧 Manager 装的 Snell 升级后 配置校验和不变 PID 不变 不重启 (沿用 tests/test_manager_update.sh)
- 无残留进程 测试后确认 ShadowTLS 与 Snell 进程已回收
- 文档 README CHANGELOG 同步 无句号无表情

---

## 19 技术资料及源码引用

### 19.1 源码 (公开仓库 5c9d7c0)

- lib/snell.sh 20 默认标签 26 SNELL_MODES 172 端口校验 178 IPv6 校验 208 listen 校验 226 PSK 校验 238 校验器 268 随机端口 299 IPv6 可用 315 地址级比对 348 release 校验 350 架构 398 下载与试运行 426 元数据 454 OpenRC 脚本 506 健康检查 580 install 840 config show 873 config set 991 update 1075 uninstall 1149 CLI
- lib/client.sh 947 到 1100 Snell 凭据读取 endpoint 与 export 1077 sing-box 拒绝文案
- lib/tui.sh 1935 监听状态 2006 修改配置菜单 2044 安装 2065 连接信息 2248 Snell 菜单
- lib/core.sh 702 Snell 发现
- lib/snellnet.sh lib/snellnet-run.sh Snell 网络功能
- tests/official-snell-smoke.sh .github/workflows/ci.yml 第 55 行 snell-official 任务 第 29 行 snell-net-e2e 任务
- CHANGELOG.md v0.9.7

### 19.2 开发文档 (私有仓库 software-dev-notes/alpine-proxy-manager 提交 c0dc1aa)

AGENTS.md ROADMAP.md RESEARCH.md ARCHITECTURE.md DECISIONS.md (D1 D2 D3 D10 D12 D27 D28 D32 到 D40 D74 D75 D78 D81 D84 D86 D87 D90 D91 D93 D95 到 D101 D116 D141 D147 D148 到 D150 D157 D161 D162) HANDOFF.md V097_DEVELOPMENT_HANDOFF.md research/SNELL-AS-IS.md SNELL-MANAGED.md SNELL_SOCKS5_FEASIBILITY.md SNELL_SOCKS5_GRAFTCP.md SNELL_GATEWAY_COMPARISON.md SNELL_NET_IMPLEMENTATION.md INCIDENT_SNELL_IPV6_LISTEN_20261115.md ACCEPT_0.9.7_SNELL_DUALSTACK.md HK-IXP2-SNELL.md CLIENT-EXPORT.md RELEASE_0.9.4.md INCIDENT_HK_HYTRON2_20261021_ROOT_CAUSE.md INCIDENT_INSTALL_RAW_GITHUB_503_20261115.md V090_LOWMEM_PROTECTION.md

### 19.3 官方资料

- Surge 知识库 Snell https://kb.nssurge.com/surge-knowledge-base/release-notes/snell (含 .md 版本 与 llms-full.txt)
- Surge 手册 Snell https://manual.nssurge.com/policies/snell.html
- Surge 手册 TLS 与 Shadow TLS https://manual.nssurge.com/policies/tls.html
- Surge 博客 Introducing Snell v6 https://nssurge.com/blog/snell-v6/ (2026-06-12)
- 官方下载 https://dl.nssurge.com/snell/ 本次核验的包 snell-server-v6.0.0-linux-amd64.zip v6.0.0rc2 v5.0.1 v4.1.1
- ShadowTLS https://github.com/ihciah/shadow-tls README docs/protocol-v3-en.md Wiki How-to-Run Release v0.2.25
- Mihomo 文档 https://wiki.metacubex.one/config/proxies/snell/ 源码 adapter/outbound/snell.go 与 docs/config.yaml 标签 v1.19.32 v1.19.33 v1.19.34
- sing-box 文档 https://sing-box.sagernet.org/configuration/outbound/snell/ 与 shadowtls
- Stash 文档 https://stash.wiki/en/proxy-protocols/proxy-types

### 19.4 参考项目

jinqians/snell 提交 378ac44 文件 src/lib/release.sh src/snell-alpine.sh src/shadowtls.sh src/multi-user.sh docker/ Wiki 页 协议介绍 脚本安装与管理

### 19.5 本次核验的哈希 (V)

| 对象 | sha256 |
|---|---|
| snell-server-v6.0.0-linux-amd64.zip | 8a9c4463ca87cfa5eaa37c6af0d37ab93ea275aa12391985bb2a375ca3abd7f2 |
| snell-server-v6.0.0rc2-linux-amd64.zip | 8a9c4463ca87cfa5eaa37c6af0d37ab93ea275aa12391985bb2a375ca3abd7f2 |
| snell-server (v6.0.0 解出 与 rc2 解出相同) | 27d8bead8dd7a33f2207b58c7bb6b4c274f67f537b621dcbee7112ffd22e23e6 |
| shadow-tls-x86_64-unknown-linux-musl v0.2.25 | a173f5f2d57f45211b68e10ceeddc15b1791077b914fa89747bc705fddc71532 |
| shadow-tls-aarch64-unknown-linux-musl v0.2.25 | 3295476b37f549a68906519d3eaecb74bf3b6eaf9094cebb16ee84f0151373c6 |

---

## 20 需要用户决定的事项

1. ShadowTLS 是否进入 1.0.0 范围 本文推荐方案 B 并列为 P1 如果用户把它定为 1.0.0 必须 则阶段 0 的验证是前置 且需要用户允许在沙盒运行官方二进制
2. ShadowTLS 命令行密码可见性是否可接受 (11.8)
3. ShadowTLS 握手服务器是否提供候选列表 默认是否留空
4. 前置层是否纳入低内存保护的 OOM 优先级调整
5. 禁用 ShadowTLS 时是否删除其二进制
6. 配置备份保留份数 与 是否提供 restore 命令
7. dns-ip-preference 的对外键名 是沿用官方键名还是用 dns-preference
8. 默认标签与老用户 rc2 实例的处理 (更新时提示 二进制相同)
9. v4 与 v5 支持是否永久不做 本文建议 1.0.0 不做 理由是单实例模型与客户端版本一致性要求
10. unsafe-raw 是否开放 本文建议开放但需二次确认与常驻警告

等待进一步指令 本阶段不进入实现
