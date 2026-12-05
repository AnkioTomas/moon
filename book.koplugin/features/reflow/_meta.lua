--[[--
feature 元信息：功能开关页的名称、说明与能力清单。约定见 features/init.lua。

@module koplugin.book.features.reflow._meta
--]]

local _ = require("gettext")

return {
    name = _("转为 EPUB"),
    description = _("整本书取出文字，重新识别章节，转成 EPUB 阅读"),
    abilities = { _("重新识别章节、合并断行"), _("TXT 与其它格式通用") },
}
