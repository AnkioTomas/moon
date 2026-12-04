--[[--
排版预设：一组维度取值，整套套用（先还原再设），不在 values 里的维度保持原样。键与 styles.lua 的维度 key 对应。

@module koplugin.book.features.typeset.presets
--]]

local _ = require("gettext")

---@class BookTypesetPreset
---@field id string
---@field name string
---@field values table<string, string>

---@type BookTypesetPreset[]
return {
    {
        id = "compact", name = _("紧凑"),
        values = { indent = "one", flush = "on", spacing = "none", leading = "tight", align = "justify",
                   heading = "left", quote = "indent", detail = "tidy" },
    },
    {
        id = "book", name = _("书页"),
        values = { indent = "two", flush = "on", dropcap = "two", spacing = "none", leading = "normal", align = "justify",
                   heading = "rule", quote = "bar", detail = "tidy" },
    },
    {
        id = "loose", name = _("宽松"),
        values = { indent = "none", spacing = "half", leading = "wide", align = "left",
                   heading = "left", quote = "bar", detail = "tidy" },
    },
}
