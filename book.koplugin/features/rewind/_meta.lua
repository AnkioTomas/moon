--[[--
feature 元信息：功能开关页的名称、说明与能力清单。

@module koplugin.book.features.rewind._meta
--]]

local _ = require("gettext")

return {
    name = _("年度回顾"),
    description = _("把一年的阅读编成全屏故事卡，支持生成分享海报与可选 AI 点评"),
    abilities = {
        _("按年统计时长、热力图、书单与阅读节律"),
        _("提炼年度关键词并生成分享海报图"),
        _("已配置 AI 时可选生成年度点评"),
    },
}
