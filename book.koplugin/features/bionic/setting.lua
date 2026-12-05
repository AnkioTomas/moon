--[[--
仿生阅读配置键（settings/bionic.lua）。没有设置页条目，只声明默认值。

@module koplugin.book.features.bionic.setting
--]]

local Setting = {}

--- 章节源按书开关：["<source_id>:<stable_id>"] = true。
Setting.defaults = {
    chapter = {},
}

return Setting
