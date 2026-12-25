# 私阅读 PrivateReader

个人自用的 iOS 小说 / 漫画阅读器。本地文件 + 在线书源双通道，数据全在手机上，无账号、无后端。

- Bundle ID：`com.dmj654.privatereader`（桌面显示名「私阅读」）
- 最低系统：iOS 16.0（iPhone / iPad）
- 当前版本：**1.11.4（55）**

## 文档

| 文件 | 内容 |
|---|---|
| `HANDOFF.md` | **当前进度与交接说明（新会话先读这一份）**：现状、构建流程、结构、坑 |
| `PRD.md` | 产品需求：范围、数据、验收标准 |
| `DEVPLAN.md` | 开发计划：13 个里程碑、86 张任务卡 |
| `STATUS.md` | 早期里程碑日志（记录到 v1.6.2，历史参考） |
| `design/` | 页面结构与视觉设计稿（HTML，浏览器直接打开） |

## 构建与出包

Windows 开发机没有 Xcode，**测试与打包都走 GitHub Actions**：

```bash
gh workflow run ipa.yml --ref main --repo dmj654/privatereader-v2
gh run download <run-id> --repo dmj654/privatereader-v2 -n PrivateReader-unsigned-ipa -D _artifact
```

`ipa.yml` 会依次跑 ReaderCore 单测、App 单测、模拟器 UI 测试、arm64 真机编译，产出未签名 `PrivateReader-unsigned.ipa`。详见 `HANDOFF.md`。

本地 macOS 环境（备选）：

- macOS + Xcode 15+
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)：`brew install xcodegen`
- 首次：`xcodegen generate` 生成 `PrivateReader.xcodeproj`，然后打开

## 测试

```bash
# 纯逻辑层（快，不依赖模拟器）
swift test --package-path ReaderCore

# App 编译检查
xcodebuild -project PrivateReader.xcodeproj -scheme PrivateReader \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

## 结构

```
ReaderCore/     纯 Swift 逻辑层（解析、规则引擎、数据、备份、分句/听书分块），可 swift test
App/            SwiftUI 界面层
.github/workflows/  ipa.yml（出未签名 IPA）、ci.yml（仅手动）等
project.yml     XcodeGen 配置
```