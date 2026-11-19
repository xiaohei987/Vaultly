# 0011 - KeePass 互操作方案（KDBX 格式与局域网同步）

- 状态：已接受（同步一致性与冲突处理由 ADR 0016 修订；2026-11-03 决策确认，2026-11-04/05 实现落地，进度见 `features/0007`；「KDBX 库密码策略」中「不在 Vaultly 侧存储该密码」一句由 ADR 0012 修订，本体不回改，以 0012 为准）
- 日期：2026-11-03
- 决策人：xiaoheiyaya
- 关联：`docs/spec/features/0007-KeePass互操作与局域网同步.md`、`docs/adr/0004-加密与密钥派生方案.md`、`docs/adr/0007-本地存储实现调整.md`、`docs/spec/features/0002-加密备份导出与恢复.md`

## 背景

决策人目标：iOS 端日常查看改由 KeePass 生态应用（KeePassium / Strongbox 等）承担，Vaultly 不再是 iOS 端的必需应用，从而绕开 Codemagic 云端 iOS 构建链路的维护成本；Android 端继续使用 Vaultly。由此产生两个硬需求：

1. **双向数据互通**——Vaultly 的库能进 KeePass 生态，KeePass 生态的库也能进 Vaultly；
2. **设备间同步**——同一局域网内，Vaultly（Android）与 KeePass iOS 应用能互相获取对方的数据变更。

现状与约束：

- Vaultly 为私有格式：库文件「VLY1」（JSON 快照 + AES-256-GCM 文件级加密，ADR 0007）与备份文件 `.vaultly`（features/0002）。KeePass 生态完全不识别。
- KeePass 生态唯一通用语言是 `.kdbx`（KeePass 2.x / KDBX 3/4 格式）；iOS 端应用没有「与第三方 App 点对点互联」的协议，数据源只认文件与文件存储后端（本地 / iCloud / WebDAV / SMB 等），其中 **WebDAV 直连是 KeePassium 官方兼容表中的 full support 形态**（应用内支持，自 1.36 起）。
- 密钥纪律（ADR 0004）：DEK 仅内存持有、锁定即清；主密码不驻留；严禁明文落盘 / 明文导出 / 日志泄密。
- 「本地优先、无后端、无网络依赖」是项目基线。ADR 0010 否决「在线中转」的理由是引入云服务端；本方案的「局域网传输」不引入任何服务端与云依赖，但确实调整了「无网络」的字面边界，须在本 ADR 明确新边界（见结论·边界声明）。
- 合并语义是双向互通里最难的部分：KeePass 生态的既有实践（条目级修改时间 + 历史记录）与 Vaultly 的软删除 / 历史模型需要一条明确的转换契约。

本 ADR 决策四层：互操作格式与通道；KDBX 读写库选型；同步拓扑（谁做合并）；字段映射契约与安全边界。

## 备选方案

### 决策一：互操作格式与通道

#### 方案 A：仅单向导出 KDBX（一次性迁移）

- 优点：工作量最小（只做写侧），一步把数据送进 KeePass 生态。
- 缺点：不满足双向互通需求；KeePass 侧的新增 / 修改无法回流 Vaultly。

#### 方案 B：CSV 中转

- 优点：两端都有现成 CSV 能力（Vaultly 有 CSV 导入 features/0003；KeePassXC / KeePassium 支持导入 CSV）。
- 缺点：CSV 是明文敏感文件（features/0003 已声明仅限迁移场景）；无合并语义，双向同步只能反复全量覆盖；TOTP 参数、保护字段、密码历史的映射能力差。作为持续同步通道不可接受。

#### 方案 C：KDBX 双向读写 + 局域网 WebDAV 文件通道（选定）

- 优点：KDBX 是 KeePass 生态唯一通用格式，读写能力一次建设、长期可用；WebDAV 是 KeePassium 官方全支持的数据源，免费版即可打开 / 编辑 / 保存远程文件；传输内容为 KDBX 密文（KeePass 库密码加密），与「不得明文导出」红线兼容。
- 缺点：须建设 KDBX 读 + 写 + 合并三层能力；WebDAV 服务器与配对认证是新增工程面；局域网 http 明文通道的正当性须以「传输的只是密文」论证（见结论·安全边界）。

### 决策二：KDBX 读写库选型

#### 方案 A：`kdbx` 包（codeux.design，GPL-3.0）

- 优点：生态内最流行的纯 Dart 实现（KDBX 3/4）。
- 缺点：GPL-3.0 许可传染——链接即要求整个应用按 GPL 发行，与本项目许可姿态冲突。否决。

#### 方案 B：`keepass` / `keepass_flutter` 包（Rust 核心 + FFI）

- 优点：MIT 许可；Rust 核心性能好。
- 缺点：引入 Rust 工具链与 FFI 桥，与「轻依赖、无 codegen」的工程取向（ADR 0002 风格）相悖；包极新（下载量百级以下），成熟度不足。否决。

#### 方案 C：`kpasslib` 包（MIT，纯 Dart）（选定）

- 优点：MIT 许可；KDBX 3/4 完整读写（可升级 4.1）；Argon2 纯 Dart 兜底（可选 FFI 加速）；自定义字段（含保护字段）、条目历史、回收站齐备；**内置合并 / 同步引擎**（任意方向无冲突合并）——合并是本方案最难自实现的部分，库自带直接消掉最大风险。
- 缺点：社区小（发布者未验证、下载量千级），安全敏感场景须审计源码；其文档明示历史记录合并须以「单一中心副本」使用才不产生幽灵记录——该约束被决策三的拓扑设计天然满足。

#### 方案 D：自实现 KDBX4 读写

- 优点：零第三方依赖，完全可控。
- 缺点：KDBX4 格式（双 KDF、HMAC 块流、XML 结构）与合并语义的工作量与出错面都最大。否决，保留为 kpasslib 审计不通过时的退路。

### 决策三：同步拓扑（谁做合并）

#### 方案 A：双端对等合并

- 优点：理论上任一端离线编辑都能在任意一端汇聚。
- 缺点：KeePassium 的自动同步与数据库合并是 **Premium** 功能；冲突语义分散两端、难以测试。

#### 方案 B：Vaultly 中心副本（选定）

.kdbx 文件由 Vaultly 生成并托管（内置 WebDAV 服务器）；iOS 端只做「打开 / 编辑 / 保存」（免费版即可）；Vaultly 检测到托管文件变化后，以合并引擎按「Vaultly 库为中心副本」的语义把差异并回内部库，再重导出覆盖托管文件。

- 优点：合并只发生在 Vaultly 一端，语义单一、可单测；iOS 端零门槛；与 kpasslib「历史合并须以单一中心副本为准」的注意事项吻合。
- 缺点：同步时效依赖「回到同一局域网」；Vaultly 运行中才能提供文件服务；iOS 端在服务未运行期间的编辑先落在其本地缓存，回归后由合并兜底（可接受）。

#### 方案 C：云存储中转（iCloud / 网盘 / 公网服务器）

- 优点：不依赖同局域网。
- 缺点：引入云依赖或服务端，与「本地优先、无后端」基线冲突（ADR 0010 同理由否决过在线中转）。否决。

## 结论

三项分别选择：格式与通道用**方案 C（KDBX 双向读写 + 局域网 WebDAV）**；选型用**方案 C（`kpasslib`，MIT，审计后接入）**；拓扑用**方案 B（Vaultly 中心副本）**。并确立以下契约与边界。

### 字段映射契约（Vaultly ↔ KDBX）

| Vaultly | KDBX | 说明 |
| --- | --- | --- |
| name / account / password / note | Title / UserName / Password / Notes | 标准字段；Password 按 KDBX 保护值处理 |
| 分类 Category | Group（分组） | 按名映射；预置分类与用户分类同规则 |
| 标签 tagIds | Tags | KDBX 4 原生字符串列表 |
| TOTP（secret + 算法 + 位数 + 周期） | 自定义字段 `otp` = `otpauth://totp/…?secret=…&algorithm=…&digits=…&period=…` | KeePassXC 惯例，KeePassium / Strongbox / KeePassXC 自动识别出码 |
| 密码历史 | Entry History | 截断至 Vaultly 保留上限 |
| 回收站条目（deletedAt 非 null） | 不导出 | KDBX 侧回收站组亦不导入 |
| favorite | 导出为标签「收藏」 | KDBX 无原生收藏位，变通映射 |
| 品牌 icon | KDBX 自定义图标（Meta.CustomIcons + 条目 CustomIconUUID） | 见下「品牌图标同步」；条目 color 不导出 |
| 条目 id | Entry UUID | 稳定映射，保证往返不产生重复条目 |
| 生物识别解锁 | 不映射 | 应用级能力，KeePassium 自带 Face ID / Touch ID |

### 品牌图标同步（2026-11-03 同日增补）

初版映射曾定「品牌 icon 不导出」；经评估，KDBX 标准的自定义图标机制（数据库级 `Meta.CustomIcons`：UUID → PNG 字节，条目经 `CustomIconUUID` 引用，KeePassXC / KeePassium / Strongbox 均支持显示）可以承载品牌 logo 随库同步，修订如下：

- **导出**：仅嵌入导出条目实际引用的品牌（不打包全量资产）；SVG 品牌经 flutter_svg 离屏渲染、PNG 品牌直接取用，统一归一化为固定尺寸（≤128×128）PNG 后作为 CustomIcon 嵌入；同品牌多条目共享一个图标（去重）；图标 UUID 由品牌 id 确定性派生，保证重复导出稳定、往返可反查。
- **导入（往返恢复）**：对每个 CustomIcon 的归一化 PNG 字节取 SHA-256，与 Vaultly 品牌资产的同规则哈希表比对，命中即恢复条目的品牌引用（icon 字节不落入 Vaultly 库）；未命中（第三方库的外来图标）回退默认图标，不存储字节。
- **体量评估**：品牌资产合计约 474KB（140 个，多为 SVG），归一化后单图标 KB 级；单库实际用到的品牌为几十个量级，嵌入成本可忽略。
- **实现前提**：`kpasslib` 对 CustomIcons 与确定性图标 UUID 的 API 支持度需实现期验证；不足则按 MIT 许可 vendor 入仓打补丁（见 features/0007 待定项）。
- **明确不做**：把任意第三方外来图标存入 Vaultly 需数据模型新增字节字段并变更 VLY1 格式与 `interfaces/0001`——超出本决策范围，列为 features/0007 待定项观察。

增补方式说明：本节为决策接受同日、实现未启动前的设计补充（与 ADR 0010「实现落地说明」的追加先例同风格），不另立新 ADR。

### KDBX 库密码策略

导出的 .kdbx 使用用户为 KeePass 生态**独立设定的库文件密码**加密：导出时要求输入并二次确认；不自动复用 Vaultly 主密码、不在 Vaultly 侧存储该密码。理由：两端是独立应用，避免 Vaultly 主密码进入第三方应用的输入与使用场景；密码强度沿用 ADR 0004 对主密码的基线建议（弱密码给出警示但不阻断）。

### 局域网同步通道设计

- Vaultly 内置**最小 WebDAV 服务器**（纯 Dart `shelf` 系实现，仅 PROPFIND / GET / PUT 等必需方法），绑定 Wi-Fi 接口、随机端口；设置页 opt-in 开启，锁库即自动停止。
- 认证：随机生成用户名与令牌（Basic Auth），界面以二维码 + 可复制文本双通道展示供 iOS 端录入；令牌仅内存持有，服务停止即弃，不落盘。
- 并发与一致性：对托管文件使用 ETag / If-Match 乐观并发；检测到 PUT 更新即触发「合并导入 → 重导出」循环；过期写以 412 拒绝，由客户端按自身缓存重试。
- **诚实威胁模型**：局域网 http 明文通道暴露的只是 KDBX 密文，无库密码不可解密；同网段未配对设备被令牌认证挡在文件之外；残余风险（拿到密文做离线穷举）由库密码强度基线兜底——与 ADR 0010「码内不含密钥、保密性由主密码承载」是同一方法论。是否升级自签 HTTPS 列为待定项，以 KeePassium 实机对局域网 http 的接受度实测为准。

### 边界声明（对「无网络依赖」基线的修订）

本决策将项目网络边界从「无任何网络」修订为：**无云依赖、无后端、无互联网通信；设备间文件级传输允许，且仅限用户显式开启的局域网 WebDAV 通道**。其余网络行为仍然禁止。此修订不改变存储与加密架构（ADR 0004 / 0007 维持不变）。

## 影响

- **工程依赖**：新增 `kpasslib`（接入方式——直接 pub 依赖 vs fork vendor 入仓——随安全审计结论定）与 `shelf` 系纯 Dart 包（WebDAV 服务器）；均为纯 Dart，不引入平台插件，不触碰 `vaultly/platform` 通道与原生双端文件。
- **iOS 端角色变化**：日常查看由 KeePassium / Strongbox 承担；Vaultly iOS 应用保留不删（Codemagic 配置不动），本方案不阻塞既有 iOS 构建路径。
- **密钥纪律复核**：网络上只传 KDBX 密文；`otp` 字段随 KDBX 保护字段加密；WebDAV 令牌不落盘、不入日志；KeePass 库密码不在 Vaultly 侧存储；任何实现不得打印条目明文（规范第 4.4 节红线）。
- **测试策略**：字段映射往返单测（Vaultly→KDBX→Vaultly 等价性）；kpasslib 审计结论留档于变更记录；互操作以 KeePassXC 桌面版 + KeePassium 实机开箱验证（不自造解析数据）；WebDAV 服务器单测覆盖认证、ETag 并发拒写、锁库停服。
- **文档跟进**：features/0007 实现落地后回填验收标准并更新根 `README.md`；`interfaces/0001` 数据模型不变（互操作不新增内部模型）。
- **后续演进候选**：若长期全面拥抱 KeePass 生态，可将存储层转 KDBX 原生（届时另立新 ADR）；本 ADR 不预设该结论。
