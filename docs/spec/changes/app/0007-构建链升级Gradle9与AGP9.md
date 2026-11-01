# 0007 - 构建链升级：Gradle 9.3.1 + AGP 9.0.1

- 状态：已完成
- 日期：2026-11-01
- 类型：工程
- 关联：changes/0005（前次构建链修复）；无加密 / 存储决策变化，不涉及 ADR

## 变更内容

- `android/gradle/wrapper/gradle-wrapper.properties`：distributionUrl 由
  gradle-8.14.3-bin 升级为 **gradle-9.3.1-bin**（腾讯镜像源沿用），消除
  Flutter 3.47.9 的「Gradle < 9.1.0 即将停止支持」弃用警告。
- `android/settings.gradle.kts`：`com.android.application` 插件版本由 8.11.1
  升级为 **9.0.1**，消除「AGP < 9.0.1 即将停止支持」弃用警告。
- 版本选型依据：Gradle 9.3.1 为 Flutter 3.47.9 官方模板默认版本
  （`templateDefaultGradleVersion`），AGP 9.0.1 为 Flutter 校验逻辑推荐的
  最低 9.x 版本（要求 Gradle ≥ 9.1.0，满足）。
- 本机（不入仓库）配套：`~/.gradle/gradle.properties` 增加用户级代理配置
  （`org.gradle.jvmargs` 注入 daemon JVM，指向本机代理 127.0.0.1:7897），
  解决 Gradle JVM 直连 dl.google.com 时 JSSE TLS 握手被重置的问题。

## 变更原因

1. Flutter 3.47.9 对 Gradle 8.x / AGP 8.x 发出弃用预告，未来版本将停止支持，
   趁早升级避免被动。
2. 升级过程中发现本机网络对 dl.google.com 直连不稳定（JSSE TLS 握手随机被
   重置，curl 直连可过），须让 Gradle daemon 走本机代理才能稳定下载 AGP 9
   构件。

## 影响范围

- 仅构建链（wrapper / AGP 插件版本），Dart 代码、平台通道、数据格式零改动；
  `android.builtInKotlin=false` 沿用 Flutter 模板默认（外部 KGP 2.4.0），
  与 AGP 9 兼容。
- Gradle daemon 以新版本运行，首次构建需重新下载依赖（经代理）。

## 验证方式

- `flutter build apk --debug` 成功（约 30 秒），两条弃用警告均消失。
- 产物安装到 Android 模拟器（API 35）冷启动正常，深色主题与新引导页渲染无异常。
- 用户级代理配置删除后构建将回到直连不稳定状态，属预期（仅影响本机）。
