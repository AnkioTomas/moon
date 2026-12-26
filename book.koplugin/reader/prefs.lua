--[[--
全书阅读排版偏好：字体 + CRE 边距/字号、漫画视图/缩放等 kopt，按 source_id + stable_id 存 books.reader_prefs。

连续章节每章是独立物理文件；本模块在关书/休眠/切章前捕获当前排版，开章时按书身份写回 sidecar。
「保存为默认」写 G_reader_settings，并同步覆盖所有已有 reader_prefs（含当前书）；无 per-book 快照的章节书
开书时从全局默认注入，避免旧章 sidecar 挡住默认。

渲染模式例外：全局没写过时补成平面。全书快照里的网页模式在全局不是网页时改回全局，
避免某一章的网页模式被拍进全书偏好后一直压过后来的全局平面。
只读不记的源（订阅文章）不改：正文是网页，快照里的模式原样留着；没存过模式就维持网页。

@module koplugin.book.reader.prefs
--]]

local JSON = require("utils.json")
local lfs = require("libs/libkoreader-lfs")
local BookDB = require("book.books_db")
local Fonts = require("ui.fonts")
local FontReader = require("ui.fonts.reader")
local Store = require("book.store")
local logger = require("utils.log")

local M = {}

-- 超过此大小的书按「重」处理：默认不用内嵌字体和样式（固定阈值，不跟瞬时可用内存晃）。
-- 开书确认阈值见 utils.mem.warnThresholdBytes（随可用内存在 8–40MB 间伸缩）。
M.BIG_BOOK_BYTES = 20 * 1024 * 1024

-- KOReader 没写过全局渲染模式时，新书落到网页模式（3）。网页模式打开全部浮动块，
-- 页内脚注每次翻页都重排。章节书关书时会把这一章的模式拍进全书偏好，全局后来改成平面也盖不掉。
local RENDER_FLAT = 1
local RENDER_WEB = 3

-- 不在 configurable 里、由 KOReader 的样式微调模块直接存进 sidecar 的排版键（行距 / 段距等微调与自定义 CSS 在这里）。
local DOC_KEYS = {
    "style_tweaks", "style_tweaks_enabled", "book_style_tweak", "book_style_tweak_enabled",
    "inverse_reading_order", "invert_ui_layout",
    "highlight_drawer", "highlight_color",
    "text_lang", "hyphenation", "floating_punctuation", "font_family_fonts", "css",
    "preferred_dictionaries", "disabled_dicts", "wikipedia_language", "toc_ticks_ignored_levels",
}

--- native_font.lua 为渲染字体选项塞进 configurable 的临时键，不属于排版偏好。
local SKIP_COPT_KEY = "book_font_face"
local COMIC_EXT = { cbz = true, cbt = true }
--- 漫画跨章要带着走的 kopt 键；zoom_mode 是 sidecar 顶层键，不在 configurable 里。
local COMIC_KOPT_KEYS = {
    "page_scroll",
    "zoom_mode_genus",
    "zoom_mode_type",
    "zoom_factor",
    "trim_page",
    "page_gap_height",
}
local ZOOM_GENUS_TO_MODE = { [4] = "page", [3] = "content", [2] = "columns", [1] = "rows", [0] = "manual" }
local ZOOM_TYPE_TO_SUFFIX = { [2] = "", [1] = "width", [0] = "height" }

---@param genus number|nil
---@param typ number|nil
---@return string
local function zoomModeString(genus, typ)
    local mode = ZOOM_GENUS_TO_MODE[genus]
    if not mode then return "pagewidth" end
    if mode == "manual" or mode == "columns" or mode == "rows" then return mode end
    return mode .. (ZOOM_TYPE_TO_SUFFIX[typ or 2] or "")
end

---@param file string|nil
---@return boolean
local function isComicArchive(file)
    local ext = type(file) == "string" and file:match("%.([^.]+)$")
    return type(ext) == "string" and COMIC_EXT[ext:lower()] == true
end

local function copyValue(value)
    if type(value) ~= "table" then
        return value
    end
    local out = {}
    for k, v in pairs(value) do
        out[k] = v
    end
    return out
end

---@param raw string|nil
---@return table|nil
local function decode(raw)
    if type(raw) ~= "string" or raw == "" then
        return nil
    end
    local ok, value = pcall(JSON.decode, raw)
    return ok and type(value) == "table" and value or nil
end

---@return boolean
local function idMatchesFace(id, face)
    if type(id) ~= "string" or id == "" or type(face) ~= "string" or face == "" then
        return false
    end
    return Fonts.faceNameForId(id) == face
end

--- 从当前 ReaderUI 采集 CRE 排版或漫画阅读模式。
---@param ui table|nil
---@return table|nil
function M.capture(ui)
    local comic = ui and ui.document and isComicArchive(ui.document.file)
    if not comic and not FontReader.supports(ui) then
        return nil
    end
    local config = ui.document.configurable
    if not config then
        return nil
    end
    -- ReaderUI.dialog == self 时，onClose 的 CloseDocument 早于 UIManager:close 触发的
    -- FlushSettings/SaveSettings。切章捕获若直接读 sidecar，DOC_KEYS（反转翻页、样式微调、
    -- 语种/断字、词典偏好、高亮样式…）全是菜单改完尚未落盘的旧值。先广播一次 SaveSettings，
    -- 让各模块把活状态写进内存里的 doc_settings，再采（真正 flush 仍由原生关书路径做）。
    ui:handleEvent(require("ui/event"):new("SaveSettings"))
    if comic then
        local kopt = {}
        for _idx, key in ipairs(COMIC_KOPT_KEYS) do
            if config[key] ~= nil then
                kopt[key] = copyValue(config[key])
            end
        end
        local zoom_mode = ui.doc_settings and ui.doc_settings:readSetting("zoom_mode")
        if type(zoom_mode) ~= "string" or zoom_mode == "" then
            zoom_mode = zoomModeString(kopt.zoom_mode_genus, kopt.zoom_mode_type)
        end
        return { kopt = kopt, zoom_mode = zoom_mode }
    end
    -- configurable 就是整套 copt_ 排版状态；逐键白名单会丢字重、字间距等设置。
    local copt = {}
    for key, value in pairs(config) do
        local value_type = type(value)
        if key ~= SKIP_COPT_KEY
            and (value_type == "number" or value_type == "string" or value_type == "table") then
            copt[key] = copyValue(value)
        end
    end
    local doc = ui.doc_settings
    local font_id = doc and doc:readSetting("book_reader_font_id")
    local font_face = ui.font.font_face
    if not font_face and doc then
        font_face = doc:readSetting("font_face")
    end
    -- book_reader_font_id 只负责让插件字体在下次启动时重新注册，不是第二份字体状态。
    -- 用户经 KOReader 原生菜单换字体后，旧 id 不得反过来覆盖当前 font_face。
    if not idMatchesFace(font_id, font_face) then
        font_id = nil
    end
    local doc_keys = {}
    for _idx, key in ipairs(DOC_KEYS) do
        doc_keys[key] = doc and doc:readSetting(key)
    end
    return {
        font_id = font_id,
        font_name = font_id and doc:readSetting("book_reader_font_name") or nil,
        font_face = font_face,
        copt = copt,
        doc = doc_keys,
    }
end

--- 只有章节书需要跨文件同步：整本书只有一个物理文件，KOReader sidecar 已是唯一真相。
---@param identity BookIdentity
---@return table|nil
function M.load(identity)
    return decode(BookDB.getReaderPrefs(identity.source_id, identity.stable_id))
end

--- 全局渲染模式。没人设过时写成平面，避免 KOReader 把新书落成网页模式。
---@return number
local function globalRenderMode()
    local mode = G_reader_settings:readSetting("copt_block_rendering_mode")
    if type(mode) ~= "number" then
        mode = RENDER_FLAT
        G_reader_settings:saveSetting("copt_block_rendering_mode", mode)
    end
    return mode
end

--- 全书快照里的网页模式不得压过非网页的全局。全局本身是网页时保留。
---@param prefs table|nil
---@param global_mode number
local function demoteWebRenderMode(prefs, global_mode)
    local copt = prefs and prefs.copt
    if type(copt) ~= "table" or global_mode == RENDER_WEB then
        return
    end
    if copt.block_rendering_mode == RENDER_WEB then
        copt.block_rendering_mode = global_mode
    end
end

--- 从 G_reader_settings 组装与 capture 同形的 prefs（章节书无 per-book 快照时用）。
---@return table|nil
function M.fromDefaults()
    if not G_reader_settings or type(G_reader_settings.data) ~= "table" then
        return nil
    end
    local copt = {}
    local has_copt = false
    for key, value in pairs(G_reader_settings.data) do
        local name = type(key) == "string" and key:match("^copt_(.+)$")
        if name and name ~= SKIP_COPT_KEY then
            local value_type = type(value)
            if value_type == "number" or value_type == "string" or value_type == "table" then
                copt[name] = copyValue(value)
                has_copt = true
            end
        end
    end
    local font_face = G_reader_settings:readSetting("cre_font")
    local font_id = G_reader_settings:readSetting("book_reader_default_font_id")
    if type(font_id) ~= "string" or font_id == "" then
        font_id = nil
    end
    if not idMatchesFace(font_id, font_face) then
        font_id = nil
    end
    if not has_copt and type(font_face) ~= "string" and not font_id then
        return nil
    end
    return {
        font_id = font_id,
        font_name = font_id,
        font_face = font_face,
        copt = copt,
    }
end

---@param ui table
---@param identity BookIdentity|nil 缺省按当前文档路径解析
---@return boolean 是否成功写入数据库
function M.captureAndSave(ui, identity)
    identity = identity or Store.identityFor(ui.document.file)
    if not (identity and identity.chapter_idx) then
        return false
    end
    local prefs = M.capture(ui)
    if not prefs then
        return false
    end
    -- 连续章节每章独立 sidecar；关书时若当前章未写入 book_reader_font_id，
    -- 不得用空值覆盖全书已保存的字体偏好。
    local existing = M.load(identity)
    if existing then
        local id = prefs.font_id
        if (type(id) ~= "string" or id == "")
            and idMatchesFace(existing.font_id, prefs.font_face) then
            prefs.font_id = existing.font_id
            prefs.font_name = existing.font_name or prefs.font_name
        end
    end
    local ok = BookDB.setReaderPrefs(identity.source_id, identity.stable_id, JSON.encode(prefs))
    if not ok then
        logger.warn("book.reader_prefs save failed", identity.source_id, identity.stable_id)
    end
    return ok
end

--- DocSettingsLoad：把全书偏好写进 sidecar，交给 KOReader 原生 ReadSettings 加载。
---
--- 必须在 ReadSettings 之前写，文档加载完再逐键重放只能覆盖手工列举的那几项，
--- 未列举的键（字重、字间距等）已经按该章 sidecar 的默认值渲染完毕。
---@param doc_settings table
---@param document table|nil
---@param identity BookIdentity|nil Store.identityFor(document.file)，DocSettingsLoad 解析一次传进来
---@return boolean
function M.inject(doc_settings, document, identity)
    if type(document) ~= "table" or type(document.setFontFace) ~= "function" then
        return false
    end
    -- 必须在原生 ReadSettings 之前写上全局键，新书才不会走 KOReader「缺省即网页」的回退。
    local render_mode = globalRenderMode()
    -- 整本书不需要跨文件偏好注入，但插件字体仍须在原生 ReadSettings 前重新注册。
    -- 否则 sidecar 虽保留 font_face，CRE 冷启动时找不到该字体，只会静默回退默认字体。
    -- 新书没有自己的字体 id 时，用「保存为默认配置」记下的默认插件字体。
    local persisted_font_id = doc_settings:readSetting("book_reader_font_id")
        or G_reader_settings:readSetting("book_reader_default_font_id")
    if type(persisted_font_id) == "string" and persisted_font_id ~= "" then
        Fonts.faceForId(persisted_font_id)
    end
    -- 大 EPUB 内嵌中文字体会让 CRE 按字号/字重各缓存一份，512MB 设备易 OOM：默认关闭内嵌字体；
    -- 本书已设置或用户「设为默认」过（G_reader_settings）则尊重原值。
    -- 大文件（插图合集等）连全局默认也不认，内嵌字体与内嵌样式都关；本书自己设过的照旧。
    local big = (lfs.attributes(document.file, "size") or 0) >= M.BIG_BOOK_BYTES
    if doc_settings:readSetting("copt_embedded_fonts") == nil
        and (big or not (G_reader_settings and G_reader_settings:has("copt_embedded_fonts"))) then
        doc_settings:saveSetting("copt_embedded_fonts", 0)
    end
    if big and doc_settings:readSetting("copt_embedded_css") == nil then
        doc_settings:saveSetting("copt_embedded_css", 0)
    end
    if not (identity and identity.chapter_idx) then
        return false
    end
    local saved = M.load(identity)
    local prefs = saved or M.fromDefaults()
    if not prefs then
        return false
    end
    -- identityFor 不带 ephemeral（只有 ensureIdentity 补），按属主源判断。
    local source = require("source.registry").resolve(identity.source_id)
    if source and source.ephemeral then
        -- 没存过渲染模式时，全局平面不能写进来：缺键会落到刚补上的全局平面。
        local saved_mode = saved and saved.copt and saved.copt.block_rendering_mode
        if type(saved_mode) ~= "number" then
            prefs.copt = prefs.copt or {}
            prefs.copt.block_rendering_mode = RENDER_WEB
        end
    else
        demoteWebRenderMode(prefs, render_mode)
    end
    M.write(doc_settings, prefs)
    return true
end

--- 把 capture 的排版写进 sidecar；同一本书换物理文件（章节、双语版）时在开书前调用。
---@param doc_settings table
---@param prefs table capture / load 的结果
function M.write(doc_settings, prefs)
    for key, value in pairs(prefs.copt or {}) do
        doc_settings:saveSetting("copt_" .. key, copyValue(value))
    end
    for key, value in pairs(prefs.kopt or {}) do
        doc_settings:saveSetting("kopt_" .. key, copyValue(value))
    end
    -- 旧版本存的偏好没有 doc 字段：不动这章自己的微调。有 doc 时缺席即「全书没设」，要清掉。
    if prefs.doc then
        for _idx, key in ipairs(DOC_KEYS) do
            local value = prefs.doc[key]
            if value == nil then
                doc_settings:delSetting(key)
            else
                doc_settings:saveSetting(key, copyValue(value))
            end
        end
    end
    local font_id = type(prefs.font_id) == "string" and prefs.font_id or ""
    local face = (font_id ~= "" and Fonts.faceForId(font_id)) or prefs.font_face
    if type(face) == "string" and face ~= "" then
        doc_settings:saveSetting("font_face", face)
        doc_settings:saveSetting("book_reader_font_id", font_id)
        doc_settings:saveSetting("book_reader_font_name", prefs.font_name or font_id)
    end
end

--- 当前排版存为全局默认：同 KOReader ConfigDialog「设为默认」，逐项写 G_reader_settings 的
--- `<prefix>_<name>`（CRE 为 copt，PDF/DjVu 为 kopt）；字体同 ReaderFont 写 cre_font。
--- 同时把所有已有 books.reader_prefs 的排版（copt / 字体）换成这套，章节书下一章 inject 即生效；
--- 各书自己的 doc（右开本、语言断词、专属 CSS、词典、高亮格式）是那本书的属性，不是排版风格，保留。
---@param ui table ReaderUI
---@return boolean
function M.saveDefaults(ui)
    local config = ui and ui.document and ui.document.configurable
    local prefix = ui and ui.config and ui.config.options and ui.config.options.prefix
    if not (config and prefix) then
        return false
    end
    for key, value in pairs(config) do
        local value_type = type(value)
        if key ~= SKIP_COPT_KEY
            and (value_type == "number" or value_type == "string" or value_type == "table") then
            G_reader_settings:saveSetting(prefix .. "_" .. key, copyValue(value))
        end
    end
    local prefs = M.capture(ui)
    if prefs and type(prefs.font_face) == "string" and prefs.font_face ~= "" then
        G_reader_settings:saveSetting("cre_font", prefs.font_face)
        if prefs.font_id then
            G_reader_settings:saveSetting("book_reader_default_font_id", prefs.font_id)
        else
            G_reader_settings:delSetting("book_reader_default_font_id")
        end
    end
    -- 高亮不在 configurable 里，不会跟着 copt_* 进全局默认；且全局键名与 sidecar 不同
    -- （drawer 是 highlight_drawing_style，见 ReaderHighlight:onReadSettings 的回退读取）。
    -- 不写这两个，新书只能吃 KOReader 默认划线，与字体/间距的表现不一致。
    if prefs and prefs.doc then
        if type(prefs.doc.highlight_drawer) == "string" and prefs.doc.highlight_drawer ~= "" then
            G_reader_settings:saveSetting("highlight_drawing_style", prefs.doc.highlight_drawer)
        end
        if type(prefs.doc.highlight_color) == "string" and prefs.doc.highlight_color ~= "" then
            G_reader_settings:saveSetting("highlight_color", prefs.doc.highlight_color)
        end
    end
    G_reader_settings:flush()
    if prefs then
        local merged = BookDB.mergeReaderPrefs(function(raw)
            local existing = decode(raw) or {}
            if prefs.kopt then
                -- 小说快照有 copt：不动。已有漫画 kopt、或空壳快照：换成这套。
                if existing.kopt or not existing.copt then
                    existing.kopt = copyValue(prefs.kopt)
                    if prefs.zoom_mode ~= nil then
                        existing.zoom_mode = prefs.zoom_mode
                    end
                end
            else
                existing.copt = copyValue(prefs.copt)
                existing.font_id, existing.font_name, existing.font_face = prefs.font_id, prefs.font_name, prefs.font_face
            end
            return JSON.encode(existing)
        end)
        if not merged then
            logger.warn("book.reader_prefs merge failed")
        end
        -- merge 只扫库里已有行；当前书若还没 reader_prefs，这里补上，否则下一章 inject 仍吃旧默认。
        local identity = Store.identityFor(ui.document.file)
        if identity and identity.chapter_idx and prefs.kopt then
            local existing = M.load(identity) or {}
            existing.kopt = copyValue(prefs.kopt)
            if prefs.zoom_mode ~= nil then
                existing.zoom_mode = prefs.zoom_mode
            end
            if not BookDB.setReaderPrefs(identity.source_id, identity.stable_id, JSON.encode(existing)) then
                logger.warn("book.reader_prefs saveDefaults current failed", identity.source_id, identity.stable_id)
            end
        end
    end
    return true
end


--- 漫画 CBZ 开书默认：不裁边、页间距 0；缩放/视图有用户默认或全书偏好就用它们，
--- 否则才回落整页按宽度 + 连续滚动。
---
--- KOReader 默认 trim_page=auto，且 sidecar 没写 zoom 时 genus 回退为 content；
--- 于是每页按内容框 fit width。条漫切片画布同宽、接缝本应对齐，空白更多的一页
--- 会被放大并左右错开。连续滚动默认还有 kopt_page_gap_height=8 的灰条缝。
--- 只写 CBZ/CBT，不动 PDF。对齐与去缝各记一次标记；缩放键优先全书 prefs / 全局默认，
--- 不能每章新 sidecar 都强制 pagewidth 盖掉「设为默认」。
local COMIC_FIT_KEY = "book_comic_cbz_fit"
local COMIC_GAP_KEY = "book_comic_cbz_nogap"

--- 种一个 kopt 键：全书 prefs 已写过的不动；否则全局默认；再否则 moon_default（可覆盖 sidecar 噪值）。
---@param doc_settings table
---@param kopt table|nil
---@param key string
---@param moon_default any
---@return boolean
local function plantComicKopt(doc_settings, kopt, key, moon_default)
    if kopt and kopt[key] ~= nil then return false end
    local global = G_reader_settings:readSetting("kopt_" .. key)
    local value = global ~= nil and global or moon_default
    if doc_settings:readSetting("kopt_" .. key) == value then return false end
    doc_settings:saveSetting("kopt_" .. key, value)
    return true
end

--- DocSettingsLoad：在原生 ReadSettings 之前写入 kopt 默认。
---@param doc_settings table
---@param document table|nil
---@param identity BookIdentity|nil 同 inject
---@return boolean
function M.injectComic(doc_settings, document, identity)
    if type(doc_settings) ~= "table" or type(document) ~= "table" or not isComicArchive(document.file) then
        return false
    end
    local changed = false
    local prefs = identity and identity.chapter_idx and M.load(identity)
    local kopt = prefs and prefs.kopt
    if kopt then
        for _idx, key in ipairs(COMIC_KOPT_KEYS) do
            local value = kopt[key]
            if value ~= nil and doc_settings:readSetting("kopt_" .. key) ~= value then
                doc_settings:saveSetting("kopt_" .. key, copyValue(value))
                changed = true
            end
        end
        local zoom_mode = prefs.zoom_mode
        if type(zoom_mode) == "string" and zoom_mode ~= ""
            and doc_settings:readSetting("zoom_mode") ~= zoom_mode then
            doc_settings:saveSetting("zoom_mode", zoom_mode)
            changed = true
        end
    end
    if not doc_settings:readSetting(COMIC_FIT_KEY) then
        -- 3=none，4=page，1=width：与 koptoptions / ReaderZooming 的取值一致。
        if plantComicKopt(doc_settings, kopt, "trim_page", 3) then changed = true end
        -- 视图模式：全书 prefs 已写；否则 sidecar 已有明确值不盖；缺省才种全局或连续。
        if not (kopt and kopt.page_scroll ~= nil)
            and doc_settings:readSetting("kopt_page_scroll") == nil then
            local default = G_reader_settings:readSetting("kopt_page_scroll")
            doc_settings:saveSetting("kopt_page_scroll", default ~= nil and default or 1)
            changed = true
        end
        -- 有全书 / 全局缩放默认：尊重用户。否则强制 pagewidth，盖掉 sidecar 里 KOReader 的 contentwidth。
        local user_zoom = (kopt and kopt.zoom_mode_genus ~= nil)
            or G_reader_settings:readSetting("kopt_zoom_mode_genus") ~= nil
        if user_zoom then
            if plantComicKopt(doc_settings, kopt, "zoom_mode_genus", 4) then changed = true end
            if plantComicKopt(doc_settings, kopt, "zoom_mode_type", 1) then changed = true end
            if not (kopt and kopt.zoom_factor ~= nil) then
                local zoom_factor = G_reader_settings:readSetting("kopt_zoom_factor")
                if zoom_factor ~= nil and doc_settings:readSetting("kopt_zoom_factor") ~= zoom_factor then
                    doc_settings:saveSetting("kopt_zoom_factor", zoom_factor)
                    changed = true
                end
            end
            if doc_settings:readSetting("zoom_mode") == nil then
                doc_settings:saveSetting("zoom_mode", zoomModeString(
                    doc_settings:readSetting("kopt_zoom_mode_genus"),
                    doc_settings:readSetting("kopt_zoom_mode_type")))
                changed = true
            end
        else
            if doc_settings:readSetting("kopt_zoom_mode_genus") ~= 4 then
                doc_settings:saveSetting("kopt_zoom_mode_genus", 4)
                changed = true
            end
            if doc_settings:readSetting("kopt_zoom_mode_type") ~= 1 then
                doc_settings:saveSetting("kopt_zoom_mode_type", 1)
                changed = true
            end
            if doc_settings:readSetting("zoom_mode") ~= "pagewidth" then
                doc_settings:saveSetting("zoom_mode", "pagewidth")
                changed = true
            end
        end
        doc_settings:saveSetting(COMIC_FIT_KEY, true)
        changed = true
    end
    -- 上一版只种了对齐标记的 sidecar 也要去掉灰缝，但不能再改用户后来的缩放/裁边。
    if not doc_settings:readSetting(COMIC_GAP_KEY) then
        if kopt and kopt.page_gap_height ~= nil then
            -- 全书偏好已写。
        else
            local gap = G_reader_settings:readSetting("kopt_page_gap_height")
            doc_settings:saveSetting("kopt_page_gap_height", gap ~= nil and gap or 0)
        end
        doc_settings:saveSetting(COMIC_GAP_KEY, true)
        changed = true
    end
    return changed
end

return M
