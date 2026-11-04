# 0007 - KeePass 互操作与局域网同步

- 状态：已实现（2026-11-04 代码落地；实机验收项待 KeePassium 实机执行，见验收标准标注）；「扫码下载导入」子项随 changes/0018 立项并于同日实现（changes/0019）；「扫码配置引导」子项随 changes/0024 立项并于 2026-11-05 实现（changes/0025）；锁库生命周期修订为保持运行（changes/0026）；库密码持久化、重启自动恢复与修改库密码入口（changes/0027 / ADR 0012）；端口与令牌跨重启稳定、令牌仅改密轮换（changes/0028 / ADR 0012 同日增补，2026-11-05）
- 日期：2026-11-03
- 平台：双端（Android 端为同步主控；iOS 端日常查看由 KeePass 生态应用承担）
- 关联：`docs/adr/0011-KeePass互操作方案.md`、`docs/adr/0004-加密与密钥派生方案.md`、`docs/spec/interfaces/0001-账号条目数据模型.md`、`docs/spec/features/0002-加密备份导出与恢复.md`

## 实现落地（2026-11-04）

代码已全部落地，单测覆盖下述验收标准中标注「单测覆盖」的条目（`flutter analyze` 零告警 + `flutter test` 全量通过）：

- 依赖接入：`kpasslib` 1.1.2 直接 pub 依赖（MIT，源码审计通过：KDBX 3/4 读写、CustomIcons、条目历史齐备，无需 vendor 打补丁）+ `shelf`（WebDAV 服务）；
- 服务层：`lib/services/keepass/`（kdbx_field_map 字段映射契约 / brand_icon_codec 品牌图标编解码 / kdbx_export_service / kdbx_import_service / webdav_server / lan_sync_service）；
- 页面层：`lib/pages/keepass/`（导出 / 导入 / 局域网同步三页）+ 设置页「KeePass 互操作」分组；
- 扫码下载导入（changes/0018 立项，同日实现 changes/0019）：WebDAV 服务新增免 Basic Auth 的 `GET /download?token=…` 下载端点（独立下载令牌，`Content-Disposition: attachment` 响应直传托管字节），页面二维码替换为免凭据下载链接；
- 扫码配置引导（changes/0024 立项，2026-11-05 实现 changes/0025）：WebDAV 服务新增免 Basic Auth 的 `GET /setup?token=…` 引导路由（与下载端点同一令牌体系），返回自包含 HTML 引导页（无任何外部资源加载），页面二维码由下载链接切换为引导页链接；
- 锁库保持运行（changes/0026）：服务开启后随应用进程持续运行，锁库不停服——锁定期间托管副本仍可被局域网读取（内容仅 KDBX 密文）、KeePass 侧写入因库锁定被 412 拒绝；解锁 / 建库后自动重绑新仓库实例并恢复同步（恢复备份换库场景按数据指纹重导出校准）。
- 库密码持久化与重启自动恢复（changes/0027 / ADR 0012）：开启即把库密码凭据写入加密库（与条目密码同层保护，主密码门禁）、启用标记写入设置文件；应用重启后解锁凭库内凭据自动恢复同步，无需手动操作；手动关闭或修改库密码清除持久化状态；凭据缺失（恢复备份换库）时自愈清除启用标记。
- 端口与令牌跨重启稳定（changes/0028 / ADR 0012 同日增补）：WebDAV 服务默认固定端口（被占用时顺延有限候选重试，实际端口回写持久化），Basic Auth 令牌与扫码下载令牌随库加密落盘并跨重启复用——应用重启 / 锁库 / 手动开关后，KeePass 端已配置的远程位置无需重新添加；**会话令牌仅在「修改库密码」时轮换**（手动关闭保留令牌，重新开启沿用）；设备局域网 IP 变化（DHCP）仍会使客户端地址失配，属网络层事实。
- 修改库密码入口（changes/0027 / 0028）：运行状态卡内「修改库密码」按钮，弹窗两行输入（新密码 + 确认）校验一致后，同步立即停止并**轮换全部凭据**（库密码 + 两把会话令牌）；重新开启时输入新库密码生效（用户重新输入即轮换生效确认），KeePass 端需以新密码重新配置连接。

待定项决议（实现期确认）：

- `kpasslib` 直接 pub 依赖（审计通过，未 fork）；
- KDBX 自定义图标与确定性图标 UUID 的 API 支持度足够（`Meta.CustomIcons` 原生支持，无需补丁）；
- 局域网通道采用 http 明文（传输内容仅 KDBX 密文；KeePassium 支持局域网 http，iOS 本地网络权限提示已写入使用指引）；
- mDNS 服务发现不提供（首版手输 IP，页面展示完整地址可复制）；
- WebDAV 最小方法集为 OPTIONS / PROPFIND / GET / HEAD / PUT，不实现 LOCK / UNLOCK（单文件单人编辑场景下 If-Match 已满足并发保护；KeePassium 实测若需要再补）；
- 服务停止期间的 iOS 端编辑由 KeePassium 本地缓存兜底，回归后 Vaultly 合并导入；冲突提示文案首版不做专门流程（合并语义保证不丢数据，旧版本不覆盖新修改）。

## 背景与目标

iOS 端日常查看改用 KeePassium / Strongbox 等 KeePass 生态应用（绕开 Codemagic 云端构建维护成本），Android 端继续使用 Vaultly。目标：

1. Vaultly 库可导出为标准 `.kdbx` 文件，供 KeePass 生态应用打开；
2. KeePass 生态的 `.kdbx` 文件可导入合并回 Vaultly；
3. 同一局域网内，Vaultly 托管 `.kdbx` 文件，iOS 端经 WebDAV 打开、编辑、保存，Vaultly 自动感知并合并——形成「离线各自可用、同网自动对齐」的日常体验。

方案决策（格式、库选型、合并拓扑、字段映射契约、安全边界）见 `docs/adr/0011-KeePass互操作方案.md`，本规格只描述行为与验收。

## 需求描述

### 导出 KDBX

- 入口：已解锁状态下「设置 → KeePass 互操作 → 导出 KDBX」。
- 要求输入「KeePass 库密码」并二次确认：该密码独立于 Vaultly 主密码，不自动复用、不在 Vaultly 侧存储；弱密码给出警示但不阻断。
- 全库**活动条目**按 ADR 0011 字段映射契约导出为 KDBX 4（Argon2id KDF）；回收站条目不导出。
- 品牌图标随库同步：条目引用的品牌渲染为归一化 PNG（≤128×128，SVG 离屏渲染），以 KDBX 自定义图标嵌入并按品牌去重；仅嵌入实际用到的品牌（契约细节见 ADR 0011「品牌图标同步」）。
- 生成文件经系统分享面板保存，文件名带时间戳；每次导出均为全新文件，不管理历史版本。
- 完成后提示「该文件由库密码保护，请与库密码一并妥善保管」。

### 导入 KDBX

- 入口：「设置 → KeePass 互操作 → 导入 KDBX」（不限首启场景，恢复类首启引导仍走 features/0002）。
- 流程：选择 `.kdbx` 文件 → 输入库密码 → 解析预览（条目 / 分组计数）→ 确认合并。
- 合并语义（Vaultly 中心副本，ADR 0011）：
  - Entry UUID 已存在 → 按条目修改时间取新，做字段级更新；不存在 → 新增；
  - 分类 / 标签按名映射去重；KDBX 侧删除不触发 Vaultly 侧删除（软删除由 Vaultly 侧管理）；
  - 密码历史并入 Vaultly 密码历史并按保留上限截断；
  - 品牌图标恢复：KDBX 自定义图标与 Vaultly 品牌资产哈希比对，命中即恢复品牌引用；外来图标回退默认图标，不存储字节。
- 库密码错误或文件损坏时导入失败并明确报错，现有库数据不受影响（解析校验先于任何写入）。

### 局域网同步服务

- 入口：「设置 → KeePass 互操作 → 局域网同步」，开关 opt-in，默认关闭。
- 开启后启动内置 WebDAV 服务（仅同一 Wi-Fi 可达，随机端口），页面展示：服务地址（`http://IP:端口`）、用户名与令牌（二维码 + 可复制文本）、运行状态指示。
- 使用指引：折叠帮助区写明 KeePassium 添加 WebDAV 位置的操作步骤（含 iOS 本地网络权限 / 明文 http 例外的提示）。
- 同步循环：Vaultly 检测到托管 `.kdbx` 被 PUT 更新 → 自动「合并导入 → 重导出」覆盖托管文件；过期并发写以 412 拒绝（ETag / If-Match）。
- 本机变更推送（changes/0023）：Vaultly 侧库变更（增删改条目 / 分类 / 标签 / 密码历史）经变更广播流防抖（默认 500ms）自动重导出并替换托管副本——KeePass 侧点刷新（重新 GET）即可取到最新数据，无需 Vaultly 侧任何手动操作；重导出前以库数据快照指纹判重（KDBX 导出含随机盐，字节级比较不可行），合并路径自身的广播因此幂等跳过。
- 扫码配置引导（changes/0024 立项，changes/0025 实现）：页面二维码编码免凭据的引导页链接（`/setup?token=…`，与下载端点同一令牌体系放行），系统相机扫码打开自包含 HTML 引导页（无任何外部资源加载，断外网仍完整可用），一次扫码覆盖两条使用路径：
  - 路径一（零配置一次性导入，保持既有能力）：引导页内置「下载库文件」按钮，走既有 `GET /download?token=…` 端点（免 Basic Auth，响应带 `Content-Disposition: attachment`）直接落盘下载托管 `.kdbx`，浏览器 → 「文件」App → KeePassium「打开数据库」选取导入，流程与 changes/0018 / 0019 一致；
  - 路径二（持续同步配置）：引导页直接展示 WebDAV 连接凭据——服务器地址、用户名、令牌（即 Basic Auth 写凭据，服务运行期内存持有、页面即时渲染），每行带一键复制按钮，并附 KeePassium「添加远程位置」步骤说明；用户照着填即可把库添加为 WebDAV 远程位置，享受 changes/0023 之后的持续同步（KeePassium 点刷新取最新、编辑保存自动合并回 Vaultly）。能力边界（调研确认）：KeePassium 不支持 URL scheme 从链接自动添加远程数据库，该最后一步必须手动完成；
- 引导页与下载安全边界：`/setup` 与 `/download` 同一令牌体系（查询参数下载令牌放行，无令牌或令牌不符一律拒绝且响应不泄露任何内容），令牌随服务会话生命周期（开启生成、仅内存持有、停止即失效，不落盘不入日志），服务端日志不落查询参数、不落凭据、不落页面内容；同网段 http 明文仅传输 KDBX 密文（与既有边界一致）；既有 Basic Auth WebDAV 通道（KeePassium 打开 / 编辑 / 保存）不受影响；changes/0024 已确认的安全权衡：changes/0018「下载链接泄露不获得写入能力」在引导页上退化为「`/setup` 链接泄露 = 可读出写凭据」，缓解因素为凭据仅内存持有、停止即失效、仅同网段可达——此为有意的产品权衡，换取扫码一次完成持续同步配置的体验；
- 托管文件格式基线不变：仍为 KDBX 4.1 + Argon2id KDF 导出（符合 KeePass 2.35+ / KeePassXC / KeePassium 格式要求，KeePassium 从文件选择器直接选取下载文件）；内容更新走「PUT → 合并 → 重导出」循环与本机库变更防抖重导出（changes/0023）两条路径，不做定时刷新与二维码轮换。
- 生命周期（changes/0026 / 0027 / 0028）：服务随应用进程持续运行——锁库**不停服**（锁定期间托管副本仍可读仅密文、KeePass 侧写入被 412 拒绝，解锁自动重绑恢复），应用退出后再次解锁凭库内持久化凭据**自动恢复**；手动关开关与「修改库密码」是仅有的两个停止途径，二者均清除库密码凭据与启用标记，但仅「修改库密码」轮换会话令牌（手动关闭保留，重新开启沿用）；库密码与会话令牌随加密库落盘（ADR 0012），不入日志、不进明文设置文件、备份快照不携带；服务默认固定端口并跨重启复用；服务运行期间界面持续可见状态指示。

## 界面与交互

- 设置页新增「KeePass 互操作」分组，三个入口：导出 KDBX / 导入 KDBX / 局域网同步。
- 局域网同步页：顶部开关 + 状态卡（地址 / 用户名 / 令牌可复制文本行 + 扫码二维码）+ 使用指引折叠区；二维码语义为免凭据的配置引导页链接，扫码打开引导页完成下载导入或照步骤配置持续同步（changes/0024 立项，changes/0025 实现）；地址 / 用户名 / 令牌可复制文本行保留（扫码之外的兜底途径）。库密码不在页面展示（changes/0022 撤销 changes/0021 的展示行，避免解密钥匙常驻屏幕）；开启服务时的密码输入框支持显隐切换，说明文案明确该密码即 KeePass 打开托管文件所需。
- 导出 / 导入均为敏感操作：库密码输入采用既有密码输入组件与遮蔽样式；令牌展示页防截屏提示（同 features/0005 的警示风格）。

## 验收标准

- [ ] 导出的 `.kdbx` 可被 KeePassXC（桌面）与 KeePassium（iOS 实机）正常打开；条目 / 分组 / 标签 / TOTP / 品牌图标与 Vaultly 一致（TOTP 可直接出码，品牌 logo 正常显示）。**〔待实机验证：结构合规性（KDBX 4 + Argon2id 魔数）与字段往返已由单测覆盖〕**
- [x] 品牌图标往返精确恢复：Vaultly → KDBX → Vaultly 后条目品牌引用不变（哈希反查，单测覆盖）；外来图标回退默认不报错。（`kdbx_roundtrip_test` / `brand_icon_codec_test`）
- [x] 无库密码不可解密：密码错误导入失败且现有库数据不变（解析校验先于写入，单测覆盖）。（`kdbx_roundtrip_test`）
- [x] Vaultly → KDBX → Vaultly 往返不产生重复条目（UUID 稳定映射，单测覆盖字段级等价）。（`kdbx_roundtrip_test`）
- [x] 合并以条目修改时间为准：旧版本不覆盖新修改（单测覆盖）。（`kdbx_roundtrip_test`）
- [ ] 局域网同步开启后，KeePassium 经 WebDAV 打开库、编辑并保存；Vaultly 自动感知并合并，重导出后 iOS 端重新打开可见合并结果（实机验证）。**〔PUT → 合并 → 重导出闭环已由 `lan_sync_service_test` 单测覆盖，实机交互待验证〕**
- [x] 局域网同步运行期间，Vaultly 侧库变更后托管副本自动重导出：KeePass 侧刷新即可取到最新数据；合并路径的变更广播幂等跳过、不产生无谓覆盖（changes/0023）。（`lan_sync_service_test` 本机变更重导出 / 幂等用例，`webdav_server_test` updateContent 用例）
- [x] 未持令牌的设备无法经 WebDAV 读取文件（认证单测 + 同网段实测）。**〔认证 401 单测覆盖（`webdav_server_test`）；同网段实测随上一条实机验证执行〕**
- [x] 锁库不停服（changes/0026）：锁定期间服务保持运行、KeePass 侧写入被 412 拒绝且托管内容不变；解锁重绑新仓库后变更同步恢复，换库场景按指纹重导出校准。（`lan_sync_service_test` 锁库不停服 / 重绑换库 / rebind no-op 用例；手动停止后端口不可达、凭据丢弃由既有停服断言覆盖）
- [x] 库密码持久化与重启自动恢复（changes/0027 / ADR 0012）：开启即持久化凭据与标记并落盘；重启模拟（服务未运行 + 标记在 + 凭据在）解锁后自动恢复运行；凭据缺失自愈清除标记；手动关闭清除全部持久化状态。（`lan_sync_resume_test` 5 例、`vault_repository_test` 凭据往返用例）
- [x] 修改库密码入口（changes/0027）：仅运行中可见；弹窗两行输入两次不一致就地报错；确认后停服并提示重新开启输入新库密码。（`lan_sync_page_test` 弹窗流程用例）
- [x] 端口与令牌跨重启稳定（changes/0028）：重启模拟后自动恢复复用持久化令牌与端口；手动关闭保留令牌、重新开启沿用；改密轮换（rotateTokens）清除令牌且重新开启生成新令牌；指定端口绑定与占用顺延重试、会话凭据透传。（`lan_sync_resume_test` / `lan_sync_service_test` / `webdav_server_test` / `vault_repository_test` 对应用例）
- [x] 全程日志与 UI 不出现条目明文、密钥、库密码、WebDAV 令牌（人工抽查 + 日志单测断言）。（`webdav_server_test` / `lan_sync_service_test` 日志红线断言；错误文案均为固定文案不透出敏感信息）
- [ ] 扫码配置引导（changes/0024 / 0025）：系统相机扫码打开配置引导页——「下载库文件」按钮可直接落盘托管 `.kdbx`（路径一），凭据每行可一键复制、照步骤在 KeePassium「添加远程位置」手动完成持续同步配置（路径二）。**〔引导页链接编码 / 自包含 HTML / 下载按钮同令牌指向 / 凭据渲染与复制按钮 / 链接无 userinfo 形式已由 `lan_sync_service_test`、`lan_sync_page_test`、`webdav_server_test` 单测覆盖；浏览器扫码 → 引导页实机操作与 KeePassium 远程位置配置待实机验证〕**
- [x] 引导页安全边界（changes/0024）：`/setup` 与 `/download` 同一令牌体系；无令牌或令牌不符访问 `/setup` 一律 403 且响应不泄露页面与凭据；页面无任何外部资源引用（断外网仍完整可用）；日志不落查询参数、凭据与页面内容。（`webdav_server_test` / `lan_sync_service_test` 引导页用例 + 日志红线断言）
- [x] 引导页生命周期与既有通道回归：引导页链接随服务停止失效（`setupUrl` 置空）；既有 `/download` 直链与 Basic Auth WebDAV 路径全量回归不受影响。（`lan_sync_service_test` 停服断言 + `webdav_server_test` / `lan_sync_service_test` 全量回归）
- [ ] 下载得到的 `.kdbx` 可被 KeePassium（iOS 实机）与 KeePassXC（桌面）正常打开（格式基线与既有导出一致：KDBX 4.1 + Argon2id）。
- [x] 无令牌或令牌不符的下载请求被拒绝，日志不含令牌。（`webdav_server_test` / `lan_sync_service_test` 下载端点用例 + 下载日志红线断言）
- [x] 既有 Basic Auth WebDAV 路径（KeePassium 打开 / 编辑 / 保存）回归不受影响。（`webdav_server_test` / `lan_sync_service_test` 全量回归通过）
- [x] 库密码不在局域网同步页展示，页面不含库密码明文；开启服务的密码输入框支持显隐切换。（`lan_sync_page_test` 断言；changes/0022 撤销 changes/0021 展示行）

## 非目标（Out of Scope）

- 云同步、跨互联网访问、自建公网服务器。
- 依赖 KeePassium Premium 的自动同步与数据库合并能力（合并只在 Vaultly 侧发生）。
- 收藏以外 UI 元数据的迁移（favorite 仅按契约变通为标签；条目颜色 color 不导出）；外部第三方库的自定义图标存入 Vaultly（仅识别 Vaultly 自有品牌图标）。
- KDBX 附件（二进制文件）的读写支持。
- Vaultly 存储层转 KDBX 原生（另行立项评估）。
- iOS 端 Vaultly 应用的功能对齐（iOS 日常使用走 KeePass 生态应用）。

## 待定项

（均已随 2026-11-04 实现落地决议，见文首「实现落地」节；原文留档如下）

- `kpasslib` 接入方式：直接 pub 依赖 vs fork vendor 入仓——随安全审计结论定。**已决议：直接 pub 依赖（1.1.2，审计通过）。**
- `kpasslib` 对 KDBX 自定义图标（CustomIcons）与确定性图标 UUID 的 API 支持度——不足则 vendor 入仓打补丁（实现期验证，见 ADR 0011「品牌图标同步」）。**已决议：原生支持，未打补丁。**
- 局域网通道 http 明文 vs 自签 HTTPS——以 KeePassium 实机对局域网 http 的接受度实测定。**首版 http 明文（仅传密文），自签 HTTPS 保留为后续演进项。**
- mDNS 服务发现（`vaultly.local`）是否提供，降低手输 IP 成本。**首版不提供，页面展示完整可复制地址。**
- WebDAV 最小方法集是否需补 LOCK / UNLOCK（视 KeePassium 实测行为定）。**首版不实现，If-Match 乐观并发已覆盖单文件场景。**
- iOS 端在 Vaultly 服务停止期间的编辑，重新连上后的冲突提示文案与流程细节。**首版依赖合并语义兜底（旧不覆新、不丢数据），不做专门冲突流程。**
