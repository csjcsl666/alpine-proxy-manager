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

## 未发布 (sing-box 加固 资源管理 VLESS 与 doctor 一致性 发布前合并为单一 1.0.0 条目)

### 修复

- 测试 `test_resource.sh` 的 反复打开资源管理页后没有遗留子进程 断言在 bash 下永远数到 1 它在命令替换里统计子进程 而命令替换的子 shell 本身就是被统计的子进程 与是否有遗留进程无关 改为在主 shell 里直接运行 ps 并只排除 ps 自己 并加入一个确实遗留 sleep 时必须检出的反向对照

- 降级保护 实例目录里有本版本不认识的实例类型时 (例如更新的 APM 创建了新协议实例 之后又降级) 此前重新生成配置会静默丢弃这些入站 实例文件还在 服务却不再监听 list 还显示成启用且监听中 现在所有会重新生成 `config.json` 的写操作都拒绝执行 并列出实例与类型 给出出路 升级 APM 或用 `sing-box delete 实例ID` 删除这些实例 删到没有不认识的类型后写操作恢复 `sing-box list` 把它们标为类型未知

- 更新被强杀 (断电 SIGKILL) 后 旧二进制备份 `sing-box.old` 会遗留 再次更新时 `mv -f` 会直接覆盖它 丢掉唯一的旧版本 现在 `sing-box update` 开始时先恢复 以元数据记录的最后一个已验证版本为准 正式二进制与它一致则清理残留 不一致且 `.old` 与元数据一致则用 `.old` 恢复 两者都对不上或 `.old` 是符号链接则拒绝并保持两个文件不动
- 目标版本拒绝当前配置时 此前只显示一段合并配置的报错 现在逐个实例单独检查 指出具体是哪个实例 每个实例单独都通过时说明问题在合并后的全局配置 配置与二进制都不改动

- 实例文件损坏 (例如端口不是数字) 时 `sing-box update` 会把无效端口当作必须监听 把一次正常的更新误判为失败并回滚 回滚后又因同样原因报告不健康 现在更新前先校验已知类型的启用实例 有无效实例时明确拒绝 指出文件与原因 不下载 不改动任何文件 不认识类型的实例不受此限制

### 新增

- `sing-box sync` 与 doctor 的运行配置一致性检查 (未发布) 已启用的实例在 `config.json` 里没有对应入站时 doctor 警告 `sing-box sync` 用现有实例重新生成运行配置 走与其他修改相同的事务 (官方 check 备份 原子替换 运行中重启并验证 失败恢复) 不修改实例文件 已一致时不做任何改动 典型用途 旧版 APM 降级后丢失 VLESS 入站的恢复
- doctor 增加 REALITY 握手目标诊断 (未发布) 对启用的 VLESS 实例检查 Core 监听 握手目标的 DNS TCP TLS 1.3 加 X25519 与 SNI 并明确写出协议可用性未验证 不能代替真实客户端连接验收 只给警告 不改变退出码 缺少 getent 或 openssl 时对应项写未检查 不自动安装
- 手动提供的 VLESS REALITY 私钥与公钥用官方 sing-box 在本机做真实握手核对配对 (未发布) 不配对拒绝 内存不足 (低于 96 MiB 可用) 或无法运行时说明没有核对 在 1.14.6 上验证 配对通过 公钥或私钥错配均失败
- VLESS 协议实例 (未发布) 只支持 原生 TCP 加 REALITY 加 `xtls-rprx-vision` 一种组合 撤销此前对 VLESS REALITY 的不支持决定 (D56) 使用官方 sing-box 不引入其他 Core 不修改 Core 生命周期 `sing-box add vless` 凭据是 UUID 加 REALITY 密钥对 加 short id 私钥自动生成并只保存在服务端 导出与显示都不含私钥 可手动提供 (私钥从标准输入 必须同时给出公钥) 握手目标默认 `www.cloudflare.com` 可指定 `set` 支持 uuid handshake-server short-id reality-key server-name 导出 sing-box 客户端 JSON 与分享链接 `--embed-cert` 与客户端单独设置 SNI 对它不适用 与其他四协议共存 端口冲突 SOCKS 出口 目标访问限制 事务回滚 降级保护都沿用 真实 sing-box 1.13.14 1.13.21 1.14.6 上验证了 REALITY 握手 10 MiB 双向传输 并发 错误凭据拒绝 探测转发 握手目标故障 (见 tests/official-singbox-vless-smoke.sh) 资源管理 基础适配 (GOMEMLIMIT 静态模式与监控) 与协议无关 同样适用 动态闭环支持 未验证 不得套用其他协议的连接数
- 资源管理的模式与首次安装 (未发布) 三个选项 动态 (后台观察守护 只观察与记录 不是闭环自适应 不改系统参数 不杀连接 不重启 Core) 静态 (固定比例 sing-box 的 GOMEMLIMIT 写入 conf.d 带标记块 下次启动生效 实验性 64 MiB 档 62.5 percent 128 MiB 档 70 percent 其他档位不设) 关闭 首次安装 有效内存 60 MiB 到 128 MiB (不含) 自动开启动态 128 MiB 及以上不自动开启 提供一次性选择 低于 60 MiB 不自动启用 可手动开启 需要确认风险 全部按字节比较 标称 128 MB 实际约 122 MiB 仍自动开启动态 选择持久化 APM 更新 Core 安装卸载 purge 都不覆盖 完成首次选择后更新不再询问 模式切换先安全停止并恢复旧模式 再应用新模式 被中断时可恢复 状态页显示实际检测到的 MiB 与归属档位 守护是否运行 保护状态 最近资源事件
- 资源管理的定位 (未发布) 它是 APM 全局内置功能 与 Snell sing-box 同属一级菜单 不属于任何 Core 子菜单或命令 任何 Core 安装成功后都做一次首次检测 没有适配层的 Core (目前是 Snell) 页面明确显示暂不支持 入口不会因为只装了 Snell 而隐藏 用户关闭后卸载 purge 重装 Core 都不会覆盖关闭选择
- 资源管理 (未发布) APM 自身的系统级功能 主菜单独立入口 7 资源管理 不属于任何 Core 命令 `proxy-manager resource status | enable | disable | protect plan | protect enable [--yes] | protect disable | log` 两层架构 公共层 (档位分类 资源状态 启用关闭 持久选择) 与 Core 适配层 (1.0.0 只有 sing-box 其他 Core 明确显示暂不支持 不套用 sing-box 的策略)
- 资源监控 默认开启 首次检测到受支持的 Core (sing-box install 之后 或首次进入 TUI 或查看状态) 自动开启 只读 /proc 与 /sys 不常驻 不后台轮询 资源状态分 正常 警告 危险 依据 cgroup 的 oom_kill 与 max 事件相对上次记录的变化 没有数据支持的百分比阈值不使用 CPU 文件描述符 TCP 重传率 连接数趋势尚未实现 状态页明确列出
- 系统级保护 与监控分离 64 与 128 MiB 档推荐开启低内存保护 修改 TCP 缓冲 sshd 的 oom_score_adj 之前必须先展示具体变更 `protect plan` 预览 管理员确认后才修改 (TUI 走统一确认 命令行必须显式 `--yes`) 256 MiB 及以上默认只监控 不修改 TCP 缓冲 不设连接数上限 每次变更记录修改前后参数与执行日志 (resource.log 保留最近 200 行) 原值保存在 lowmem.orig 关闭时只恢复仍等于 APM 设置值的参数 不覆盖管理员后来改过的值
- `lowmem enable --light` 轻量模式 保护不启动常驻进程 OpenRC 服务只在开机时执行一次后退出 不做内存取证 (历史 OOM 次数直接读 memory.events) `lowmem enable --plan` 只预览具体变更不修改任何设置 资源管理使用轻量模式
- 用户关闭资源管理或保护后选择持久记录 重启或重新检测都不会重新开启 关闭只恢复 APM 自己修改过的参数 不改 Core 配置 不重启 Core 不改拥塞控制与路由
- `sing-box install` 结尾与 `sing-box info` 按有效内存上限显示资源档位说明 64 MiB 档说明基础功能可用 并发连接数与大流量并发受限 并建议 `lowmem enable` 128 MiB 档注明模拟实测可运行最新稳定 Core 但未经真实 VPS 验证 其他内存不显示 只提示 不阻止任何操作
- `sing-box update` 目标版本低于当前版本时明确提示这是降级 先用目标二进制检查当前配置 不兼容会拒绝 通过后才替换
- `sing-box status` 与 `sing-box info` 发现 `sing-box.old` 时提示上次更新可能被打断 只读命令只提示不处理
- `sing-box show` 展示配置里没有写但官方文档明确了默认的项 Hysteria2 不限速 认证失败返回 404 页面 不启用混淆 TUIC 认证等待 3s 心跳 10s AnyTLS 使用官方默认 padding scheme 只列官方文档写明默认的项 不猜
- TUI 的 sing-box 页面显示版本线维护状态 不认识类型的实例卡片提示不管理并会拒绝写操作 不再按正常实例显示监听端口
- `sing-box info` 与 `sing-box status` 显示版本线的上游维护状态 例如 1.13 线官方已停止更新 (最后版本 v1.13.21) 与当前版本落后几个补丁版本 数据来自本机常量表 不联网 没有该线信息时不显示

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
