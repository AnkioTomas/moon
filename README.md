<p align="center">
  <img src="logo.png" width="160" alt="月读 Logo">
</p>

<h1 align="center">月读 · Moon</h1>

<p align="center">
  <strong>把 KOReader 变成真正属于你的阅读系统</strong>
</p>

<p align="center">
  <a href="https://moon.ankio.net"><img alt="官网文档" src="https://img.shields.io/badge/文档-moon.ankio.net-1565C0?style=flat-square"></a>
  <a href="https://moon-store.ankio.net/"><img alt="月读市场" src="https://img.shields.io/badge/市场-moon--store.ankio.net-7B1FA2?style=flat-square"></a>
  <a href="https://github.com/AnkioTomas/moon/releases/latest"><img alt="最新版本" src="https://img.shields.io/github/v/release/AnkioTomas/moon?display_name=tag&sort=semver&style=flat-square"></a>
  <a href="https://github.com/AnkioTomas/moon/releases"><img alt="下载量" src="https://img.shields.io/github/downloads/AnkioTomas/moon/total?style=flat-square"></a>
  <a href="LICENSE"><img alt="GPL-3.0 许可证" src="https://img.shields.io/github/license/AnkioTomas/moon?style=flat-square"></a>
  <a href="https://koreader.rocks/"><img alt="KOReader 插件" src="https://img.shields.io/badge/KOReader-plugin-222222?style=flat-square"></a>
</p>

<p align="center">
  <a href="https://moon.ankio.net/manual/start"><strong>从这里开始</strong></a> ·
  <a href="https://moon-store.ankio.net/"><strong>月读市场</strong></a> ·
  <a href="https://moon.ankio.net/jailbreak"><strong>Kindle 越狱</strong></a> ·
  <a href="https://moon.ankio.net/manual"><strong>用户手册</strong></a> ·
  <a href="https://moon.ankio.net/develop"><strong>开发文档</strong></a>
</p>

<p align="center">
  <img src="screenshots/home.png" width="48%" alt="月读首页">
  <img src="screenshots/reader.png" width="48%" alt="阅读页">
</p>

月读是装在 [KOReader](https://koreader.rocks/) 上的阅读插件。它不替换阅读器，而是补上书房桌面：多来源的书放进同一个书架，进度和笔记先记在本机，有网再同步。

按钮怎么点、每一项设置在哪，都写在官网，配了截图，照着做就行：

**[打开月读文档 moon.ankio.net](https://moon.ankio.net)**

## 它能做什么

| | |
|---|---|
| 桌面 | [首页组件](https://moon.ankio.net/manual/desktop/bar/home)自己拼，多页可翻；[书架](https://moon.ankio.net/manual/desktop/pages/shelf)按作者、系列、分类找书；[订阅](https://moon.ankio.net/manual/desktop/pages/subscribe) RSS、网页和公众号 |
| 书源 | 本地目录、WebDAV、[Kavita、Legado、BookOrbit 等](https://moon.ankio.net/manual/library/sources)，还有 [Z-Library](https://moon.ankio.net/manual/desktop/pages/zlib) 和 [OPDS](https://moon.ankio.net/manual/desktop/pages/opds) 书城；官方平台书源以第三方插件提供 |
| 排版 | [排版混搭](https://moon.ankio.net/manual/reader/ui/typeset)、[竖排](https://moon.ankio.net/manual/reader/ui/vertical)、[仿生阅读](https://moon.ankio.net/manual/reader/ui/bionic)；[重新排版](https://moon.ankio.net/manual/reader/ui/reflow)给乱掉的 TXT、MOBI 重建目录和段落；直接打开 [AZW3](https://moon.ankio.net/manual/reader/ui/azw3) |
| 阅读 | [快捷面板](https://moon.ankio.net/manual/reader/ui/panel)、上下栏、侧栏、翻页动画、段评；[划词](https://moon.ankio.net/manual/reader/lookup/lookup)查词典、翻译、百科，[扫描版 PDF 也能选字](https://moon.ankio.net/manual/reader/lookup/ocr) |
| 辅助 | [AI 解释与问书](https://moon.ankio.net/manual/reader/smart/ai)、[X-Ray 人物表](https://moon.ankio.net/manual/reader/smart/xray)、[整书双语](https://moon.ankio.net/manual/reader/smart/translate)、[生僻字注音与英文生词释义](https://moon.ankio.net/manual/reader/lookup/rare) |
| 记录 | [阅读统计](https://moon.ankio.net/manual/desktop/pages/insight)、[年度回顾](https://moon.ankio.net/manual/desktop/pages/rewind)、[书摘图片](https://moon.ankio.net/manual/reader/lookup/share)、[全书笔记导出](https://moon.ankio.net/manual/system/connect/notes) |
| 设备 | [组合锁屏](https://moon.ankio.net/manual/security/lockscreen)、[自动夜间与亮度](https://moon.ankio.net/manual/appearance/nightmode)、[中文输入法](https://moon.ankio.net/manual/system/local/ime)、[电脑浏览器远程管理](https://moon.ankio.net/manual/system/connect/remote)、[WebDAV 多设备同步](https://moon.ankio.net/manual/library/moon-sync) |

每个功能的开关、默认值和操作步骤在[用户手册](https://moon.ankio.net/manual)。数据源各自能同步什么，见[数据源](https://moon.ankio.net/manual/library/sources)。

<p align="center">
  <img src="screenshots/library.png" width="32%" alt="图书馆">
  <img src="screenshots/detail.png" width="32%" alt="书籍详情">
  <img src="screenshots/stats_overview.png" width="32%" alt="阅读统计">
</p>

<p align="center">
  <img src="screenshots/reader_panel.png" width="32%" alt="阅读快捷面板">
  <img src="screenshots/ai_explain.png" width="32%" alt="划词后的 AI 解释">
  <img src="screenshots/xray.png" width="32%" alt="X-Ray 人物卡片">
</p>

<p align="center">
  <img src="screenshots/rare.png" width="32%" alt="生僻字注音">
  <img src="screenshots/lock_receipt.png" width="32%" alt="小票样式的锁屏">
  <img src="screenshots/lock_stats.png" width="32%" alt="阅读统计锁屏">
</p>

<p align="center">
  <img src="screenshots/remote_index.png" width="97%" alt="电脑浏览器里的远程管理">
</p>

截图里的书和阅读数据是示例。

## 安装

需要 KOReader **2026.07** 或更高。Kindle 要先越狱并装好 KOReader，按[越狱指南](https://moon.ankio.net/jailbreak)做。

1. 从 [Releases](https://github.com/AnkioTomas/moon/releases/latest) 下载最新的 `book.koplugin-*.zip`，解压出 `book.koplugin` 文件夹。
2. 把它放进 KOReader 的 `plugins/`。文件夹名必须是 `book.koplugin`，不能改名，也不能多套一层。
3. 重启 KOReader，从菜单打开 **月读**。

各设备的 `plugins` 在哪、解压多套一层怎么办、怎么确认装上了，见[安装](https://moon.ankio.net/manual/start/install)。装好后按[快速开始](https://moon.ankio.net/manual/start/quickstart)导入本地书或登录一个书源。

之后升级：在月读里打开 **设置 → 我的设备**，点 **版本**。说明见[插件更新](https://moon.ankio.net/manual/device/update)。

> 功能还在改。升级前保留设备上的 `.moon/` 数据目录。微信读书等官方平台书源已拆到第三方插件，需自行安装并重新登录。

## 月读市场

书源插件、KOReader 扩展、墨水屏字体、月华主题，以及 Kindle 越狱向导，都在 **[moon-store.ankio.net](https://moon-store.ankio.net/)**。

- 网站：浏览、搜索、看 README、下载字体 / 主题，或走越狱向导。
- 阅读器：**设置 → 设备 → 插件市场**，一键安装到本机（目录与网站同源）。说明见[插件市场](https://moon.ankio.net/manual/device/marketplace)。

微信读书等书源优先从市场装，不必再手动拷 zip。清单见[第三方书源插件](https://moon.ankio.net/manual/library/sources/plugins)。

## 可选插件

这些不是月读本体，不装也能读书。优先在[月读市场](https://moon-store.ankio.net/)或阅读器插件市场里装；装进同一个 `plugins/` 后，月读里会多出入口。

| 插件 | 做什么 |
|---|---|
| [翻页器](https://github.com/AnkioTomas/ko-pageturner) | 蓝牙翻页器的手势和想法选择 |
| [小黑屋](https://github.com/AnkioTomas/ko-adarkroom) | 《A Dark Room》中文移植 |
| [阿页的阁楼](https://github.com/AnkioTomas/ko-paper-sprite) | 书签纸灵 |
| [游戏合集](https://github.com/AnkioTomas/ko-games) | 28 个离线小游戏 |

怎么玩见[游戏](https://moon.ankio.net/manual/games)。

## 给开发者

交付物是 `book.koplugin/`。主体是 Lua；解压、加解密、图像处理和字形识别里耗时的部分用 C 写，源码在 `book.koplugin/native/`。编好的动态库不进 git，克隆后要先编译：

```bash
tools/build_native.sh --only=osx   # 编本机用的库；Linux 上换成 --only=linux
./tests/run.sh                     # 离线测试，需要 luajit 和仓库根的 koreader/（见开发文档）
```

要装到设备上，编出对应平台的库再打包：

```bash
tools/build_native.sh              # 编本机工具链支持的全部平台，缺工具的会跳过
tools/package.sh                   # 输出 book.koplugin.zip，需要 luajit、rsync、zip
```

| 目标平台 | `--only=` | 需要 |
|---|---|---|
| Kindle、Kobo 等 Linux 设备 | `linux` | Android NDK（CI 用 r27c），用它的 clang 交叉编译 |
| Android | `android` | Android NDK |
| Windows | `windows` | mingw-w64 |
| macOS | `osx` | Xcode 命令行工具，只能在 macOS 上编 |
| iOS | `ios` | Xcode，只能在 macOS 上编 |

NDK 从 `ANDROID_NDK_HOME` 或 Android SDK 目录里找。缺动态库时插件仍能启动，多数功能改用较慢的 Lua 实现；但 RSA 没有 Lua 实现，依赖它的第三方书源会用不了。所以别直接拷源码到设备上用，普通用户请下载 [Releases](https://github.com/AnkioTomas/moon/releases/latest) 里的包，各平台的库都已编好。

环境、模拟器、架构和怎么写书源，见[开发文档](https://moon.ankio.net/develop)。月读服务（网页书库）是另一个仓库：[AnkioTomas/book](https://github.com/AnkioTomas/book)。

## 许可证

[GNU GPLv3](LICENSE)。感谢 [LINUX DO](https://linux.do/) 社区。
