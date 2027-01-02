# 剪藏库 · Flutter 版

内容收藏 APP 的原生实现（Flutter：Android + iOS 共用一套 Dart 代码）。
对应设计与规格：`../应用开发/剪藏库-设计说明.html`、Ardot 画布「剪藏库 · 内容收藏 APP 设计稿」。

> **位置说明**：本工程位于 `F:\AISpace\WorkBuddy\clippings_app`，不在「应用开发」目录内。
> 原因：Android Gradle 拒绝包含非 ASCII 字符的项目路径（`应用开发` 是中文），构建会直接失败。
> 如需放回工作区，请用英文目录名，或建一个 junction 指过来。

---

## 快速获取安装包（CI 出包）

仓库：<https://github.com/stonemii/clippings-app.git>
每次推送到 `main`，GitHub Actions 会先跑静态分析与单元测试，通过后再构建 **Release APK** 并上传为产物。
安装包按 CPU 架构拆分（不再把三套架构塞进一个包）：`arm64-v8a` 约 17MB，`armeabi-v7a` 约 14MB。

**拿包两步**：
1. 打开 [Actions · Build APK](https://github.com/stonemii/clippings-app/actions/workflows/build.yml) → 点进最新一次运行（绿色勾）
2. 页面底部 **Artifacts** → 下载 `clippings-app-apk-<运行号>` → 解压出 `.apk` → 传到手机安装（优先装 `arm64-v8a`，装不上再试 `armeabi-v7a`）

打 tag 时附件名会跟随版本号（如 `clippings-app-1.5.0-arm64-v8a.apk`），日常推送则是 `clippings-app-<运行号>-arm64-v8a.apk`。

也可以直接调 API（公开仓库无需登录）：

```bash
curl -sL -o apk.zip "https://api.github.com/repos/stonemii/clippings-app/actions/artifacts/<artifact_id>/zip"
```

**手动重跑**：Actions → 左栏 *Build APK* → 右上 `Run workflow`。

**发版（自动建 Release）**：打 tag 推送即可，Release 里会附带 APK；同一 tag 重跑会覆盖同一个附件，不会堆一堆旧包。

```bash
git tag v1.1.0 && git push origin v1.1.0
```

**流水线做了什么**

| Job | 内容 |
|---|---|
| 静态分析 + 单元测试 | `flutter analyze` + `flutter test`（17 用例），不通过不进入构建 |
| 构建 Release APK | JDK 17 + Flutter 3.47.2 + Gradle 缓存 → `flutter build apk --release --split-per-abi --target-platform android-arm,android-arm64`（versionCode = 流水号 + 10000，且忽略 ABI 偏移，两个包完全一致，装备份不会误判降级）。按架构拆包后 arm64 约 17MB、armv7 约 14MB；此前 universal 包 49MB，其中 18MB 是模拟器专用的 x86_64 引擎 |
| 分享入口断言 | 用 `aapt2` 反解 APK 内 Manifest，逐个校验 `ACTION_SEND`、`SEND_MULTIPLE`、`text/plain`、`text/html`、`image/*`、FileProvider、`MainActivity`；缺任一项直接判失败 |

> 最后这个断言是刻意加的：光编译通过不代表「分享到剪藏库」真的能出现，只有成品 Manifest 里注册齐了才算数。

iOS 侧另有手动工作流 `.github/workflows/ios-verify.yml`（macOS runner，未签名模拟器构建）。它只验证编译，**不产出可安装的 ipa**——打 ipa 需要 Apple 开发者账号与证书。

---

## 1. 技术栈

| 项目 | 选择 | 说明 |
|---|---|---|
| 框架 | **Flutter 3.47 / Dart 3.13** | 一套代码双端，UI 与设计稿对齐 |
| 依赖 | **零三方包** | 只用 Flutter SDK + AndroidX；不引 sqflite / path_provider / image_picker |
| 存储 | 应用私有目录 + JSON | 原子写（tmp + rename）：`clips.json` / `tags.json` / `settings.json` |
| 分享接收 | 原生 `Intent` + `MethodChannel` | 自己写 Kotlin，无插件 |
| 导出 | 写文件 + FileProvider + `ACTION_SEND` | 生成 `.md` / `.txt` 并调起系统分享 |
| 主题 | `ThemeExtension` + `ThemeMode` | 浅色 / 深色 / 跟随系统，9 个 token 一一对应 |

## 2. 目录结构

```
clippings_app/
├── lib/
│   ├── main.dart              # 入口、主题、胶囊底部导航、分享落地
│   ├── theme.dart             # 设计 token（AppColors）+ ThemeData
│   ├── models.dart            # Clip / AppTag / TagCount / ClipGroup
│   ├── core.dart              # 纯逻辑：识别、检索、分组、导出、标签推荐
│   ├── store.dart             # JSON 持久化 + ChangeNotifier
│   ├── bridge.dart            # MethodChannel：私有目录 / 待处理分享 / 分享文件
│   ├── widgets.dart           # 卡片三态、chips、页头、空状态、提示
│   └── ui/                    # 8 个页面 + 设置
├── android/app/src/main/
│   ├── AndroidManifest.xml              # ACTION_SEND / SEND_MULTIPLE + FileProvider
│   ├── kotlin/.../MainActivity.kt       # 原生桥
│   └── res/xml/file_paths.xml
├── ios/                        # 待补 Share Extension（需 macOS）
└── test/core_test.dart         # 17 个纯逻辑用例
```

## 3. 运行与构建

```bash
cd F:\AISpace\WorkBuddy\APP_Dev\APP-ClippingsApp
flutter pub get
flutter run                     # 连真机 / 模拟器
flutter build apk --debug       # 产物 build/app/outputs/flutter-apk/app-debug.apk
```

**单元测试**（代理变量会劫持 flutter_tester 的本地连接，需清掉）：

```bash
env -u HTTP_PROXY -u HTTPS_PROXY -u http_proxy -u https_proxy flutter test
```

**静态分析**：`flutter analyze`（当前 0 error / 0 warning）。

**应用图标**：白底 + 三根并排的圆角竖条，像立着的三本书——深绿 `#2F6A54`、暖橙 `#D9822B`、藏蓝 `#35506B`。三色明度接近，视觉重心不会偏向任何一侧（早期版本把唯一的橙色放在最右，实机上看就是“没居中”）。条宽 68、间距 10、高 248、圆角 32。设计源在 `design/icon/`（512 / 1024 / 48px 预览），由 `tool/gen_icon.py` 几何绘制，4 倍超采样后 LANCZOS 缩放。

> 关键约束：所有内容必须落在自适应图标的安全圆内（108dp 画布中心 72dp 圆，换算到 512 逻辑约半径 170）。`design/icon/circle-preview.png` 是圆形裁切模拟图，改尺寸后先看这张——之前双字竖排字号放到 206，就是这样被圆形遮罩截断的。

改配色或造型后跑一次 `python tool/gen_icon.py`，会同时覆盖 `android/app/src/main/res/mipmap-*/ic_launcher.png`（传统图标）与 `ic_launcher_foreground.png`（Android 8+ 自适应图标前景，背景色 `#FFFFFF`）。

## 4. 功能对照（设计稿 8 屏）

| 屏 | 文件 | 已实现 |
|---|---|---|
| 01 内容列表 | `ui/home_page.dart` | 今天/昨天/更早分组、类型快筛、三态卡片、空状态、**左滑删除（带 5 秒撤销）**、悬浮「＋」 |
| 02 分享速存 | `ui/paste_page.dart` | 分享 → 自动识别 → 确认页 → 入库（Android 真机可用）；**标题自动抓取后可直接改，改过的不会被晚到的抓取结果覆盖** |
| 03 搜索 | `ui/search_page.dart` | 四字段检索、关键词高亮、类型筛选、未分类入口 |
| 04 标签 | `ui/tags_page.dart` | **全部标签用短胶囊流式排布（不再一行一个）**：名称+数量、点按筛选、长按重命名/删除、数量聚合、新建、**固定标签「已完成」不可改名删除**、**新标签只能在这里建** |
| 05 详情 / 编辑 | `ui/detail_page.dart`、`ui/edit_page.dart` | 查看正文与图片、**原文链接可点，直接调系统浏览器打开（没有浏览器时自动复制链接）**、**标签从已有标签里多选（不能直接新建）**、**标题 / 正文 / 原文链接 / 收藏时间 / 标签可二次编辑**、复制全文、删除 |
| 06 批量导出 | `ui/export_page.dart` | **日期与收藏是树形结构：点日期展开 / 收起当天的收藏（可多天同时展开），勾选框三态（全选 / 部分 / 未选）控制当天勾选**、**计数显示「已选 X / 共 Y 条」**、**全选所有日期**、**按标签筛选且可与日期叠加（严格相等，多标签为「任一」）**、**右上角「同步」菜单拆成「推送到远程 / 从远程更新到本地」；页头显示「最近同步：YYYY-MM-DD HH:MM」（没同步过显示「还没同步过」）**；拉取先比对差异（远程新增 / 内容不同 / 仅本地 / 一致）再让用户选「只补远程新增」或「用远程覆盖本地」**、**底部悬浮「导出 N 条」不用翻到底**、md/txt、**原文链接单列**、**含图片自动打包 zip**、时间分组、前 14 行预览 |
| 07 导出完成 | `ui/done_page.dart` | 文件名/大小/条数（含图片数）、再次分享 |
| 08 粘贴速存 | `ui/paste_page.dart`、`metadata.dart`、`MainActivity.kt` | **加号先弹「剪贴板新增 / 手动输入」两选项**、**选剪贴板即自动读取、不用再点一次**、三步条、自动识别、**分享进来的内容尽量拿全（EXTRA_TEXT/SUBJECT/TITLE/ClipData/文本数组/HTML 转纯文本）、开头 @用户名 不占标题、X 推文抓不到正文时不再编「@handle 的推文」当标题**、**手机 UA 抓不到时换桌面 UA 重试一次、x.com/t.co 再试爬虫 UA（Twitterbot，能拿到 SSR 的推文正文卡）、抓取失败在标题下方显示原因**、**标题可改**、**手动选标签且能顺手新建标签（给已有内容加标签仍只能选已有）**、手动兜底 |
| 09 云端备份 | `sync.dart`、`backup.dart`、`ui/settings_page.dart` | **按日期拆分：远端 `clippings/YYYY-MM-DD.json` 每天一个文件**（`buildDailySyncPayloads`，不含时间戳，内容没变的日期直接跳过；旧 `backup.json` 忽略）、**配置单独放 `clippings/config.json`（标签 + 白名单设置，不含 token；新建标签只改这一个文件，不用重推所有日期）**、**拉取逐文件+配置比对差异（新增/改动/仅本地/一致 + 标签增删/设置差异）再选合并或覆盖**、设置里弹窗填 owner/repo/branch/目录/token、导出页右上角「同步」一键触发、token 只存本机 settings.json、失败给出可读原因（401/403/404/422） |
| 设置 | `ui/settings_page.dart` | 主题、统计、**导出备份 / 导入备份**、分享说明、示例数据、清空 |

## 5. Android 分享接入

`AndroidManifest.xml` 已注册三段 `intent-filter`：

- `ACTION_SEND` + `text/plain` / `text/html` → 链接与文字
- `ACTION_SEND` + `image/*` → 单张图片
- `ACTION_SEND_MULTIPLE` + `image/*` → 多图（当前取第一张）

`MainActivity` 收到后暂存：文本走 `EXTRA_TEXT` / `EXTRA_SUBJECT`；图片用 `ContentResolver` 复制到 `filesDir/share_incoming/`（原 Uri 读权限会过期），再通过 `MethodChannel` 交给 Dart。

冷启动：Dart 启动后调 `takePendingShare()` 领取；热启动：原生 `onNewIntent` **只发一个 `onShare` 信号、不带内容**，Dart 收到信号再回调用 `takePendingShare()` 拉取。这样做是因为 Dart 侧 handler 尚未注册时 `invokeMethod` 会静默丢弃，分享就永久丢了；「暂存 + 通知」两边都安全。Dart 回到前台时也会补拉一次。

### launchMode 必须是 singleTask（重要）

Flutter 模板默认给的是 `launchMode="singleTop"` + `taskAffinity=""`，这对**分享接收类应用是有害的**：

- 从其他 APP 分享过来时，系统会带 `FLAG_ACTIVITY_NEW_TASK` 启动；
- 空的 `taskAffinity` 让每次都被当作新任务，`singleTop` 又只在同一任务栈内去重；
- 结果是从不同 APP 分享会开出**多个 Activity 实例 → 多个 Dart 引擎**，各自持有启动时读到的内存快照；
- 表现就是「明明存了 4 条只显示 2 条，全部杀掉重开又正常」——文件里其实是全的，只是某个实例在看过期快照。

现在改为 `launchMode="singleTask"` + `taskAffinity="com.stonemii.clippings"`：全程只有一个实例，新分享走 `onNewIntent`。另外 `ClipStore` 增加了 `reloadIfChanged()`，回前台时按 `clips.json` 的修改时间决定是否重载，作为兜底。

> 源 APP 若使用自绘分享面板（微信、抖音等），本应用不会出现在其分享列表——Android 生态限制，用「复制 → 粘贴速存」兜底。

## 6. iOS 部分（未完成）

`ios/` 目录已生成，但 **Share Extension 需要 macOS + Xcode 才能创建、编译和调试**，当前 Windows 环境无法完成。

在 Mac 上需要：

1. Xcode 打开 `ios/Runner.xcworkspace`，新增 Share Extension target；
2. 配置 `NSExtensionActivationRule`（WebURL / Text / Image）；
3. 主 App 与扩展启用同一 App Group，扩展把内容写进共享容器；
4. Dart 侧加一条读取分支（`MethodChannel` + `UserDefaults(suiteName:)`）；
5. 真机验证，或用 GitHub Actions macOS runner 构建。

数据模型与导出规则可直接复用 `core.dart` / `models.dart`。

## 7. 已知限制

- **iOS 分享入口未实现**（需 macOS，见上）。
- Flutter 内置 `Clipboard` 只支持文本，图片剪贴板待补（目前图片走系统分享）。
- 搜索历史仅本次会话内存，未持久化。
- 自动抓标题只读网页 `<head>` 里的 og 标签，不做正文提取；`og:image` 只记录地址、不下载封面（封面下载待做）。
- **不做翻译**：X app 里看到的中文是它客户端自己翻的，分享出来的链接**不携带翻译结果**；服务端返回的 og 文案始终是原文语言。要中文只能在抓取之后再调一次翻译服务（需要外部 API key），目前未接入，见第 18 节。
- CI 出的 APK 用**仓库内固定的 debug.keystore 签名**（`android/app/debug.keystore`，本地与 CI 同一把钥匙，证书 SHA-256 以 `0425e62a` 开头），以后各版可直接覆盖升级。历史版本用的是 CI runner 随机生成的 debug key，首次升级需要先卸载一次。
- CI 有签名指纹断言：签名一旦不是这把固定密钥，构建直接失败，避免"装不上新版"再次发生。
- **两个架构包的 versionCode 完全一致**（`force-version-code-ignoring-abi=true`，基数从 10000 起）：v1.5.1/v1.5.2 的 split 包曾带 ABI 偏移（arm64 = base+2000、armv7 = base+1000），换架构安装会被系统判成降级，部分 ROM 误报为「签名不一致」。现在两包版本号相同，可随意互装；CI 也加了断言，偏移一旦回来直接失败。
- 上架应用商店需自行配置正式签名与 `applicationId`。

## 8. 与 PWA 版本的关系

`../应用开发/clippings-app`（PWA）保留作 Web 版：数据模型、识别规则、导出格式一致，可互相参照。原生版解决了 PWA 的两个硬伤——iOS 无法进分享面板、Android 依赖浏览器安装。

## 9. 验证记录

- `flutter analyze`：0 error / 0 warning
- `flutter test`：**64/64 通过**（识别、检索、分组、导出、原文链接、zip 方案分支、ZIP 结构、解包与坏包拒绝、备份打包解析、合并覆盖判定、链接标题解析与社交站特判，另有 6 个存储层用例跑真实读写）
- 抓取链路真网络验证：`dart run tool/metadata_selftest.dart` 对真实推文页与普通站点各跑一次。X 推文 943ms 拿到正文标题（不是账号名），少数派 441ms 拿到站点标题
- 备份包跨实现校验：`dart run tool/backup_selftest.dart` 产出的包用 **Python `zipfile`** 打开，`testzip()` 无损坏、中文标题与图片字节都正确；反向用 Python 生成 **deflate** 压缩包，被本应用解包器成功解析
- `dart run tool/zip_selftest.dart` 生成真实压缩包，再用 **Python `zipfile`** 独立校验：`testzip()` 无损坏条目、两条目 CRC 正确、`extractall()` 目录树为 `clips-2026-11-11.md` + `images/img_1.jpg` —— 确认「别的软件真的打得开」
- `flutter build apk --release`：构建成功（47.9 MB）
- `aapt2` 反查 APK Manifest：`launchMode=2`（singleTask）、`taskAffinity=com.stonemii.clippings`、分享入口六项齐全
- **GitHub Actions**：run #1~#3 全绿，产物与 Release 见开头

## 10. 导出格式

| 情况 | 产物 | 说明 |
|---|---|---|
| 无图片，或关掉「包含图片」 | `clips-YYYY-MM-DD.md` / `.txt` | 单文件，直接分享 |
| 含图片且开关打开 | `clips-YYYY-MM-DD.zip` | 内含正文 + `images/` 目录，正文用相对路径 `![](images/xxx.jpg)` 引用 |

- **原文链接**：Markdown 与纯文本都单独输出一行 `原文：<url>`，Markdown 里标题本身也是可点链接。加这一行是因为不少编辑器不渲染标题里的链接语法，纯文本更是完全没有链接。
- **zip 是自己写的**：`lib/zip.dart` 只做 store（不压缩）+ CRC32，约 130 行，没有引入 `archive` 这类三方包。
- zip 内正文文件名固定、图片按 `images/<原名>` 存放，解压即用。

## 11. 为什么分享 x.com 只有链接，分享到微信却有标题和图片

不是本应用的 bug，是两件事的差别：

1. **分享 Intent 只带源 APP 愿意给的东西。** Android `ACTION_SEND` 里没有「标题」「封面」这类字段，只有 `EXTRA_TEXT` / `EXTRA_SUBJECT` / `EXTRA_STREAM`。X（Twitter）分享通常只塞一个裸 URL，所以到我们手里就只有链接。
2. **预览卡片是「接收方自己抓的」。** 微信显示标题和缩略图，是微信客户端收到链接后**自己去请求网页**，读 `<head>` 里的 Open Graph 标签（`og:title` / `og:image` / `og:description`）再画成卡片。谁抓谁有卡片，不抓就只有一条 URL。

要让本应用也显示标题，需要**自己加网页元数据抓取**（请求页面 → 解析 og 标签）。

**2026-11-12 实测更正**：我早前在本节写「X 页面依赖 JS 渲染且反爬，直抓 og 基本拿不到」——**这是错的，没验证就下了结论**。实测（带移动端 UA、普通 GET）结果：

```
GET https://x.com/elonmusk/status/2120589832963711162  → 200, 162KB, 0.7~0.9s
og:title        "X 上的 Elon Musk (@elonmusk)"          ← 只有账号名，没用
<title>         "X 上的 Elon Musk：“<推文正文>” / X"     ← 正文在这
og:description  "<推文正文>"                            ← 也可以用
```

所以 X **不需要 API、不需要登录、不需要跑 JS**，一次普通请求就能拿到正文。v1.3.0 起本应用已实现，实现方式见第 16 节。

## 12. 本轮变更（2026-11-11 第二轮）

1. 导出补原文链接（md 与 txt 都有独立行）
2. 含图片的导出改为 zip 打包，图片放包内并相对引用
3. 列表支持左滑删除，5 秒内可撤销（撤销窗口内先保留图片文件，超时才清理）
4. 加号改为先弹「从剪贴板新增 / 手动输入」两个选项
5. 修复多实例导致的数据不同步（singleTask + 暂存通知 + 回前台重载）
6. 单元测试从 17 个补到 24 个

## 13. 本轮变更（2026-11-11 第三轮）

1. **剪贴板自动读取**：选「从剪贴板新增」进页面就自动读一次，不用再点按钮。读不到就静默停在空状态（文案改为「没读到可识别的内容」，按钮改为「再读一次剪贴板」），不弹提示打扰。
2. **修复清空数据后重启又被补回来**：原来 `init()` 只要发现「列表为空」就种示例数据，把「用户主动清空」误判成「首次安装」。现在 `settings.json` 里记 `demoSeeded`，只有「没有内容」**且**「从未种过」才种（判定抽成 `core.shouldSeedDemo`）。清空时会把 `demoSeeded` 置 true 并落盘，所以重启后是干净的空状态。
   - **升级兼容**：`settings.json` 存在但没有 `demoSeeded` 字段时视为「已种过」（老版本安装），避免从旧版升级上来又被塞一次示例数据；全新安装时该文件不存在，仍会正常种一次。
3. 新增 `test/store_test.dart`：用临时目录 + mock 原生通道跑真实读写，覆盖「清空 → 重启不再补数据」「旧版设置文件升级不补数据」「清空后新增的内容重启仍在」「首次启动会种数据并落标记」。

## 14. 备份与恢复（v1.2.0）

### 用途

卸载重装、换手机，或想留一份离线副本时用。导出的是一个 `.zip`，自带全部内容与图片原图；导入后不联网、不依赖任何账号。

### 包结构

```
clippings-backup-YYYY-MM-DD.zip
├── manifest.json   # app 标识、schema 版本、导出时间、条数统计
├── clips.json      # 全部收藏（含标签与创建时间）
├── tags.json       # 全部标签与配色
└── images/         # 图片原文件，文件名与 clips 里的引用一致
```

### 两条路径

- **导出**：设置 → 备份与恢复 → 导出备份 → 走系统分享，可「保存到文件」、发微信 / 邮件，或直接传到电脑。
- **导入**：设置 → 备份与恢复 → 导入备份 → 系统文件选择器挑 `.zip`。
  - 本地只有示例数据或为空：直接覆盖，不再多问一步。
  - 本地已有真实内容：弹窗让你选 **覆盖**（清空后只留备份）或 **合并**（按 id 去重，同 id 以备份为准）。

### 几个刻意的取舍

- **不信任外部文件**：解包器拒绝 `..` 与绝对路径、限制条目数与解压后总大小、逐条校验 CRC。备份包来自用户手选的文件，一旦解析出错或包被恶意构造，最坏是手机内存被吃光或文件被写到别处。
- **只支持 store 与 deflate**：本应用生成的是 store（不压缩，生成快）；支持 deflate 是为了兼容「在电脑上被重新压缩过」的包。
- **备份不含设置**：主题等属于设备偏好，不做跨设备迁移，少一类出错来源。
- **导入后不再补示例数据**：导入会把 `demoSeeded` 置 true，避免下次启动又冒出示例内容。
- **零依赖**：zip 的写与读都自己实现（`lib/zip.dart`），没有引入 `archive` 之类的库。

## 15. 本轮变更（2026-11-12）

1. 新增**导出备份 / 导入备份**（设置页「备份与恢复」），一个 zip 自包含内容与图片。
2. `lib/zip.dart` 补上解包器：EOCD / 中央目录 / 本地头解析，CRC 校验，store 与 deflate 双支持，带路径穿越与体积防护。
3. 新增 `lib/backup.dart`：备份包格式、解析、合并去重与「是否只有示例数据」判定，全部纯函数。
4. 原生加 `pickBackupFile`：用 `ACTION_OPEN_DOCUMENT` 选文件并复制到私有目录，把「取消 / 文件超限 / 失败」三种结果分开返回。
5. 单元测试 31 → 47，新增 6 个存储层用例，含「导出 → 清空 → 导入」完整往返与图片一并恢复。

## 16. 链接标题抓取（v1.3.0）

### 为什么需要它

分享进来的只有 URL —— Android `ACTION_SEND` 里没有「标题」这种字段。标题是接收方自己去网页 `<head>` 里读的（微信就是这么做的）。不抓，用户看到的就只有一条光秃秃的链接。

### 怎么工作

1. 拿到 URL（X 分享出来的是 `t.co` 短链）
2. `HttpClient` 请求并自动跟重定向（最多 6 跳）；若对方用 `meta refresh` 跳转，再补一次请求
3. 只读前 160KB（og 标签都在 head 里，不必整页）
4. 解析 `og:title` / `og:description` / `og:image` / `<title>`，按规则挑标题
5. 把最终 URL 回写到草稿 —— **不要存 t.co 短链，它过一段时间就失效**

### 标题选择规则（这里有坑）

- **普通站点**：`og:title` 优先，没有就退到 `<title>`
- **X / Twitter**：`og:title` 只有「X 上的某人 (@handle)」，正文在 `<title>` 冒号后面，所以按域名单独分支；账号主页没有正文时用简介兜底
- **不能一刀切按冒号切**：普通标题也常带冒号（「React: 深入理解」会被砍成「深入理解」）。所以社交规则**只对 `x.com` / `twitter.com` 生效**，并有单测锁住这个行为
- **过滤平台占位文案**：受年龄限制或已删除的推文，X 会把「受年龄限制的成人内容。这些内容可能不适合18岁以下的用户。」写进 `og:description`，甚至 `og:title`。这类文案会被识别并丢弃（中英文都覆盖；只在 ≤120 字的短文本上判定，避免误伤正文里恰好含这些词的长文章），标题退回账号名 `X 上的某人 (@handle)`

### 代价与边界

- 需要 `INTERNET` 权限（release 包不会自动获得，必须显式声明，否则请求直接失败）
- 一次请求约 160KB / 0.4~1 秒；弱网有 10 秒超时
- 抓不到不影响保存，标题停在兜底文案，并给一句轻提示
- 可在「设置 → 分享接入 → 保存链接时自动获取标题」关闭；关掉后完全离线，行为回到 v1.2
- 封面只记地址不下载：`og:image` 指向站外资源，落地涉及存储管理与失效清理，留到下一步

## 17. 本轮变更（2026-11-12 第二轮）

1. 新增链接标题抓取 `lib/metadata.dart`：跟重定向（含 meta refresh）→ 读前 160KB → 解析 og 与 `<title>` → 挑标题
2. 社交站特判：X 的 `og:title` 只有账号名，正文从 `<title>` 冒号后取；只对 `x.com` / `twitter.com` 生效，避免截断普通标题
3. 抓到真实地址后回写草稿的 url / domain / source，不再保存会失效的 t.co 短链
4. `PasteDraft.url`、`domain` 改为可变；确认页显示「正在获取标题…」
5. `AndroidManifest` 显式声明 `INTERNET`；设置页加开关，默认开启、可关闭
6. 测试 47 → 64，新增真网络自检脚本 `tool/metadata_selftest.dart`
7. 更正第 11 节的错误结论（曾断言 X 抓不到 og，实测可以）

## 18. 关于「自动翻译成中文」（未实现，待定）

### 硬事实

X app 里看到的中文，是 **X 客户端自己调翻译服务**渲染在界面上的。分享出来的链接**不包含任何翻译结果**；我们抓到的 `og:title` / `og:description` 永远是原文语言——实测带 `Accept-Language: zh-CN` 只会让 X 本地化界面文案（如「X 上的」），正文仍是英文。

也就是说：**做不到「和 X app 里看到的一模一样」**，任何方案都是我们自己再翻一次。

### 可选方案

| 方案 | 效果 | 代价 |
|---|---|---|
| A. 不翻译 | 显示原文 | 无 |
| B. 抓取后调翻译 API（百度 / 腾讯 / 有道） | 标题 + 摘要自动中文 | 需 API key；有免费额度但超量收费；文本会发给第三方 |
| C. 抓取后调大模型 API（DeepSeek 等） | 质量更好，还能顺带压缩摘要 | 需 key；每次 1~3 秒；按量计费 |
| D. 只翻标题，正文留原文 | 折中，最省钱 | 同上 |
| E. 详情页「翻译」按钮，点了才翻 | 按需触发，最省 | 同上；多一步操作 |

### 建议

如果要做，选 **E + D**：默认不联网翻译，详情页给一个「译成中文」按钮，只翻标题和摘要。理由：多数推文扫一眼标题就知道要不要留，没必要每条都烧一次调用；而且翻译要把文本发给第三方，按需触发更透明。

**前提是需要你提供翻译服务的 API key**，我不会自己去注册或往里写。

## 19. 本轮变更（2026-11-15）

1. **修复**：分享受年龄限制 / 已删除的 X 推文时，标题会变成「受年龄限制的成人内容。这些内容可能不适合18岁以下的用户。」——这是 X 塞进 `og:description` 的提示语，不是正文。现已在标题与摘要两处都过滤
2. 过滤覆盖中英文（age-restricted / adult content / 内容不可用 / 已被删除 等），且只在 ≤120 字的短文本上判定，避免误伤正文里恰好含这些词的长文章
3. 过滤后没有可用信息时，标题退回账号名 `X 上的某人 (@handle)`，而不是留一条警告语
4. 测试 64 → 70
