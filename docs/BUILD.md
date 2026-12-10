# 构建说明

## 环境

| 项 | 要求 |
|---|---|
| Flutter | 3.27.x（Dart 3.6+） |
| JDK | 17 或 21（AGP 8.7 支持范围内） |
| Android SDK | platform 34/35、build-tools 34.0.0、minSdk 24 |
| Gradle | 用仓库自带 wrapper（8.9）；首次构建会自行下载 |
| 设备 | arm64-v8a 真机（Android 7.0+） |

## 命令

```bash
cd app
flutter pub get
flutter analyze          # 期望 0 error
flutter test             # 单测
flutter build apk --release --target-platform android-arm64
```

产物：`app/build/app/outputs/flutter-apk/app-release.apk`。

## 常见问题

- **Gradle 卡在下载**：给 Gradle 配代理，或预置本地 Gradle 发行版后改
  `android/gradle/wrapper/gradle-wrapper.properties` 的 `distributionUrl`。
- **`SDK location not found`**：在 `app/android/local.properties` 写
  `sdk.dir=/path/to/android-sdk`（该文件已被 gitignore）。
- **release 包能装但一跑就崩**：多为 R8 收掉了反射用到的符号；本项目已避免关键路径反射，
  若自己加了反射，记得配 keep 规则。
- **Shizuku 授权成功但执行报 EACCES**：检查 cwd 是否落在 App 私有目录，shell 对它没有 x 权限。
