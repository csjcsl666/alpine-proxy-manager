# Snell 分享链接兼容性测试样例

用途 由维护者在真实 Surge 6 客户端 (iOS 6.0.0 以上 Mac 6.12.0 以上) 的 Import from Share Link 中逐条导入 记录各字段识别结果

全部凭据与地址均为虚构 example.com 与 2001:db8 为文档保留值 不得连接

候选参数仅用于兼容性测试 不代表正式支持 不会写入正式导出逻辑 直到测试结果确认

基础事实 官方手册只记录 snell:// 导入为 Snell 且缺省 version 为 4 (manual.nssurge.com/policies/overview.html) Potatso 文档记录基础格式 snell://psk@host:port?version=N#name 不含 mode 与 ShadowTLS

虚构值 PSK TestPskAbcdef0123456789xyz ShadowTLS 密码 TestStlsPw0123456789abcd ShadowTLS SNI cloud.example.net 特殊字符 PSK 明文 a b/c+d=e%f#g?h@i:j

## 样例 (纯文本一行一条见 snell-uri-samples.txt)

| 编号 | 场景 | 链接 | 依据 | 名称 | server | port | psk | version | mode | ShadowTLS 字段 | 结论 |
|---|---|---|---|---|---|---|---|---|---|---|---|
| T01 | 基础 Snell v6 (Potatso 文档格式) | `snell://TestPskAbcdef0123456789xyz@example.com:8443?version=6#T01-base-v6` | 官方文档 version 参数 加 Potatso 格式 | | | | | | | | |
| T02 | 无 version 参数 (文档称按 v4) | `snell://TestPskAbcdef0123456789xyz@example.com:8443#T02-no-version` | Surge 手册 Version 4 unless version is given | | | | | | | | |
| T03 | mode=default | `snell://TestPskAbcdef0123456789xyz@example.com:8443?version=6&mode=default#T03-mode-default` | 候选 mode 参数 (沿用 Surge 单行键名) | | | | | | | | |
| T04 | mode=unshaped | `snell://TestPskAbcdef0123456789xyz@example.com:8443?version=6&mode=unshaped#T04-mode-unshaped` | 候选 | | | | | | | | |
| T05 | mode=unsafe-raw 仅验证解析 | `snell://TestPskAbcdef0123456789xyz@example.com:8443?version=6&mode=unsafe-raw#T05-mode-raw` | 候选 仅看字段识别 不要连接 | | | | | | | | |
| T06 | ShadowTLS 候选 A 键名同 Surge 单行 | `snell://TestPskAbcdef0123456789xyz@example.com:8443?version=6&shadow-tls-password=TestStlsPw0123456789abcd&shadow-tls-sni=cloud.example.net&shadow-tls-version=3#T06-stls-A` | 候选 键名取自 Surge 单行配置 | | | | | | | | |
| T07 | ShadowTLS 候选 B Shadowrocket 风格 base64 JSON | `snell://TestPskAbcdef0123456789xyz@example.com:8443?version=6&shadow-tls=eyJ2ZXJzaW9uIjoiMyIsInBhc3N3b3JkIjoiVGVzdFN0bHNQdzAxMjM0NTY3ODlhYmNkIiwiaG9zdCI6ImNsb3VkLmV4YW1wbGUubmV0IiwicG9ydCI6IjQ0MyIsImFkZHJlc3MiOiJleGFtcGxlLmNvbSJ9#T07-stls-B` | 候选 该格式来自对 Shadowrocket 的记忆 未核实 | | | | | | | | |
| T08 | mode 加 ShadowTLS A 组合 | `snell://TestPskAbcdef0123456789xyz@example.com:8443?version=6&mode=unshaped&shadow-tls-password=TestStlsPw0123456789abcd&shadow-tls-sni=cloud.example.net&shadow-tls-version=3#T08-mode-stls` | 候选 | | | | | | | | |
| T09 | IPv6 地址 | `snell://TestPskAbcdef0123456789xyz@[2001:db8::10]:8443?version=6#T09-ipv6` | Potatso 文档 方括号 | | | | | | | | |
| T10 | PSK 特殊字符 (百分号编码) | `snell://a%20b%2Fc%2Bd%3De%25f%23g%3Fh%40i%3Aj@example.com:8443?version=6#T10-psk-special` | 明文 PSK 为 a b/c+d=e%f#g?h@i:j | | | | | | | | |
| T11 | 中文名称 (百分号编码) | `snell://TestPskAbcdef0123456789xyz@example.com:8443?version=6#%E6%B5%8B%E8%AF%95%E8%8A%82%E7%82%B9` | 名称应显示 测试节点 | | | | | | | | |
| T12 | 中文名称 (未编码 原样) | `snell://TestPskAbcdef0123456789xyz@example.com:8443?version=6#测试节点` | 对照 看 Surge 是否容忍 | | | | | | | | |
| T13 | reuse 候选 | `snell://TestPskAbcdef0123456789xyz@example.com:8443?version=6&reuse=true#T13-reuse` | 候选 不会进入正式导出 除非验证通过 | | | | | | | | |

## 记录方法

每条导入后在代理编辑页检查 名称 服务器 端口 PSK 版本 mode ShadowTLS 各字段 在结论列填 全部识别 部分识别 (写明丢失的字段) 导入报错 (写明报错文字) 静默丢弃 (导入成功但字段缺失)

静默丢弃是最需要识别的情形 它意味着 APM 不能用该参数生成链接

## 结果如何影响实现

- T01 T09 T10 T11 通过 即确定基础链接规范 编码规则 IPv6 规则
- T03 到 T05 通过 即 mode 可进入链接 否则非 default 模式只提供完整 Surge 单行
- T06 T07 T08 任一种完整识别 即 ShadowTLS 链接采用该写法 否则 ShadowTLS 实例只提供 Surge 单行
- T12 决定是否对名称做强制编码 (无论结果 APM 都输出编码形式)
