--[[--
feature 元信息：功能开关页的名称、说明与能力清单。约定见 features/init.lua。

@module koplugin.book.features.underline._meta
--]]

local _ = require("gettext")

return {
    name = _("正文横线"),
    description = _("为排版文档的可见文字行绘制可调节的阅读横线"),
    abilities = {
        _("实线、虚线、点线、波浪线、双线"),
        _("整行或仅文字宽度，可调位置、长度、粗细与深浅"),
        _("全局生效，阅读快捷面板一键开关"),
    },
}
