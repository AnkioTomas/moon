--[[--
feature 元信息：功能开关页的名称、说明与能力清单。约定见 features/init.lua。

@module koplugin.book.features.typeset._meta
--]]

local _ = require("gettext")

return {
    name = _("排版"),
    description = _("为排版文档自由混搭段落、行距、标题、边距、链接、图表等样式，不修改书籍文件"),
    abilities = {
        _("段落、页面、文字、标题与引用、链接图片表格五组，每项单独选，改完即时重排"),
        _("以样式表形式叠加，不改书籍文件，随时换回原样"),
        _("你自己的样式微调优先级更高"),
    },
}
