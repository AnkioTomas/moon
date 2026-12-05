--[[--
核心扩展点注册表：下层（桌面、顶栏、设置树、阅读器、划词菜单、会话）声明通用挂点，
上层（features/、第三方）往里登记实现。下层只按挂点名取用，不知道谁登记、也不写任何 feature 名。

挂点名一律以下层自己的命名空间开头（desktop.* / modal.* / topbar.* / setting.* / reader.* / highlight.* / note.* / web.*），
完整清单与各项形状见下方 `POINTS`；登记未声明的挂点直接报错，防止拼错名静默失效。

    Ext.add("desktop.activated", function(desktop) ... end)   -- 追加一项
    for _idx, fn in ipairs(Ext.list("desktop.activated")) do ... end
    Ext.call("quickpanel.show", "desktop")                     -- 单一提供者：取最后登记的那项调用
    Ext.emit("reader.ready", plugin)                           -- 逐项调用（经 ui.guard 隔离）

@module koplugin.book.utils.extension
--]]

local Ext = {}

--- 已声明的挂点：名字 → 说明。新增挂点 = 在这里加一行，并在下层取用处写清形状。
Ext.POINTS = {
    ["desktop.tabs"] = "底栏页签 { id, text, icon, after?, enabled():bool, create?(opts):page, tap?(desktop, rect, cell_id?), cells?(room):{id,text,icon}[]|nil（按屏宽剩余空格数换成多个格子，nil = 仍是一格） }",
    ["desktop.backdrop"] = "单一提供者：桌面背景 { content(page, tab), tabbar(bar, tab), plain_tabbar(tab) -> boolean（底栏未选中格文字不变灰）, translucent_tabbar(tab) -> boolean（选中格底色半透明）, wrap(w, h, child, tab) -> widget, skip_page_bg(tab) -> boolean（壁纸已铺好时不再画会被盖住的页面底色） }（tab 为当前页签 id；透底 / 垫在三层之下）",
    ["modal.backdrop"] = "单一提供者：主题弹窗在遮罩之下先画背景 fn(modal, bb, x, y)",
    ["desktop.activated"] = "桌面回到前台 fn(desktop)",
    ["desktop.opened"] = "桌面打开并显示后 fn(desktop)",
    ["desktop.comments"] = "单一提供者：展示整书评论首批 fn(book, page)，page = { title?, items: { author?, text?, time?, grade?, reply_to? }[] }，items 非空；未登记时退化为文字列表",
    ["quickpanel.show"] = "单一提供者：打开快捷面板 fn(scope)",
    ["topbar.light_percent"] = "单一提供者：前光读数 fn(kind) -> number",
    ["topbar.items"] = "顶栏项来源 fn() -> BookTopBarItem[]（after 指定插在哪个核心项后）",
    ["setting.entries"] = "设置条目来源 { owner, entries = fn(desktop) -> BookSettingEntry[] }",
    ["setting.version_check"] = "单一提供者：检查插件更新 fn(plugin_path, force?)。没人登记时版本行只展示版本",
    ["setting.device_section"] = "我的设备「本机」追加一个子页 { id, order?, icon, title, status?(desktop): string|nil, refresh_seconds?, right_icon?, right_callback?(desktop), sections(desktop): BookThemeSection[] }。按 order 排在固件之后、KOReader 之前，点进去才是那一页；status 是这一行右侧的字；refresh_seconds 只刷子页",
    ["setting.groups"] = "设置根页分组 { id, title, after?, icon? }",
    ["setting.before_groups"] = "打开设置分组树前 fn(plugin_root|nil)：更新已换盘、进程未重启时可在此补登约定文件",
    ["desktop.plugin_installed"] = "插件目录已替换、即将重启 fn(plugin_root)",
    ["highlight.relabel"] = "划词菜单按钮改名 fn(key) -> string|nil（按钮行为已由提供者接管时给新名字）",
    ["highlight.buttons"] = "划词菜单追加按钮 { key, index?, factory(highlight, index) -> button|nil }；key 为设置项 id，index 为 _highlight_buttons 键（缺省用 key）",
    ["highlight.fill_selection"] = "单一提供者：划词无文字时补选区 fn(menu) -> bool",
    ["reader.ready"] = "阅读页就绪 fn(plugin)",
    ["reader.page_updated"] = "翻页后 fn(plugin)（阅读器侧，会话快照已刷新；每次翻页都调，回调要自己节流）",
    ["reader.doc_settings"] = "开书前改文档设置 fn(doc_settings, document)",
    ["reader.preset_parts"] = "排版预设的附加部分 { id, capture() -> table|nil（存进预设）, restore(data)（套用预设时还原，之后文档会重开，不必自己重排） }",
    ["reader.preferences"] = "开书后套用偏好 fn(ui)",
    ["reader.chapter_variant"] = "单一提供者：章节替代文件 fn(identity, idx, path) -> string|nil（如双语章）；没人登记或返回 nil 时开原章",
    ["desktop.account_feeds"] = "单一提供者：订阅页的公众号来源 { label, busy, login_hint, empty, mp():module, client():module }；mp 需有 accounts / fetchArticlesAsync / fetchContentAsync / PAGE / AUTH_EXPIRED，client 需有 shelfSyncAsync；没人登记时订阅页不提供公众号",
    ["reader.paragraph_lender"] = "可多个提供者：给本地书 / 无段评的章会话书借段评的书源 { id, label, legacy? }（legacy = 多来源之前就存在的唯一来源，没记 source_id 的旧关联归它）；书源需实现 ParagraphReviewSource（configured / paragraphReviewsEnabled / searchBooksAsync 或 searchAsync、paragraphHotspotsAsync …）",
    ["web.routes"] = "远程管理接口 { name, handle(method, action, params, cb(status, table)), download?(action) -> { ctype, filename, body|path }|nil, dir?: string, assets?: string[], page?: { href, title, title_long?, desc?, icon, tile? }, l10n?: string, public?: { [action] = true }, upload?: { [action] = max_bytes } }（/api/<name>/<action>；assets 为 dir 下开放的静态文件；page 进顶栏与首页；l10n 为网页文案模块前缀；public 列出免浏览器配对的动作；upload 列出收原始文件体的 POST 动作，handle 的 params 是 query 加 temp 临时文件路径）",
    ["web.open_page"] = "启动远程管理并弹二维码引导到某个网页 fn(path, title, text, opts?) -> dialog|nil，opts.close_callback 在二维码关闭时调用，dialog:close() 可收起；path 形如 /xxx.html；单一提供者，没人登记时调用方退化为文字提示",
    ["reader.side_pages"] = "阅读页侧栏追加一页 { id, order, text, icon, note?, available(ui) -> boolean, 二选一：widget(ctx) -> widget（自绘页）/ open(ui)（弹出一个 Menu / List，由侧栏借来改挂）, on_close?(ctx) }；order 决定默认位置（核心页 10 书籍、40 书签、50 书摘、80 统计、90 阅读设置）；ctx = { ui, snapshot, book(), width, height, range, state（本次侧栏里本页私有的表）, active()（本页是否当前页且侧栏未关）, borrow(key, open, height?) -> 借来的列表|nil, redraw(ok?)（重画本页，ok == false 不重画） }；显示 / 隐藏 / 排序与核心页一样由用户在侧栏设置里管",
    ["note.item_actions"] = "书摘/笔记列表条目追加动作 { text, icon?, run(entry, ctx) }；entry 含 text / note / chapter，ctx 含 ui / snapshot",
    ["note.markup_classes"] = "页内插入的译文类元素 class（字符串）；划线端点落在其中时回退到原文",
    ["sync.book_data"] = "月读同步的书籍附属数据 { id, merge?: boolean, books() -> { source_id, stable_id }[], export(source_id, stable_id) -> data|nil, updated_at, import(source_id, stable_id, data) -> boolean }；data 只用数组（编码稳定，按串比对），export 没数据返回 nil；merge 为真时 import 是并集合并（不会丢数据），否则整本替换、两边都改时后写的赢",
    ["sync.document"] = "月读同步的一份 JSON 文档 { id, export(): table, merge(local, remote): table, import(doc): boolean }；id 只含字母数字、下划线和横线，文件是 .moon-koreader/reading/<id>.json。文档只用数组（编码稳定）。merge 得到两边合并后的文档，import 把它写进本地；和远端字节相同就不上传",
    ["note.derived_dirs"] = "衍生版子目录名（相对书的工作目录的一段路径）；收划线时只读这些目录的 meta.json",
    ["note.chapter_variants"] = "fn(identity, origin) -> string[]  同一章的衍生文件路径（如双语章）；调用方自己判断文件在不在，不扫目录",
}

local points = {}

local function check(point)
    assert(Ext.POINTS[point], "unknown extension point: " .. tostring(point))
end

--- 登记一项（追加在已有项之后）。
---@param point string
---@param item any
function Ext.add(point, item)
    check(point)
    assert(item ~= nil, "Ext.add: item is nil")
    local list = points[point]
    if not list then
        list = {}
        points[point] = list
    end
    list[#list + 1] = item
end

--- 某挂点的全部项（按登记顺序，返回副本）。
---@param point string
---@return any[]
function Ext.list(point)
    check(point)
    local out = {}
    for i, item in ipairs(points[point] or {}) do out[i] = item end
    return out
end

--- 单一提供者挂点：最后登记的那项；没有返回 nil。
---@param point string
---@return any
function Ext.last(point)
    check(point)
    local list = points[point]
    return list and list[#list]
end

--- 调单一提供者；没人登记返回 nil。
---@param point string
---@return any
function Ext.call(point, ...)
    local fn = Ext.last(point)
    if fn then return fn(...) end
end

--- 逐项调用，每项经 ui.guard 隔离（一项出错不影响其余）。
---@param point string
function Ext.emit(point, ...)
    local Guard = require("ui.guard")
    for _idx, fn in ipairs(Ext.list(point)) do Guard.call("extension " .. point, fn, ...) end
end

--- 按谓词删掉某挂点里的项（就地改）；返回删掉的数量。
---@param point string
---@param pred fun(item: any): boolean
---@return integer
function Ext.removeWhere(point, pred)
    check(point)
    local list = points[point]
    if not list then return 0 end
    local kept, n = {}, 0
    for _idx, item in ipairs(list) do
        if pred(item) then
            n = n + 1
        else
            kept[#kept + 1] = item
        end
    end
    points[point] = kept
    return n
end

--- 测试用：清空全部登记。
function Ext.reset()
    points = {}
end

return Ext
