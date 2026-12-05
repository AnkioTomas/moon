--[[--
feature 元信息：功能开关页的名称、说明与能力清单。约定见 features/init.lua。

@module koplugin.book.features.vertical._meta
--]]

local _ = require("gettext")

return {
    name = _("竖排阅读"),
    description = _("把页面旋转 90° 竖着读（实验）"),
    abilities = { _("按书开关，不影响其它书"), _("需配合旋转 90° 的字体"), _("划线、查词、链接随页面旋转") },
}
