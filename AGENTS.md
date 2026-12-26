# AGENTS.md

KOReader 插件「月读」：Lua（LuaJIT）+ C（`book.koplugin/native/`，热路径与 RSA）。唯一交付物是 `book.koplugin/`。C 动态库**不入库**：本地先跑 `tools/build_native.sh`，Release 由 CI 编译打包。除 RSA 外缺库都回退 Lua。

你是代码审查者，不是美化器：找设计缺陷、删不必要复杂度、保护兼容性、最小改动解决真实问题。垃圾就直说哪里垃圾、怎么改——只批技术。

优先：消除特殊情况 > 加判断；改数据结构 > 堆分支；删除 > 新增。已有行为默认是契约。不为「以后可能用到」加抽象。Talk is cheap. Show me the code.

---

## 硬性约束

- **没有用户在当次对话里的明确要求，禁止擅自 `git commit` / `git push` / 打 tag / 发布。** 改完跑测试就停；「修 issue」不等于允许提交。
- 任务结束或需要用户交互时，用 MCP `notify.send_notification` 推一条：`channel=claude`，title 带「月读」。同一件事只发一次；中间步骤 / 纯问答不发。

---

## Kindle 硬件

连不上就用模拟器。KOReader `/mnt/us/koreader`，数据 `/mnt/us/koreader/.moon`。无 rsync，用 tar 走 ssh；`ssh root@<IP> -p 2222`（无密码）。

**设备 IP 不写死。** 每次要连真机前必须先和用户确认当前 IP（或用户主动给出），禁止沿用历史对话 / 记忆里的地址直接 ssh。确认后再替换下面命令里的 `<IP>`。

- 推插件：`COPYFILE_DISABLE=1 tar -C book.koplugin -cf - . | ssh -p 2222 root@<IP> 'tar -C /mnt/us/koreader/plugins/book.koplugin -xf -'`（只推改过的就把 `.` 换成文件列表）
- 重启：`tools/kindle_restart.sh`（约 40s；设备日志 `/tmp/ko_restart.log`）。**禁止直接 `killall reader.lua`**：Kindle 上 KOReader 不处理 SIGTERM，开着书时未落盘进度 / sidecar 会丢。
- 日志：`ssh -p 2222 root@<IP> 'tail -n 200 /mnt/us/koreader/.moon/book.log'`（崩溃看 `crash.log`）

---

## 命令

- 测试：`./tests/run.sh`（先编本机 native，否则 codec / 锁屏 spec 失败）；单测 `./tests/run.sh tests/book/content_spec.lua`
- 模拟器：`./run.sh`（需本机 `koreader/`）；`./run.sh --watch` 监视 `book.koplugin/` 免构建重启
- native：`tools/build_native.sh`（`--only=osx,linux,...` / `--require-all`）。产物 `book.koplugin/native/**/*.{so,dylib,dll}`，git 忽略，Release CI 分平台编进包
- 静态诊断（仓库根，路径必须绝对）：`lua-language-server --check="$PWD" --configpath="$PWD/.luarc.json" --checklevel=Warning`（约 2 分钟，提交前 0 条）

---

## 模拟器驱动

不靠鼠标：塞轮询脚本，外面投递 Lua 进主循环。

1. 装驱动：`cp tools/emu_driver.lua koreader/koreader-emulator-*/koreader/patches/2-zz-emu-driver.lua`，重启模拟器。**唯一允许往 `koreader/` 放的东西，用完删掉**；用户正开着模拟器时先问再重启。
2. 执行：`tools/emu.sh '<lua>'`（首行 `OK`/`ERR`）。`UIManager` 等不是全局，自己 `require`。
3. 截图：`tools/emu.sh --shot <名>` → `/tmp/moon-shots/<名>.png`（先整屏标脏再截）。
4. 优先调代码入口，坐标点按只作兜底（逻辑 540×720，截图像素 1080×1440）：桌面 `widget.name == "book_desktop"`；`desk:switchTab(...)`；设置 `require("desktop.pages.setting.overlay").open(desk, page)`；手势 `D.tap`/`D.hold`/`D.swipe`；锁屏卡死 `require("ui/screensaver"):close()` + `Event:new("Resume")`。
5. `config/` 是真实数据：截图前遮路径/账号/城市；禁止改数据的操作（标已读、推进度、增删书、登出、删首页组件不加回）。

---

## 目录边界（git 忽略，勿改勿提交）

- `koreader/`：本机 KOReader 克隆，仅供 require / 模拟器，内部一律不改
- `config/`：模拟器数据软链（真实数据）。测试不写这里；只读构建产物（`config/libs/*`、`config/common/dkjson.lua`）可
- `test/`：离线测试沙箱（`KO_HOME`），可随时 `rm -rf`
- `.env`、`.idea/`、`*.iml`：忽略

---

## 测试（tests/）

自研零依赖 runner（`tests/run.lua`，LuaJIT）。

- stub 只补碰到的 KOReader 模块（`tests/support/stubs.lua`），不要整树 stub
- 异步用 `Stubs.flush()` 冲刷
- 数据目录一律经 `tests/support/config.lua`，禁止手写模拟器/`config/` 路径
- 文件按 `tests/<模块镜像>/xxx_spec.lua` 与 `book.koplugin/` 镜像
- 0 断言判失败；每个 spec 前恢复环境基线
- 断言库见 `tests/support/assert.lua` 头注释；主题弹窗用 `tests/support/theme_stubs.lua`，Modal 离线用 `modal_stub.lua`

---

## 核心准则：本地优先

- 本地 sqlite / 本地文件是唯一真相；远端只是同步对象。用户操作先本地生效，再同步收敛。禁止「先改远端、成功后才改本地」。
- 删除三段式（所有源一致）：① 清本地缓存（`Store.markDeleted` → `purgeBookFiles`）；② 书库墓碑 `deleted=1, sync_status=0`；③ 同步确认后才 `BookDB.remove`。入口本身不发网络请求。收口在 `SourceBase:deleteBookAsync`；源只清自己的内存缓存，禁止覆盖这段分支。
- 操作必须离线可用：离线写库 + 标脏即成功。本质要网的（未缓存下载、书城、AI、ankio.net）离线立即失败，不挂悬挂回调。联网用 `isConnected`，**禁止 `isOnline`**（同步 DNS，卡 UI）。

---

## 架构约定

### 对象与模块

- 有状态 / 生命周期 → `Foo.__index` + `Foo.new` / `:new`，方法冒号
- 无状态变换（`utils/text`、mapper、`*_db`、`l10n`）→ 模块函数，禁止加 `new()`
- 异步可取消：`Job.run` → `job:cancel()`；HTTP / 源 Async → `{ cancel }`。禁止再发明统一 Handle
- 模块级 `_job` / `live` / `abortAll` 视为缺陷：句柄挂拥有者实例上，取消只杀那一条
- 禁止 Service / Manager / Factory / Adapter 等纯转发层
- 禁止臆造 API；禁止 `goto`；未用参数写 `_name`（裸 `_` 是 gettext）
- 模块头 `--[[-- ... @module ... --]]`；参数 `---@param`
- 类型桩仅 `book.koplugin/types/`（无业务、无运行时）；业务 `---@class` 写在拥有模块顶
- JSON 编解码走 `utils/json.lua`（KOReader 自带的 rapidjson，只收严格 JSON，键序固定），禁止直接用 `json` / `dkjson` / `rapidjson` 编解码；空数组用 `require("rapidjson").array()`
- 文字处理走 `utils/text.lua`，图片魔数走 `utils/image.lua`，禁止业务里再写一份

### 目录与 require

- 按目录名 require（`require("features")`、`require("store." .. id)`）；`main.lua` 补 `<plugin>/?/init.lua`
- 禁止 `xxx.init`（会双载）。例外：`reader/`、`book/` **禁止建 `init.lua`**（`require("reader")` 会撞 KOReader 根 `reader.lua`）

### feature 边界

- `features/` 之外不得依赖 `features/*`（静态/延迟 require、拼路径、`package.loaded`、feature 名字符串都不行）
- 下层要上层能力：只在 `utils/extension.lua` 的 `POINTS` 声明通用挂点（`desktop.*` / `topbar.*` / `quickpanel.*` / `setting.*` / `reader.*` / `highlight.*` / `note.*` / `sync.*`）；`Ext.list` / `Ext.call`·`Ext.last` / `Ext.emit`；未声明挂点直接报错
- 新增挂点 = `POINTS` 一行 + 下层取用 + spec；禁止为某 feature 开专用挂点
- `Features.load()` 按 `features/init.lua` 的 `list` 顺序 require；约定文件经 `Features.scan`：`setting.lua` → `setting.entries`，`topbar.lua` → `topbar.items`，`panel.lua`、`events.lua` 同理；`list` 只管生命周期与 KOReader 事件顺序
- 钩子 `onCreate`/`onSuspend`/`onResume`/`onExit` 可选，参数只有 `plugin`（分侧看 `plugin.ui.document`，禁止拿 `plugin.desktop` 分侧）
- 事件写模块 `events` 表，禁止往插件实例挂 `onXxx`
- feature 设置 / 配置：`setting.lua` 的 `defaults`/`keys`，读写 `utils.settings.get/save("features.<name>")`；核心同规则，落盘 `settings/<末段>.lua`；`utils/settings.lua` 只做框架
- 属于某 feature 的 panel / topbar 项只能写在它自己的约定文件；核心禁止 require feature
- `features/demo/` 是模板（打包剔除）；实现细节看各 `features/<name>/` 与 `_meta.lua`，**不要把 feature 百科写进本文件**
- `tests/feature_boundary_spec.lua` 扫边界

### 入口隔离与 UI

- 插件拥有的入口用 `Guard.call` / `Guard.wrap`；绘制用 `Guard.paint`（抛错一次该 label 本进程停画）。业务内部禁止用 Guard 兜底
- 独立窗口一律主题 `Modal`（全屏 `mask=false`）；唯一例外是桌面自己 guard
- 有主题版的控件一律 `ui/themes/widgets/*`；只保留布局原语、底层 TextWidget、借用的 Menu / DictQuickLookup / VirtualKeyboard、原生补丁、`ko_version.lua`

### 元信息与源

- 每个 feature / 内置源必有 `_meta.lua`（`tests/meta_spec.lua` 强制）。源 `abilities`（展示）≠ `capabilities()`（运行时）
- 多数据源走 `source/base.lua` + `source/registry.lua`。宿主 `source/` 只放框架 + `local`/`kindle` + 阅文共享；在线源在 `source/<id>/`；第三方 `ext.<name>`
- 源外不 require 源目录其它文件、不读源私有字段。源顶部禁止 require KOReader UI（函数内延迟加载）
- 源无插件生命周期钩子。脏行：main 在 init/唤醒/联网且 `isConnected` 时对有脏且已配置的源调 `pushDirty()`（入队，只推本源）。业务事件由持有属主源的调用方直接 `source:onEvent(...)`，禁止 plugin 级转发
- 书架/统计同步归 `desktop/sync.lua`；统计时机源自决
- 内置源 kavita / bookorbit：`source/<id>/`，`BUILTIN` 登记；跨源领域在 `book/`（禁止 `book/init.lua`）
- 第三方扩展（`moon_source.lua`）：`api` + 可选 **`moon = "X.Y.Z"`**（依赖的月读最低版本）。用到新版才有的 API 必须写；当前月读更旧则拒绝加载 / 市场安装并提示更新，避免 `module not found`。契约与示例：`examples/moonsource-demo.koplugin/moon_source.lua`；比较在 `utils/version.lua`
- 书城：`store/zlib/`、`store/opds/`（**不是** BookSource；门面 `listStoreAsync`/`installAsync`）。详情按 `book.source_id` → `store.<id>`，禁止 `source_id == "zlib"` 分支
- ankio.net：`online/`（不是 BookSource / feature）。谁用谁 `ensure()`；UI 只读 `current()` / `imagePath()`；禁止调用方强制刷新；禁止 main 启动一股脑全拉

### 后台任务

- `workers/tasks.lua`：`kind` 为 `download` / `sync` / `cache` / `online` / `ai` / `convert`。`ai`/`convert` 不占执行权。同类并行、异类互斥；`key` 唯一；`restartable` 睡醒/断网放回 waiting
- 用户任务入口 `workers/ui/task_dialog.start`。不能转后台的不入队，用主题 `ProgressDialog`（不可取消）
- 关书推进度/笔记/统计等静默小请求**不入队**；例外：`SourceBase:pushDirty`。队列不持久化，断点靠业务落盘

### 生命周期命名

- 设备/插件级 = KOReader 事件名（`onCreate`/`onSuspend`/`onResume`/`onNetworkConnected`/`onExit`）
- 桌面视图级 = `activate`/`deactivate`/`destroy`（组件钩子 `onActivate`/…）

### 阅读与身份

- 编排在 `reader/session.lua`；源实例跟身份走（`identity.source`），禁止 `registry.current()` 操作旧书
- 身份：`book/store.lua` **物理路径精确查库**（章节 → `chapters`；整书 → `books.path`）。`.moon` 内未中拒开；外当 local 登记
- 衍生版与原书同身份，notes 只存原书坐标；收口 `reader/session/derived_note.lua`
- 进度冲突：`book/progress.lua` 会话内只问一次；关书 progress/notes/stats 一律 `dirty_only`
- 目录缓存：有就用；开书/格式过期/剩余章 ≤ 阈值时后台静默刷；`Toc.allowRefresh` 节流
- 统计自采：`reader/session/stats.lua` → 属主源上报；不依赖 KOReader 统计插件
- 页内标记统一 `reader/page_marks.lua`；功能只登记图层，禁止自挂 view module
- 核心文件补丁：`patch/manager.lua`；备份目录跟 `definition.name`

### sqlite

- `utils/db.lua` 只提供连接/事务/建表登记，不认识业务表
- 禁止在 `workers.job` 子进程碰库（唯一例外只读 `features/ime/opencc.sqlite3`）
- 表模块与使用方同目录、顶层自登记；禁止再建 `db/` 目录
- 表模块只写自己的 SQL；跨表在调用方事务里直接调对方模块；feature 表经 `Event.emit` 订 `book_identity_changed` / `book_removed`
- 参数化查询强制；批量写外包一层 `DB.transaction`

---

## 版本与发布

- 版本文件：`book.koplugin/bookversion.lua`（故意不叫 `version.lua`）
- `v*` tag → CI 注入版本、编 native、打 zip；`extensions/*.koplugin` 另打
- `demo/` 打包剔除；业务禁止 require `demo.*`
- 提交：conventional commits + `:emoji:` 前缀（`:sparkles:` / `:bug:` / `:recycle:` …）
- native 动态库不入库；Release 分 `native-linux`（android/linux/windows）与 `native-darwin`（osx/ios），合并进包

---

## 国际化

- 源字符串即简体中文。宿主 `l10n/zh_TW.lua` / `l10n/en.lua` 只收核心共享文案
- 书源专属译文：`source/<id>/l10n/{en,zh_TW}.lua`，`require("l10n").get("source.<id>")`；不合并进全局 gettext
- 新核心 UI：`gettext`；新模块顶部 `require("l10n").apply()`（书源 `get` 已自动加载核心词典）
