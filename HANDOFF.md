# 交接说明（新会话先读这一份）

> 更新时间：2026-12-25
> 当前 main：`54a921345dab73633ecf3d1decb061a42a4df913`（1.11.4，2026-12-17）
> 最新版本：**1.11.4（55）** · Bundle ID `com.dmj654.privatereader` · 显示名「私阅读」

## 一分钟现状

- 项目：**私阅读 PrivateReader**，个人自用的 iOS 小说 / 漫画阅读器。本地文件（TXT / EPUB / CBZ / PDF）+ 在线书源（Legado、Venera JS 源）双通道；数据全在手机上，无账号、无后端。
- 系统：iOS 16.0+，iPhone / iPad。
- 仓库：<https://github.com/dmj654/privatereader-v2>（public，默认分支 `main`）。
- 最新构建：GitHub Actions，`ipa.yml` run `49967910369` 成功；ReaderCore 334 项测试（4 skipped）+ App 4 项 + UI 3 项全部通过，`BUILD SUCCEEDED`。
- 已交付产物：`PrivateReader-1.11.4-unsigned.ipa`（7,898,836 字节，SHA-256 `404d0c92ed402493657e2bf082dbafc770d6de128a4a470f6890262281de62e9`），未签名，用户自行侧载；**尚未收到真机验收回复**。
- App 图标：黑白「图书」风（黑底、白色打开的书），`App/Assets.xcassets/AppIcon.appiconset/icon-1024.png` 是 1024×1024 全幅图，无圆角、无白边（系统会自动切圆角）。

## 工作方式与硬约束（先看这节）

1. **开发机是 Windows，没有 Xcode / Swift**。不要尝试在本机编译或跑测试；唯一可靠的验证方式是推上 GitHub 后跑 Actions。本机有 `python` + PIL，可用来改图、解包 IPA 做校验。
2. **`gh` CLI 已登录账号 `dmj654`**，具备 repo / workflow 权限。`gh api`、`gh workflow run`、`gh run download` 都可用；`git` 走 https 偶尔 `Connection reset` 或超时，优先用 `gh`。
3. **Actions 额度有限**（仓库 `ci.yml` 注释里写过之前烧完过一次）。`ci.yml` 只在手动触发，平时不要动它；改完代码只需触发一次 `ipa.yml`（它本身就包含全部测试 + 编译 + 打包）。不要每次小改都连跑多次。
4. **本地旧 checkout 不可信**：Windows 上 `C:\Users\36097\Desktop\豆` 的 git HEAD 停在 1.11.1（`d400b38f`，有未提交改动）；1.11.2–1.11.4 是直接通过 GitHub API 提交到远程 `main` 的，没有回写本地 git 历史。已核对：该目录工作区内容与远程 main 只差 `Info.plist`（旧版本号）和 `AppIcon`（旧图标），**没有未发布的源码**。新会话请重新 clone 或直接用 GitHub API 读远程 main，**不要**拿本地旧 git 历史 commit 后 push，更不要 force push。
   - 建议第一步：`gh repo clone dmj654/privatereader-v2`；或 `gh api repos/dmj654/privatereader-v2/contents/<path>?ref=main -H "Accept: application/vnd.github.raw"`。
5. **只用本地系统语音（`AVSpeechSynthesizer`）**，不联网、不上传正文；不加账号 / 后端 / 云 TTS。
6. 发版必须同步递增 `App/Info.plist` 里的 `CFBundleShortVersionString`（当前 `1.11.4`）和 `CFBundleVersion`（当前 `55`），否则无法区分安装包。
7. 用户用未签名 IPA 侧载安装。交付时提醒：**不要卸载重装，以免本地书库 / 进度丢失**。

## 发布 / 构建流程（每次发版照做）

1. 改代码：推荐在最新 main 上改（本地 clone 后 commit + push，或沿用 GitHub API 方式：用当前 main 的 tree 作 `base_tree`，创建 blob → tree → commit → PATCH ref）。
2. 升版本：`App/Info.plist` → 例如 `1.11.4 / 55` 改成 `1.11.5 / 56`。
3. 触发构建：
   ```bash
   gh workflow run ipa.yml --ref main --repo dmj654/privatereader-v2
   ```
   `ipa.yml` 也可由 `v*` tag 触发；流程是：ReaderCore 单元测试 → XcodeGen 生成工程 → App 单测 → iOS 模拟器 UI 测试 → 编译 arm64 真机包（不签名）→ 打包未签名 IPA → 上传 artifact `PrivateReader-unsigned-ipa`。单次约 20–30 分钟。若 runner 排队太久被 `cancelled`，用 `gh run rerun <run-id> --repo dmj654/privatereader-v2 --failed` 重试。
4. 查看状态：
   ```bash
   gh run list --repo dmj654/privatereader-v2 --workflow ipa.yml --limit 3 --json databaseId,status,conclusion,headSha
   gh run view <run-id> --repo dmj654/privatereader-v2 --json status,conclusion,jobs
   gh run view <run-id> --repo dmj654/privatereader-v2 --log > _build<版本>.log
   ```
5. 下载并改名交付：
   ```bash
   gh run download <run-id> --repo dmj654/privatereader-v2 -n PrivateReader-unsigned-ipa -D _artifact
   # 产物是 _artifact/PrivateReader-unsigned.ipa，另存为 PrivateReader-<版本>-unsigned.ipa
   ```
6. 校验（python zipfile 即可）：
   - `Payload/PrivateReader.app/Info.plist`：`CFBundleIdentifier == com.dmj654.privatereader`、`CFBundleShortVersionString / CFBundleVersion` 对上新版本、`UIDeviceFamily` 含 iPhone/iPad；
   - `Payload/PrivateReader.app/PrivateReader` 是 arm64（Mach-O 魔数 `cffaedfe`，cputype `0x0100000c`）；
   - `Payload/PrivateReader.app/AppIcon60x60@2x.png` 等图标文件存在。
7. 用 `present_files` 交付 IPA；回复里写清版本、测试数、文件大小、SHA-256。
8. 纯文档改动不需要触发构建；但 `App/Info.plist` 或源码改动后必须跑一次 `ipa.yml` 验证。

## 工程结构

- `ReaderCore/`：纯 Swift 逻辑层（SwiftPM，可 `swift test --package-path ReaderCore`）
  - `Speech/`：`SentenceSplitter.swift`（分句）、`SpeechStartLocator.swift`（当前页开头定位）、`SpeechChunker.swift`（1.11.4 新增：多句拼块）
  - `SourceEngine/`：`LegadoSource.swift` / `LegadoParser.swift` / `RuleRunner.swift`、`LegadoJSEngine.swift`、`VeneraRuntime.swift`（Venera JS 书源运行时 + `Resources/venera_init.js`）、`VeneraImportService.swift`、`VeneraIDMatch.swift`、`SourceClient.swift`、`SourceCookieStore.swift`、`SourceHealthChecker.swift`、`SourceHealthSnapshot.swift`、`SourceRepository.swift`、`SearchCoordinator.swift`、`Purifier.swift` 等
  - `Storage/`：`OnlineBookService.swift`、`OnlineLibrary.swift`、`OnlineReadingService.swift`、`BackupService.swift`、`SandboxPaths.swift`、`CoverStore.swift`、`StorageService.swift`、`UpdateChecker.swift`
  - `Reader/`：分页 `Paginator.swift`、进度 `ProgressMath.swift` / `ReadingPositionStore.swift`、`ChapterProvider.swift`、`ComicPageStore.swift` 等
  - `Import/`：`TxtParser.swift`、`EpubParser.swift`、`CbzParser.swift`、`PdfParser.swift`、`ImportService.swift` 等
  - `Library/`、`Data/`（`AppDatabase.swift`、`Models.swift`、`Repositories.swift`）
- `App/`：SwiftUI 界面层（`project.yml` 用 XcodeGen 生成工程）
  - `App/Features/Reader/`：`NovelReaderView.swift`、`NovelReaderViewModel.swift`、`SpeechEngine.swift`、`SpeechPanel.swift`、`ReaderTextView.swift`、`SourceSwitchSheet.swift`、`PurifierRuleStore.swift` 等
  - `App/Features/Reader/Comic/`：`OnlineComicView.swift`、`ComicReaderView.swift`、`StripReader.swift`、`ComicPanel.swift` 等
  - `App/Features/Sources/`：书源管理 / 导入；`Settings/`：备份（`BackupView.swift`）、设置、存储、统计；`Shelf/`、`Search/`、`Discover/`、`Detail/`、`Home/`
  - `App/AppEnvironment.swift`：依赖装配入口；`App/PrivateReaderApp.swift`：App 入口
  - `App/Assets.xcassets/AppIcon.appiconset/icon-1024.png`：App 图标（单张 1024×1024，universal）
  - `App/PrivacyInfo.xcprivacy`：隐私清单
- `AppTests/`：`SearchViewModelTests.swift`；`AppUITests/`：`PrivateReaderUITests.swift`
- `.github/workflows/`：`ipa.yml`（测试 + arm64 编译 + 未签名 IPA，手动 / `v*` tag）、`ci.yml`（仅手动，省额度）、`live-probe.yml`、`ping.yml`
- 根目录文档：`HANDOFF.md`（本文件）、`README.md`、`PRD.md`、`DEVPLAN.md`、`STATUS.md`（早期日志，停在 v1.6.2，仅作历史参考）、`PrivateReader-可用小说源-3个.json`

## 听书（1.11.4 重点，当前最需要真机确认）

1.11.4 针对「每一句与每一句连接不自然」做了改造，核心是**多句拼成一条 utterance 连续朗读**：

- `ReaderCore/Sources/ReaderCore/Speech/SpeechChunker.swift`
  - `SpeechChunk { text, firstIndex, lastIndex, sentenceOffsets }`（`sentenceOffsets` 是每条句子的 UTF-16 偏移，用来把朗读进度映射回句子下标）
  - `SpeechChunker.chunk(in:sentences:from:maxLength:)`：从 `from` 起连续拼 2–4 句；`defaultMaxLength = 240`（UTF-16）；文本直接切原章节（保留段落换行）；攒够半块后遇到新的自然段优先收尾。
- `App/Features/Reader/NovelReaderViewModel.swift`
  - 新增 `speechChunk` 状态，以及 `makeSpeechChunk(startingAt:)`、`currentSentenceChunkText()`、`advanceSpeechChunk(respectsManualMove:)`、`syncSpeechProgress(utf16Offset:)`
  - `prepareSpeech` / `currentSpeechText` 返回整块文本；`advanceSpeechText` / `rewindSpeechText` 仍是单句（手动切句）
  - `endSpeech` / 换源 / 下一章会清理块
- `App/Features/Reader/NovelReaderView.swift`
  - `wireSpeechCallbacks` 中绑定 `engine.onSpeakProgress` → `model.syncSpeechProgress(utf16Offset:)`
  - `engine.onFinishUtterance` → `model.advanceSpeechChunk()`
- `App/Features/Reader/SpeechEngine.swift`
  - 新增 `onSpeakProgress` 回调；`willSpeakRangeOfSpeechString` 节流从 0.5s 降到 0.25s，并上报当前 UTF-16 偏移
  - `postUtteranceDelay` 从 0.04 改为 0；新 utterance 启动时重置进度节流时间
  - 原有：`AVAudioSession` `.playback` + `.spokenAudio`、静音保活循环、锁屏 Now Playing / 远程控制、看门狗（启动约 2s / 进度约 6s）、`recoverFromStall()` 重建 synthesizer（最多 3 次）
- 测试：`ReaderCore/Tests/ReaderCoreTests/SpeechTests.swift` 新增 8 条 `SpeechChunkerTests`（总计 ReaderCore 334 项 / 4 skipped）。

**注意**：听感、高亮跟随、自动翻页、锁屏控制都无法在 CI 验证，改动后要明确告诉用户「待真机听 / 待真机验收」。

潜在后续（等真机反馈再决定）：块与块之间仍有一次 utterance 切换（可能仍有轻微停顿）；`recoverFromStall()` 会重念整块（最多约 240 字）；如果仍有不自然，可考虑预排队下一块或调整 `maxLength`。

## 版本近况（新 → 旧）

- **1.11.4 / 55**（2026-12-17）：听书按多句连续朗读，改善句间衔接（见上节）。
- **1.11.3 / 54**（2026-12-02）：AppIcon 换成 iOS「图书」App 的黑白版（黑底白色打开的书，无圆角白边）。用户明确纠正过「不是图片是图书」，别做成「照片」风车图标。
- **1.11.2**（2026-12-02）：修复初始化阶段静态方法调用；修复在线缓存串源、漫画切话竞态与缓存错目录；修复换源 / 刷新目录复用旧缓存；备份恢复改为下次启动原子替换。
- **1.11.1**（2026-12-02）：漫画 ID 书源输入时显示下拉（`IDSourcePickerSheet` / `Comic`）；UI 测试同步更新。
- **1.11.0**（2026-12-01）：Legado JS 规则引擎；Cookie jar 与 Venera 漫画图片请求头；规则语法补全。
- **1.9.10**（2026-12-01）：搜索翻页 / 性能 / 加密 / 深度检测优化。
- **1.9.9**（2026-11-30）：听书引擎九项优化（增量高亮、状态节流、看门狗、中断恢复等）。
- **1.9.8**（2026-11-30）：Venera 死循环看门狗、检测批次竞态、翻页失败提示、隐私清单、App 单元测试目标。
- **1.9.7**（2026-11-30）：深度检测验正文 / 首图、搜索与发现翻页、Venera JS 超时取消、Legado JS 规则显式报错、性能优化、重试任务与进度、无障碍 / 深色 / 横屏等十项。
- **1.9.4–1.9.6**（2026-11-28）：混合编号直达（`idMatch` 动态写法）、深度检测分阶段超时与多样本、批量检测入口与状态恢复、书源批量管理。
- **1.7.x**（2026-11-26 ~ 27）：Venera JavaScript 源运行时接入（搜索 / 导入 / 阅读全链路）；三个可用小说源；导入入口按类型严格分流；自动阅读、正文净化、小说发现页、长按净化规则、源分类与漫画菜单。
- 更早的 M0–M4 历史见 `STATUS.md`（只记到 v1.6.2）。

## 下一步 / 待真机验收

1. **1.11.4 听书真机验证**：句间 / 段间衔接是否自然；句内高亮是否逐句推进；自动翻页是否跟随；手动上一句 / 下一句、锁屏切句、暂停恢复是否正常。
2. **1.11.3 图标**：装 1.11.4 后确认桌面图标是否已是黑白图书（若还是旧图标，重启桌面或重新安装）。
3. 1.9.10 时曾说要列「未优化项」，没有记录到仓库；需要时重新问用户或看代码再定。
4. 新需求优先问清是小说还是漫画、本地还是在线书源，再动手。

## 用户偏好 & 背景

- 自用工具，重实用；对版本交付要求：说明版本号、改动点、测试结果、SHA-256。
- 设计审美：安静、私密、极简黑白；图标曾让用户在 A/B 两案里选，用户两案都认可，最终指定「iOS 自带图书 App 图标变黑白」并已内置。
- 阅读器偏好本地优先；听书只用系统语音，不联网不上传正文。
- 用户是中文交流，交付物 / 回复都用中文，步骤要能照着做。

## 常见坑

- **Xcode 资源里的 PNG 是 CgBI**：用 PIL 直接打开 IPA 里的图标会报 `broken data stream`；需要先解 CgBI（去掉 CgBI chunk、raw deflate 解压、做 BGRA / unfilter）才能看。检查 IPA 是否包含图标只看文件是否存在即可；要换图标改 `icon-1024.png` 源文件。
- **本地旧 git 仓库**：不要 `git push -f`；不要以为本地 HEAD 是 1.11.4。以 `gh api .../commits/main` 为准。
- **GitHub API 更新 main**：先取当前 `refs/heads/main` 的 commit → 以其 tree 作为 `base_tree`，只替换要改的文件 → 创建 commit → `PATCH git/refs/heads/main`（不要 `force`）。
- **CI 排队**：之前出现过 macOS runner 排队 15 分钟后任务被 cancelled；先看 `gh run list` 是否 `cancelled`，如果是就 `gh run rerun <id> --failed`，不必重复 `workflow run`。
- **`App/Info.plist` 版本号**：每次发版必须改；CI 产物文件名本身是 `PrivateReader-unsigned.ipa`，要用版本号重命名后交付。
- **不要卸载重装**：用户本地书库存在 App 沙盒里，卸载会丢；升级覆盖安装即可。

## 新对话开场白（可直接粘贴）

> 请先读 GitHub 仓库 dmj654/privatereader-v2 的 `HANDOFF.md`（`gh api repos/dmj654/privatereader-v2/contents/HANDOFF.md?ref=main -H "Accept: application/vnd.github.raw"`），按里面的流程继续开发 PrivateReader。我的电脑是 Windows，没有 Xcode，构建走 GitHub Actions 的 `ipa.yml`。