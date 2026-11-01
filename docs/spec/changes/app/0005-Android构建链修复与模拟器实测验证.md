# 0005 - Android 构建链修复与模拟器实测验证

- 状态：已完成
- 日期：2026-11-01
- 类型：缺陷修复 / 工程
- 关联：`docs/spec/changes/0004-MVP功能实现落地与规格回填.md`、`docs/spec/features/0001-账号管理.md`

## 变更内容

在 Android 模拟器（Pixel 6 AVD，Android 15 / API 35）上首次对 Vaultly 执行真实构建、安装与主链路实测。构建过程中修复了以下阻断项：

1. **Gradle 版本过低**：工程 wrapper 为 Gradle 8.13，Flutter 3.47 要求 ≥ 8.14.0 → `android/gradle/wrapper/gradle-wrapper.properties` 升级为 8.14.3（腾讯镜像源）。
2. **AGP 版本过低**：AGP 8.9.1 低于 Flutter 3.47 要求的最低 8.11.1 → `android/settings.gradle.kts` 升级为 8.11.1。
3. **缺失 `androidx.biometric` 依赖**：`MainActivity.kt` 使用 BiometricPrompt / BiometricManager 但 `app/build.gradle.kts` 无 dependencies 块 → 新增 `androidx.biometric:biometric:1.1.0`。
4. **`MainActivity.kt` 缺 `javax.crypto.SecretKey` import**（源码级编译错误）。
5. **缺失启动图标资源**：manifest 引用 `@mipmap/ic_launcher` 但 res 下无任何 mipmap 资源 → 新增自适应图标（`mipmap-anydpi-v26/ic_launcher.xml` + 白色盾形前景 vector + 主题蓝背景色），minSdk 26 下自适应图标覆盖全部支持版本，无需二进制 PNG。
6. **编辑页小缺陷**：密码生成器填入后强度条不刷新（`_passwordController.value` 赋值未触发重建）→ 包裹 `setState`。

## 变更原因

完成 spec 验收需要应用可构建、可运行；这是该工程第一次走通完整的 Android 构建与安装（此前仅有代码与单测）。

## 影响范围

- `android/gradle/wrapper/gradle-wrapper.properties`、`android/settings.gradle.kts`、`android/app/build.gradle.kts`、`android/app/src/main/kotlin/com/vaultly/app/MainActivity.kt`、新增三个图标资源文件。
- `lib/pages/entry/entry_edit_page.dart`（强度条刷新）。
- 不涉及加密实现与平台通道协议变更。

## 验证方式

模拟器（emulator-5554，Android 15）实测主链路，全程截图存于 `.zcode/screenshots/`：

- 引导页 → 主密码创建库（Argon2id 建库 + 确认告知 + 「从加密备份恢复」入口可见）
- 新增条目：密码生成器对话框（长度滑块可调、字符集可选、填入生效）、TOTP 密钥校验、TOTP 参数行（SHA1/6位/30秒）、强度条「强度良好」
- 列表：条目颜色自动预设、TOTP 标记
- 详情页：密码默认遮蔽 + 显隐切换、TOTP 动态验证码实时计算且随 30 秒周期轮转（738191 → 947798）
- 软删除确认 → 回收站 → 恢复 → 条目回列表
- 搜索「chatgpt」命中
- 杀进程重启 → 「Vaultly 已锁定」→ 主密码解锁 → 条目与数据完整（验证加密库文件落盘后重载链路）

未在模拟器自动化验证（由单测覆盖）：备份导出/恢复的系统 SAF 对话框流程、CSV 导入的文件选择器流程、生物识别（需在模拟器注册指纹）。
