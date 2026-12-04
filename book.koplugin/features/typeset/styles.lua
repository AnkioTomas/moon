--[[--
排版选项：分组 → 维度 → 选项，选项就是一段 CSS，各维度互不干扰、自由混搭。加选项只加一行数据。

选 `off` = 该维度不改，保持书自带。CSS 经 `document.setStyleSheet` 的 appended 参数叠加，排在用户样式微调之前，
用户自己的微调能盖过这里；书自带样式优先级可能更高，故全部带 !important。同一分组内后面的维度可以盖过前面的。
只用 CREngine 认的属性。

@module koplugin.book.features.typeset.styles
--]]

local _ = require("gettext")

---@class BookTypesetOption
---@field value string
---@field text string
---@field css string|nil

---@class BookTypesetDimension
---@field key string 设置键
---@field title string
---@field options BookTypesetOption[]

---@class BookTypesetGroup
---@field id string
---@field title string
---@field dimensions BookTypesetDimension[]

local OFF = { value = "off", text = _("保持原样") }

---@param value string
---@param text string
---@param css string
---@return BookTypesetOption
local function opt(value, text, css)
    return { value = value, text = text, css = css .. "\n" }
end

-- 与 KOReader「页内 EPUB 脚注」同一套选择器；和「脚注弹窗」互斥，开着弹窗时别选。
local FOOTNOTE = table.concat({
    '*[type~="note"], *[type~="endnote"], *[type~="footnote"], *[type~="rearnote"],',
    '*[role~="doc-note"], *[role~="doc-endnote"], *[role~="doc-footnote"], *[role~="doc-rearnote"]',
    "{ -cr-only-if: -fb2-document; -cr-hint: footnote-inpage; margin: 0 !important; }",
}, "\n")

---@type BookTypesetGroup[]
return {
    {
        id = "paragraph", title = _("段落"),
        dimensions = {
            { key = "indent", title = _("首行缩进"), options = {
                OFF,
                opt("none", _("不缩进"), "p { text-indent: 0 !important; }"),
                opt("one", _("缩进一格"), "p { text-indent: 1em !important; }"),
                opt("two", _("缩进两格"), "p { text-indent: 2em !important; }"),
            } },
            { key = "flush", title = _("标题后首段"), options = {
                OFF,
                opt("on", _("不缩进"), "h1 + p, h2 + p, h3 + p, h4 + p, hr + p { text-indent: 0 !important; }"),
            } },
            { key = "dropcap", title = _("首字下沉"), options = {
                OFF,
                opt("two", _("下沉两行"),
                    "h1 + p::first-letter, h2 + p::first-letter, hr + p::first-letter { initial-letter: 2 !important; }"),
                opt("three", _("下沉三行"),
                    "h1 + p::first-letter, h2 + p::first-letter, hr + p::first-letter { initial-letter: 3 !important; }"),
            } },
            { key = "spacing", title = _("段间距"), options = {
                OFF,
                opt("none", _("无间距"), "p { margin-top: 0 !important; margin-bottom: 0 !important; }"),
                opt("half", _("半行"), "p { margin-top: 0 !important; margin-bottom: 0.5em !important; }"),
                opt("full", _("一行"), "p { margin-top: 0 !important; margin-bottom: 1em !important; }"),
            } },
            { key = "leading", title = _("行距"), options = {
                OFF,
                opt("tight", _("紧凑"), "p, li { line-height: 1.25 !important; }"),
                opt("normal", _("适中"), "p, li { line-height: 1.4 !important; }"),
                opt("relaxed", _("舒适"), "p, li { line-height: 1.55 !important; }"),
                opt("wide", _("宽松"), "p, li { line-height: 1.7 !important; }"),
            } },
            { key = "align", title = _("对齐"), options = {
                OFF,
                opt("justify", _("两端对齐"), "p { text-align: justify !important; }"),
                opt("left", _("左对齐"), "p { text-align: left !important; }"),
            } },
        },
    },
    {
        id = "page", title = _("页面"),
        dimensions = {
            { key = "footnote", title = _("脚注"), options = {
                OFF,
                opt("inpage", _("页底显示"), FOOTNOTE),
                opt("small", _("页底显示（小字）"),
                    FOOTNOTE .. "\n*, autoBoxing { -cr-hint: late; -cr-only-if: -fb2-document inpage-footnote; font-size: 0.8urem !important; }"),
            } },
            { key = "margin", title = _("出版方边距"), options = {
                OFF,
                opt("body", _("忽略页边距"), "body { margin: 0 !important; }"),
                opt("horizontal", _("忽略左右边距"), "* { margin-left: 0 !important; margin-right: 0 !important; }"),
            } },
            { key = "pagebreak", title = _("分页"), options = {
                OFF,
                opt("chapter", _("章首另起一页"), "h1 { page-break-before: always !important; }"),
            } },
        },
    },
    {
        id = "text", title = _("文字"),
        dimensions = {
            { key = "font", title = _("出版方字体字号"), options = {
                OFF,
                opt("family", _("忽略字体"),
                    "* { font-family: inherit !important; }\nlisting, plaintext, xmp, samp, tt, kbd, pre, code { font-family: monospace !important; }"),
                opt("size", _("忽略字号"), "* { font-size: inherit !important; }"),
            } },
            { key = "detail", title = _("版面细节"), options = {
                OFF,
                opt("tidy", _("整理"), table.concat({
                    "hr { margin: 1.2em 30% !important; border: 0 !important; border-top: 1px solid #000 !important; }",
                    "figcaption, caption { text-align: center !important; text-indent: 0 !important; font-size: 0.85em !important; margin-top: 0.4em !important; }",
                    "li, dd { text-indent: 0 !important; margin: 0.15em 0 !important; }",
                    "li p, dd p { text-indent: 0 !important; margin: 0 !important; }",
                    "pre, code { text-indent: 0 !important; text-align: left !important; }",
                }, "\n")),
            } },
        },
    },
    {
        id = "heading", title = _("标题与引用"),
        dimensions = {
            { key = "heading", title = _("标题"), options = {
                OFF,
                opt("center", _("居中"),
                    "h1, h2, h3 { text-align: center !important; text-indent: 0 !important; margin: 1.4em 0 0.9em 0 !important; line-height: 1.3 !important; }"),
                opt("rule", _("居中加线"),
                    "h1, h2, h3 { text-align: center !important; text-indent: 0 !important; margin: 1.4em 0 0.9em 0 !important; padding-bottom: 0.3em !important; border-bottom: 1px solid #000 !important; line-height: 1.3 !important; }"),
                opt("left", _("左对齐加粗"),
                    "h1, h2, h3, h4, h5, h6 { text-align: left !important; text-indent: 0 !important; font-weight: bold !important; margin: 1em 0 0.4em 0 !important; line-height: 1.25 !important; }"),
            } },
            { key = "quote", title = _("引用"), options = {
                OFF,
                opt("bar", _("左侧竖线"),
                    "blockquote { margin: 0.7em 0 0.7em 1.2em !important; padding-left: 0.8em !important; border-left: 2px solid #000 !important; }\nblockquote p { text-indent: 0 !important; }"),
                opt("indent", _("整体缩进"),
                    "blockquote { margin: 0.6em 1.5em !important; }\nblockquote p { text-indent: 0 !important; }"),
            } },
        },
    },
    {
        id = "media", title = _("链接、图片与表格"),
        dimensions = {
            { key = "link", title = _("链接"), options = {
                OFF,
                opt("black", _("黑色"), "a, a * { color: black !important; }"),
                opt("underline", _("黑色加下划线"),
                    "a, a * { color: black !important; }\na[href], a[href] * { text-decoration: underline !important; }"),
            } },
            { key = "image", title = _("图片"), options = {
                OFF,
                opt("full", _("整宽"),
                    "img { text-align: center !important; text-indent: 0 !important; display: block !important; width: 100% !important; }"),
            } },
            { key = "table", title = _("表格"), options = {
                OFF,
                opt("full", _("整宽"), "table { width: 100% !important; }"),
                opt("border", _("显示边框"),
                    "table, tcaption, tr, th, td { border: black solid 1px; border-collapse: collapse; }"),
            } },
        },
    },
}
