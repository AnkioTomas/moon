---@diagnostic disable: undefined-field, missing-fields, redundant-parameter, missing-parameter, inject-field, assign-type-mismatch, param-type-mismatch, cast-type-mismatch, return-type-mismatch, cast-local-type

--[[-- 设置根页：搜索 + 分组目录；点分组进叠层列条目。智能直接挂在根上，右侧带条目数。 --]]

local Assert = require("support.assert")
package.preload["device"] = package.preload["device"] or function() return { screen = { isColorEnabled = function() return false end } } end

local built_rows = {}
local opened

package.preload["gettext"] = function()
    return setmetatable({ current_lang = "C", translation = {} }, {
        __call = function(_self, text) return text end,
    })
end
package.preload["ffi/util"] = function()
    return {
        template = function(text, value)
            return (text:gsub("%%1", tostring(value)))
        end,
    }
end
package.preload["ui.themes"] = function()
    return { scale = function() return 120 end }
end
package.preload["ui.widgets.cover"] = function()
    return { gridCols = function() return 4 end }
end
--- 分组页：逐组逐行按页宽构建，记下分组标题。
local section_titles = {}
package.preload["ui.themes.widgets.sections"] = function()
    return {
        widget = function(opts)
            for _, section in ipairs(opts.sections) do
                section_titles[#section_titles + 1] = section.title
                for _, row in ipairs(section.rows) do row(opts.width) end
            end
            return { sections = opts.sections }, 1, 1
        end,
    }
end
package.preload["ui.themes.widgets.row"] = function()
    return {
        widget = function(opts)
            built_rows[#built_rows + 1] = opts
            return opts
        end,
        choice = function(opts)
            built_rows[#built_rows + 1] = opts
            return opts
        end,
    }
end
package.preload["utils.settings"] = function()
    return {
        get = function(owner)
            if owner:match("^features%.") then return require(owner .. ".setting").defaults end
            return { reader_popup_buttons = {}, ai_model = "" }
        end,
        save = function() end,
    }
end
package.preload["menu"] = function()
    return { openOnStart = function() return false end }
end
package.preload["ui.fonts"] = function()
    return { currentName = function() return "Noto Sans" end }
end
package.preload["features.lockscreen.settings"] = function()
    return { isCompose = function() return false end }
end
package.preload["features.remote"] = function()
    return { isRunning = function() return false end, status = function() return "关" end }
end
package.preload["source.registry"] = function()
    return {
        activeId = function() return "local" end,
        list = function() return { { id = "local", name = "本地" } } end,
        listEnabled = function() return { { id = "local", name = "本地" } } end,
        registerHidden = function() end,
    }
end
package.preload["ui/language"] = function()
    return { getLanguageName = function() return "简体中文" end }
end
package.preload["desktop.pages.setting.overlay"] = function()
    return {
        appendSection = function(_, _, _, row_builders)
            for _, build in ipairs(row_builders or {}) do
                build(600)
            end
        end,
        open = function(_, spec)
            opened = spec
        end,
        push = function(_, spec)
            opened = spec
        end,
        close = function() end,
        previewBox = function() return { dimen = { h = 20 } } end,
        previewPlaceholder = function() return { dimen = { h = 20 } } end,
    }
end
package.preload["features.bars.preview"] = function()
    return { build = function() return { dimen = { h = 20 } } end }
end

package.preload["desktop.pages.setting.source"] = function()
    return {
        configSections = function() return {} end,
        storeSections = function() return { { title = "书城", rows = {} } } end,
        storeShortcut = function(_desktop, _plugin, id)
            return function(width)
                return require("ui.themes.widgets.row").widget({
                    width = width, kind = "nav",
                    title = id == "zlib" and "Z-Library" or "OPDS",
                })
            end
        end,
        displayName = function(name) return name end,
    }
end
package.preload["desktop.pages.setting.display"] = function()
    return { appearanceSections = function() return {} end, screenRows = function() return { function() end } end }
end
package.preload["features.nightmode.page"] = function()
    return { rows = function() return {} end }
end
package.preload["features.lockscreen.page"] = function()
    return {
        rows = function() return {} end,
        preview = function() return { dimen = { h = 20 } } end,
    }
end
package.preload["features.wallpaper"] = function()
    return { anyEnabled = function() return false end }
end
package.preload["features.wallpaper.page"] = function()
    return {
        spec = function() return { title = "wallpaper", sections = function() return {} end } end,
        preview = function() return { dimen = { h = 20 } } end,
        readerSections = function() return { { title = "阅读背景", rows = {} } } end,
    }
end
package.preload["desktop.pages.setting.desktop"] = function()
    return {
        rows = function() return {} end,
        tabbarLabelsRow = function()
            return function(width)
                return require("ui.themes.widgets.row").widget({
                    width = width, icon = "label", title = "底部导航名称", toggle = true,
                })
            end
        end,
    }
end
package.preload["desktop.pages.setting.topbar"] = function()
    return {
        rows = function() return {} end,
        preview = function() return { dimen = { h = 20 } } end,
    }
end
package.preload["desktop.pages.setting.language"] = function()
    return {
        row = function()
            return function(width)
                return require("ui.themes.widgets.row").widget({ width = width, kind = "nav", title = "语言" })
            end
        end,
    }
end
package.preload["desktop.pages.setting.ai"] = function()
    return {
        rows = function() return {} end,
        assistantOn = function()
            for _idx, source in ipairs(require("utils.extension").list("setting.entries")) do
                if source.name == "ai" then return true end
            end
            return false
        end,
    }
end
package.preload["desktop.pages.setting.device"] = function()
    return {
        rows = function() return {} end,
        infoSections = function()
            return { { title = "本机", rows = {} }, { title = "月读", rows = {} } }
        end,
    }
end
package.preload["http.proxy.setting"] = function()
    return {
        entry = function()
            return {
                id = "network", icon = "lan", title = "网络", subtitle = "HTTP 代理", status = "直连",
                page = { title = "网络", sections = function() return {} end },
            }
        end,
    }
end
package.preload["desktop.pages.setting.reader"] = function()
    return {
        sections = function() return { { title = "行为", rows = {} } } end,
        lookupSections = function() return { { title = "选区", rows = {} } } end,
        popupRows = function() return {} end,
    }
end
package.preload["features.bars.page"] = function()
    return {
        page = function()
            return { preview = function() return {} end, sections = {} }
        end,
    }
end
package.preload["features.ime"] = function()
    return { isEnabled = function() return false end }
end
package.preload["features.animation"] = function()
    return { isEnabled = function() return false end }
end
package.preload["features.panel.settings"] = function()
    return {
        enabledCount = function(scope) return scope == "desktop" and 3 or 2 end,
        rows = function() return {} end,
        preview = function() return { dimen = { h = 20 } } end,
    }
end

local previous_settings = _G.G_reader_settings
_G.G_reader_settings = {
    readSetting = function(_, key)
        if key == "language" then return "zh_CN" end
        return nil
    end,
    nilOrTrue = function() return true end,
}

local desktop = {
    plugin = { path = _G.BOOK_TEST_ROOT .. "/book.koplugin" },
    dimen = { w = 600 },
    contentHeight = function() return 800 end,
    updateView = function() end,
}
-- 真机由 main.lua 调 features 加载器：订阅设置条目由加载器代登记（挂桌面组）
require("features.subscribe")
require("features").registerConventions()
local settings = require("desktop.pages.setting"):new{ desktop = desktop }
desktop.settings = settings
settings:updateView()
-- 根页：搜索行没有分组标题；下面是设备分组（我的设备、插件市场），再是分类。
-- 年度回顾入口只在 12 月 15 日至次年 1 月 15 日（或开了始终显示）出现在插件市场之后，
-- 期望按 Setting.visible() 算，测试不随运行日期变。
local rewind_shown = require("features.rewind.setting").visible()
local shift = rewind_shown and 1 or 0
Assert.eq(table.concat(section_titles, ","), "设备,分类")
Assert.len(built_rows, 11 + shift)
Assert.eq(built_rows[1].title, "搜索设置")
Assert.eq(built_rows[2].title, "我的设备")
Assert.eq(built_rows[3].title, "插件市场")
if rewind_shown then Assert.eq(built_rows[4].title, "年度回顾") end
local root_groups = {}
for i = 4 + shift, #built_rows do root_groups[#root_groups + 1] = built_rows[i].title end
Assert.eq(table.concat(root_groups, ","), "书库,外观,桌面,阅读,智能,系统,安全,维护")
local smart_row = built_rows[8 + shift]
Assert.eq(smart_row.title, "智能")
Assert.is_nil(smart_row.subtitle, "根上的智能不带副标题")
Assert.eq(smart_row.status, "1", "根上的智能右侧显示条目数")
Assert.is_true(smart_row.status_on)

local function sectionTitles(page)
    local titles = {}
    for _, section in ipairs(page.sections()) do titles[#titles + 1] = section.title end
    return table.concat(titles, ",")
end

local function openRoot(title)
    for _, row in ipairs(built_rows) do
        if row.title == title then
            row.callback()
            return opened
        end
    end
    error("missing root group " .. title)
end

local function buildSectionRows(page)
    local before = #built_rows
    for _, section in ipairs(page.sections()) do
        for _, build in ipairs(section.rows) do build(600) end
    end
    local rows = {}
    for i = before + 1, #built_rows do rows[#rows + 1] = built_rows[i] end
    return rows
end

built_rows[2].callback()
Assert.eq(opened.id, "my_device")
Assert.eq(opened.title, "我的设备")
Assert.eq(sectionTitles(opened), "本机,月读,更新")
local auto_update_row = opened.sections()[3].rows[1](600)
Assert.eq(auto_update_row.title, "自动检查更新")
Assert.is_true(auto_update_row.status_on)

-- 书库组：书源（启用 / 当前 / 账号）/ 同步与清理 / 书城。同步不跟选源混在一节。
local library = openRoot("书库")
Assert.eq(library.id, "group:library")
Assert.eq(sectionTitles(library), "书源,同步与清理,书城")
local library_rows = buildSectionRows(library)
local library_titles = {}
for _, row in ipairs(library_rows) do library_titles[#library_titles + 1] = row.title end
Assert.eq(table.concat(library_titles, ","), "启用的书源,当前书库,账号,月读同步（WebDAV）,数据清理,Z-Library,OPDS")
local cleanup_opened = false
package.loaded["source.cleanup"] = { pick = function(d)
    Assert.eq(d, desktop)
    cleanup_opened = true
end }
Assert.is_false(cleanup_opened)
library_rows[5].callback()
Assert.is_true(cleanup_opened, "点清理入口才打开选择器，不自动清理")

-- 阅读组：三节。智能只留跳转；阅读背景在阅读界面。
local reader = openRoot("阅读")
Assert.eq(reader.id, "group:reader")
Assert.eq(sectionTitles(reader), "阅读界面,划词与词典,智能")
local fontmap_row, behavior_row, ai_link, bg_link, lookup_titles, smart_titles = nil, nil, nil, nil, {}, {}
local section_of = {}
for _, section in ipairs(reader.sections()) do
    for _, build in ipairs(section.rows) do
        local row = build(600)
        section_of[row.title] = section.title
        if section.title == "阅读界面" then
            if row.title == "书内字体映射" then fontmap_row = row end
            if row.title == "阅读行为" then behavior_row = row end
            if row.title == "阅读背景" then bg_link = row end
        elseif section.title == "划词与词典" then
            lookup_titles[#lookup_titles + 1] = row.title
        else
            smart_titles[#smart_titles + 1] = row.title
            if row.title == "智能" then ai_link = row end
        end
    end
end
Assert.is_true(fontmap_row ~= nil, "阅读界面应含字体映射")
Assert.eq(fontmap_row.kind, "toggle")
Assert.eq(fontmap_row.status_on, false)
Assert.is_true(behavior_row ~= nil)
Assert.eq(section_of["段评"], "阅读界面")
Assert.eq(section_of["翻译"], "智能")
Assert.eq(section_of["阅读背景"], "阅读界面")
Assert.eq(table.concat(lookup_titles, ","), "词典,百科,文字识别（OCR）,查词,划词菜单,行间标注")
Assert.eq(table.concat(smart_titles, ","), "X-Ray,翻译,智能")
Assert.is_nil(ai_link.subtitle, "阅读里的智能入口不带副标题")
ai_link.callback()
Assert.eq(opened.id, "ai")
Assert.eq(opened.title, "智能")
bg_link.callback()
Assert.eq(opened.title, "阅读背景")
Assert.eq(sectionTitles(opened), "阅读背景")

behavior_row.callback()
Assert.eq(opened.id, "reader_behavior")
Assert.eq(opened.title, "阅读行为")
Assert.is_nil(opened.preview)
Assert.eq(sectionTitles(opened), "行为")

-- 外观平铺；桌面 / 系统 / 维护是分节平铺（不是分类导航）
local appearance = openRoot("外观")
local appearance_rows = buildSectionRows(appearance)
local appearance_titles, display_row = {}, nil
for _, row in ipairs(appearance_rows) do
    appearance_titles[#appearance_titles + 1] = row.title
    if row.title == "屏幕" then display_row = row end
end
Assert.is_true(table.concat(appearance_titles, ","):find("主题与字体", 1, true) ~= nil)
Assert.is_true(table.concat(appearance_titles, ","):find("界面壁纸", 1, true) ~= nil, "外观组应含壁纸入口")
display_row.callback()
Assert.eq(opened.id, "display")
Assert.eq(sectionTitles(opened), "屏幕,夜间与亮度")

local desk = openRoot("桌面")
Assert.eq(desk.id, "group:desktop")
Assert.eq(sectionTitles(desk), "顶栏与底栏,页面,快捷面板")
local desk_by_section = {}
for _, section in ipairs(desk.sections()) do
    local titles = {}
    for _, build in ipairs(section.rows) do titles[#titles + 1] = build(600).title end
    desk_by_section[section.title] = table.concat(titles, ",")
end
Assert.eq(desk_by_section["顶栏与底栏"]:sub(1, #"底部导航名称"), "底部导航名称")
Assert.is_true(desk_by_section["顶栏与底栏"]:find("桌面顶栏", 1, true) ~= nil)
Assert.eq(desk_by_section["页面"], "首页,图书馆,订阅,书城,统计")
Assert.is_true(desk_by_section["快捷面板"]:find("桌面快捷面板", 1, true) ~= nil)

-- 订阅是三级页：点开才见开关
local sub_nav
for _, section in ipairs(desk.sections()) do
    if section.title == "页面" then
        for _, build in ipairs(section.rows) do
            local row = build(600)
            if row.title == "订阅" then sub_nav = row end
        end
    end
end
Assert.is_true(sub_nav ~= nil)
sub_nav.callback()
Assert.eq(opened.id, "feature:subscribe:main")
Assert.eq(opened.title, "订阅")
local sub_rows = {}
for _, build in ipairs(opened.sections()[1].rows) do sub_rows[#sub_rows + 1] = build(600).title end
Assert.eq(table.concat(sub_rows, ","), "启用订阅,下载文章图片")

local system = openRoot("系统")
Assert.eq(system.id, "group:system")
Assert.eq(sectionTitles(system), "连接,本机")
local system_titles = {}
for _, row in ipairs(buildSectionRows(system)) do system_titles[#system_titles + 1] = row.title end
Assert.is_true(table.concat(system_titles, ","):find("启动与按键", 1, true) ~= nil)
Assert.is_nil(table.concat(system_titles, ","):find("设备", 1, true), "名称与头像在我的设备里")
Assert.is_true(table.concat(system_titles, ","):find("网络", 1, true) ~= nil)

local maintenance = openRoot("维护")
Assert.eq(maintenance.id, "group:maintenance")
Assert.eq(sectionTitles(maintenance), "功能与更新,其它")
local maintenance_titles = {}
for _, row in ipairs(buildSectionRows(maintenance)) do maintenance_titles[#maintenance_titles + 1] = row.title end
Assert.eq(maintenance_titles[1], "功能开关")
local maintenance_joined = "," .. table.concat(maintenance_titles, ",") .. ","
Assert.is_nil(maintenance_joined:find(",导入 KOReader 统计,", 1, true))
Assert.is_nil(maintenance_joined:find(",清除统计,", 1, true))
Assert.is_nil(maintenance_joined:find(",清除当前源统计,", 1, true))
Assert.is_nil(maintenance_joined:find(",自动检查更新,", 1, true))
Assert.is_nil(maintenance_joined:find(",检查更新,", 1, true))
Assert.is_nil(maintenance_joined:find(",关于,", 1, true))
Assert.is_nil(maintenance_joined:find(",存储空间,", 1, true))
Assert.is_nil(("," .. table.concat(system_titles, ",") .. ","):find(",运行状态,", 1, true))
Assert.is_true(maintenance_joined:find(",关闭桌面,", 1, true) ~= nil)
Assert.is_true(maintenance_joined:find(",刷新诊断,", 1, true) ~= nil)

local refresh_settings = { refresh_diagnostics = false }
local saved_owner
package.loaded["utils.settings"].get = function() return refresh_settings end
package.loaded["utils.settings"].save = function(owner) saved_owner = owner end
local updated = 0
local diag_row = require("desktop.pages.setting.maintenance"):refreshDiagRow({
    updateView = function() updated = updated + 1 end,
})
Assert.is_false(diag_row(600).toggle)
diag_row(600).callback()
Assert.is_true(diag_row(600).toggle)
Assert.eq(saved_owner, "reader")
diag_row(600).callback()
Assert.is_false(diag_row(600).toggle)
Assert.eq(updated, 2)

-- 阅读中直达「阅读」组：无桌面时建轻量宿主；有桌面复用。
opened = nil
Assert.is_true(require("desktop.pages.setting").openReader(nil))
Assert.eq(opened.id, "group:reader")
Assert.eq(sectionTitles(opened), "阅读界面,划词与词典,智能")

local host = require("desktop.pages.setting").host(nil)
Assert.is_nil(host.plugin)
host.settings_overlay = { updated = 0, updateView = function(self) self.updated = self.updated + 1 end }
host:updateView()
Assert.eq(host.settings_overlay.updated, 1)
Assert.eq(require("desktop.pages.setting").host({ desktop = desktop }), desktop)

-- 登录重载留在账号页并刷新；换源才关掉叠层。
local reg = package.loaded["source.registry"]
local landing = false
function reg.reloadLanding() return landing end
local overlay_mod = package.loaded["desktop.pages.setting.overlay"]
local closed = 0
function overlay_mod.closeAll() closed = closed + 1 end
local refreshed = 0
desktop.settings_overlay = {
    spec = { source_id = "fanqie" },
    updateView = function() refreshed = refreshed + 1 end,
}
settings.page = 3
landing = true
settings:onEvent("source_changed")
settings:activate(true)
Assert.eq(closed, 0, "登录重载不关账号页")
Assert.eq(refreshed, 1)
Assert.eq(settings.page, 3)
landing = false
settings:onEvent("source_changed")
Assert.eq(closed, 1, "换源关掉叠层")
Assert.eq(settings.page, 1)

-- 停用 AI 阅读助手：根页和阅读跳转都不再叫「智能」；接口设置落到 X-Ray。
local removed = require("utils.extension").removeWhere("setting.entries", function(item)
    return type(item) == "table" and item.name == "ai"
end)
Assert.is_true(removed >= 1)
for i = #built_rows, 1, -1 do built_rows[i] = nil end
for i = #section_titles, 1, -1 do section_titles[i] = nil end
settings:updateView()
local root_titles = {}
for _idx, row in ipairs(built_rows) do root_titles[#root_titles + 1] = row.title end
Assert.is_nil(table.concat(root_titles, ","):find("智能", 1, true))
local reader_off = openRoot("阅读")
local smart_off, xray_row = {}, nil
for _idx, section in ipairs(reader_off.sections()) do
    if section.title == "智能" then
        for _i, build in ipairs(section.rows) do
            local row = build(600)
            smart_off[#smart_off + 1] = row.title
            if row.title == "X-Ray" then xray_row = row end
        end
    end
end
Assert.eq(table.concat(smart_off, ","), "X-Ray,翻译")
xray_row.callback()
Assert.eq(sectionTitles(opened), "识别,画线,AI")

_G.G_reader_settings = previous_settings

return true
