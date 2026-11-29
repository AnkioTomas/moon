--[[--
把一条段评存成当前阅读文档上的划线笔记。

原文用热点上已经定位好的 xpointer。评论正文写入笔记，作者附在后面；
同一位置已有划线就追加进原笔记，不另起一条。没有定位、文档对不上、或评论没文字时不写。

@module koplugin.book.features.reviews.save
--]]

require("l10n").apply()

local Event = require("ui/event")
local Text = require("utils.text")
local T = require("ffi/util").template
local _ = require("gettext")

local Save = {}

--- 笔记正文：回复带「回复 某人：」前缀，有作者时另起一行署名。
---@param item { content: string|nil, author: string|nil, reply_to: string|nil }
---@return string|nil
local function noteOf(item)
    local content = Text.trim(item.content)
    if content == "" then return nil end
    local reply_to = type(item.reply_to) == "string" and Text.trim(item.reply_to) or ""
    if reply_to ~= "" then
        content = T(_("回复 %1：%2"), reply_to, content)
    end
    local author = Text.trim(item.author)
    if author ~= "" then
        content = content .. "\n\n—— " .. author
    end
    return content
end

--- 这条笔记是否已经整段写在现有备注里（前后以空行隔开，避免短评误伤长评）。
---@param existing string
---@param note string
---@return boolean
local function hasNote(existing, note)
    local from = 1
    while from <= #existing do
        local at = existing:find(note, from, true)
        if not at then return false end
        local before = at == 1 or existing:sub(at - 2, at - 1) == "\n\n"
        local after_at = at + #note
        local after = after_at > #existing or existing:sub(after_at, after_at + 1) == "\n\n"
        if before and after then return true end
        from = at + 1
    end
    return false
end

---@param list table[]
---@param pos0 string
---@param pos1 string
---@return table|nil
local function findHighlight(list, pos0, pos1)
    for _index, item in ipairs(list) do
        if item.drawer and item.pos0 == pos0 and item.pos1 == pos1 then
            return item
        end
    end
end

---@param ui table
---@param payload table
local function changed(ui, payload)
    ui:handleEvent(Event:new("AnnotationsModified", payload))
    local footer = ui.view and ui.view.footer
    if footer and footer.maybeUpdateFooter then footer:maybeUpdateFooter() end
    require("ui/uimanager"):setDirty(ui.dialog, "partial")
end

--- 存一条评论。返回值直接给用户看。
---@param spot { pos0: string|nil, pos1: string|nil }|nil
---@param item { content: string|nil, author: string|nil, reply_to: string|nil }
---@return string
function Save.comment(spot, item)
    local note = noteOf(item)
    if not note then return _("这条评论没有文字") end
    local pos0 = type(spot) == "table" and spot.pos0 or nil
    local pos1 = type(spot) == "table" and spot.pos1 or nil
    if type(pos0) ~= "string" or pos0 == "" or type(pos1) ~= "string" or pos1 == "" then
        return _("这句原文没法定位")
    end
    local ui = require("apps/reader/readerui").instance
    local document = ui and ui.document
    if not (document and document.getTextFromXPointers and ui.annotation and ui.handleEvent) then
        return _("这句原文没法定位")
    end
    local quote = Text.trim(document:getTextFromXPointers(pos0, pos1))
    if quote == "" then return _("这句原文没法定位") end
    local found = findHighlight(ui.annotation.annotations or {}, pos0, pos1)
    if found then
        local existing = type(found.note) == "string" and found.note or ""
        if existing ~= "" and hasNote(existing, note) then return _("已在笔记中") end
        found.note = existing == "" and note or existing .. "\n\n" .. note
        local payload = { found }
        if existing == "" then
            payload.nb_highlights_added = -1
            payload.nb_notes_added = 1
        end
        changed(ui, payload)
        return _("已存为笔记")
    end
    local style = ui.view and ui.view.highlight
    if not (style and style.saved_drawer) then return _("这句原文没法定位") end
    local chapter
    if ui.toc then
        chapter = ui.toc:getTocTitleByPage(pos0)
        if chapter == "" then chapter = nil end
    end
    local created = {
        page = pos0, pos0 = pos0, pos1 = pos1, text = quote, note = note,
        drawer = style.saved_drawer, color = style.saved_color, chapter = chapter,
    }
    local index = ui.annotation:addItem(created)
    changed(ui, { created, nb_notes_added = 1, index_modified = index })
    return _("已存为笔记")
end

return Save
