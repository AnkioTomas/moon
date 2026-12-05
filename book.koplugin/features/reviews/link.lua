--[[--
关联书目：按书名、作者搜索，选一本存进本书 sidecar；已关联时可更换或解除。

@module koplugin.book.features.reviews.link
--]]

require("l10n").apply()

local Linked = require("features.reviews.linked")
local UIManager = require("ui/uimanager")
local Toast = require("ui.themes.widgets.toast")
local T = require("ffi/util").template
local _ = require("gettext")

local Link = {}

---@param text string
local function toast(text)
    Toast:new{ text = text, timeout = 2 }:show()
end

--- 改了关联就重画，标记层按新目标重拉。
---@param ui table
local function repaint(ui)
    UIManager:setDirty(ui.dialog, "ui")
end

---@return BookIdentity|nil
local function identityOf()
    local cur = require("reader.session").current()
    return cur and cur.identity
end

--- 章会话（微信读书、京东读书）每章是独立文档，关联按书存；本地书存 doc_settings。
---@param ui table ReaderUI
---@param identity BookIdentity|nil
---@return ReviewLink|nil
local function readLink(ui, identity)
    if identity and identity.chapter_idx then return Linked.getFor(identity) end
    return Linked.get(ui)
end

---@param ui table ReaderUI
---@param identity BookIdentity|nil
---@param link ReviewLink|nil nil = 解除关联
local function writeLink(ui, identity, link)
    if identity and identity.chapter_idx then
        Linked.setFor(identity, link)
    else
        Linked.set(ui, link)
    end
end

--- 作者和译者拼成一行。译本的作者经常一样，译者才是区分字段。
--- 作者串里已经带了这个译者（有的书源把「王语之 译」写进 author）就不再拼一次。
---@param book { author: string|nil, translator: string|nil }
---@return string|nil
function Link.credit(book)
    local author = type(book.author) == "string" and book.author:gsub("[\r\n]+", " ") or ""
    local translator = type(book.translator) == "string" and book.translator:match("^%s*(.-)%s*$") or ""
    if translator ~= "" and not author:find(translator, 1, true) then
        if not translator:find("译$") then translator = translator .. " 译" end
        author = author == "" and translator or (author .. " / " .. translator)
    end
    author = author:match("^%s*(.-)%s*$") or ""
    if author == "" then return nil end
    return author
end

---@param ui table
---@param source ParagraphReviewSource
---@param book ParagraphLendBook
---@param identity BookIdentity|nil
local function choose(ui, source, book, identity)
    writeLink(ui, identity, { source_id = source.id, book_id = book.book_id, title = book.title, author = book.author })
    repaint(ui)
    if source:paragraphReviewsEnabled() then
        toast(T(_("已关联「%1」"), book.title))
    else
        toast(T(_("已关联。在%1设置中打开「显示段评」后显示"), require("features.reviews.lender").label(source.id)))
    end
end

--- 输入书名和作者 → 搜索 → 选书。作者可空，用来从同名书里收窄。
---@param ui table
---@param source ParagraphReviewSource
---@param identity BookIdentity|nil
local function search(ui, source, identity)
    local props = ui.doc_props or {}
    require("ui.themes.widgets.input"):new{
        title = T(_("搜索%1书目"), require("features.reviews.lender").label(source.id)),
        fields = {
            { text = props.title or "", hint = _("书名") },
            { hint = _("作者") },
        },
        callback = function(title, author)
            local Text = require("utils.text")
            if Text.trim(title or "") == "" and Text.trim(author or "") == "" then
                toast(_("请输入书名或作者"))
                return
            end
            if not require("ui/network/manager"):isConnected() then
                toast(_("未联网，无法搜索"))
                return
            end
            require("features.reviews.lender").search(source, title, function(books, err)
                if not books then
                    toast(err or _("搜索失败"))
                    return
                end
                if #books == 0 then
                    toast(_("没有找到这本书"))
                    return
                end
                local items = {}
                for i, book in ipairs(books) do
                    items[i] = {
                        text = book.title,
                        subtitle = Link.credit(book),
                        callback = function() choose(ui, source, book, identity) end,
                    }
                end
                require("ui.themes.widgets.list"):new{ title = T(_("选择%1书目"), require("features.reviews.lender").label(source.id)), items = items }:show()
            end, author)
        end,
    }:show()
end

--- 当前文档能关联：排版引擎文档（EPUB、AZW3、TXT、FB2…，不含 PDF / 漫画）。
--- 微信读书的书也放开：自己上传的书在平台上没有段评，要借正版那本；本章自己有段评时不借。
---@param ui table ReaderUI
---@return boolean
function Link.available(ui)
    local identity = identityOf()
    -- 订阅文章（ephemeral 源）不是书，没有可关联的书目。
    if not identity or identity.ephemeral then return false end
    if not require("features.reviews.lender").registered() then return false end
    return Linked.supported(ui.document)
end

--- 快捷面板入口。
---@param ui table ReaderUI
function Link.open(ui)
    local Lender = require("features.reviews.lender")
    local identity = identityOf()
    local link = readLink(ui, identity)

    --- 用某个来源搜索；没登录先提示。
    local function searchWith(id)
        local source = Lender.get(id)
        if not source then return end
        if not source:configured() then
            toast(T(_("请先登录%1"), Lender.label(id)))
            return
        end
        search(ui, source, identity)
    end

    --- 多个来源时先选借谁的段评，只有一个直接搜。
    local function pickAndSearch()
        local list = Lender.list()
        if #list <= 1 then
            searchWith(list[1] and list[1].id)
            return
        end
        local items = {}
        for i, item in ipairs(list) do
            items[i] = { text = item.label, callback = function() searchWith(item.id) end }
        end
        require("ui.themes.widgets.list"):new{ centered = true, title = _("选择段评来源"), items = items }:show()
    end

    if not link then
        pickAndSearch()
        return
    end
    require("ui.themes.widgets.list"):new{
        centered = true,
        title = T(_("已关联：%1"), link.title),
        items = {
            { text = _("更换关联"), callback = pickAndSearch },
            { text = _("解除关联"), callback = function()
                writeLink(ui, identity, nil)
                repaint(ui)
                toast(_("已解除关联"))
            end },
        },
    }:show()
end

return Link
