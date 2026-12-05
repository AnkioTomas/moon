--[[--
竖排阅读（实验）：按书开关，原理见 features.vertical.rotate。

开关存在这本书的 sidecar（`moon_vertical`），文档渲染前（`PreRenderDocument`）才把旋转方法装到当前文档与阅读视图上，
没开的书什么都不碰；切换后重载文档。竖排行从右往左，开启时把翻页方向反过来，关闭时还原用户原来的设置。

@module koplugin.book.features.vertical
--]]

require("l10n").apply()

local _ = require("gettext")
local T = require("ffi/util").template

local Vertical = {}

local KEY = "moon_vertical"
local PREV_ORDER_KEY = "moon_vertical_prev_order"

---@param ui table ReaderUI
---@return boolean
function Vertical.enabled(ui)
    return ui.doc_settings:isTrue(KEY)
end

--- 只有 CREngine 的重排文档才能竖排。
---@param ui table ReaderUI
---@return boolean
function Vertical.available(ui)
    return ui.rolling ~= nil and ui.document.setViewDimen ~= nil
end

---@param ui table ReaderUI
---@param on boolean
local function apply(ui, on)
    local settings = ui.doc_settings
    if on then
        settings:saveSetting(PREV_ORDER_KEY, ui.view.inverse_reading_order and true or false)
        settings:saveSetting(KEY, true)
        settings:saveSetting("inverse_reading_order", true)
    else
        settings:saveSetting("inverse_reading_order", settings:isTrue(PREV_ORDER_KEY))
        settings:delSetting(KEY)
        settings:delSetting(PREV_ORDER_KEY)
    end
    settings:flush()
    ui:reloadDocument(nil, true)
end

---@param ui table ReaderUI
---@return boolean
local function usesVerticalFont(ui)
    local FontReader = require("ui.fonts.reader")
    local id = FontReader.currentId(ui)
    local name = ui.doc_settings:readSetting("book_reader_font_name") or id
    return require("ui.fonts.catalog").classify(name, id) == "vertical"
end

--- 本机有伪直排字体就切过去再开；没有就引导去在线下载，下完再接着开。
---@param ui table ReaderUI
local function enableWithFont(ui)
    local Catalog = require("ui.fonts.catalog")
    Catalog.listLocalAsync(function(items)
        local found
        for _idx, it in ipairs(items or {}) do
            if it.category == "vertical" then
                found = it
                break
            end
        end
        local Confirm = require("ui.themes.widgets.confirm")
        if not found then
            Confirm:new{
                text = _("竖排需要伪直排字体，本机还没有。去在线字体下载一个？"),
                ok_text = _("去下载"),
                ok_callback = function()
                    require("ui.widgets.online_fonts").open{
                        initial_category = "vertical",
                        on_done = function() Vertical.toggle(ui) end,
                    }
                end,
            }:show()
            return
        end
        Confirm:new{
            text = T(_("竖排需要伪直排字体，将切换到「%1」，并重新加载这本书。图片与西文仍是横的。"), found.name),
            ok_text = _("开启"),
            ok_callback = function()
                local ok, err = require("ui.fonts.reader").apply(ui, found.id, found.name)
                if not ok then
                    require("ui.themes.widgets.toast"):new{ text = err }:show()
                    return
                end
                require("reader.prefs").captureAndSave(ui)
                apply(ui, true)
            end,
        }:show()
    end)
end

--- 快捷面板入口。关闭直接还原；开启时当前字体不是伪直排就先换字体。
---@param ui table ReaderUI
function Vertical.toggle(ui)
    if Vertical.enabled(ui) then return apply(ui, false) end
    if not usesVerticalFont(ui) then return enableWithFont(ui) end
    require("ui.themes.widgets.confirm"):new{
        text = _("竖排会重新加载这本书；图片与西文仍是横的。"),
        ok_text = _("开启"),
        ok_callback = function() apply(ui, true) end,
    }:show()
end

--- 页边距补丁要在顶栏钩子捕获类方法之前打上。
function Vertical.onCreate()
    require("features.vertical.rotate").patchMargins()
end

--- 文档渲染前：这本书开了竖排才装旋转方法。
---@param plugin BookPlugin
Vertical.events = {
    PreRenderDocument = function(plugin)
        local ui = plugin.ui
        if ui.doc_settings:isTrue(KEY) and Vertical.available(ui) then
            require("features.vertical.rotate").install(ui)
            -- 页边距在标记打上之前已按横排写进引擎，重新应用一遍（此时还没首排）。
            ui:handleEvent(require("ui/event"):new("SetPageMargins", ui.typeset.unscaled_margins))
        end
    end,
}

return Vertical
