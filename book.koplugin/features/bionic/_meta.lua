--[[--
feature 元信息：功能开关页的名称、说明与能力清单。约定见 features/init.lua。

@module koplugin.book.features.bionic._meta
--]]

local _ = require("gettext")

return {
    name = _("仿生阅读"),
    description = _("加粗词首，引导视线快速扫读"),
    abilities = { _("英文词首加粗"), _("中文每段连续汉字首字加粗"), _("生成独立版本，原书保留") },
}
