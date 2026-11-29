--[[--
插件配置哪些默认同步：屏幕和本机项关，阅读偏好开，用户改过的覆盖默认。

@module tests.moon_sync.configs_spec
--]]

local Assert = require("support.assert")
local Configs = require("moon_sync.configs")

Assert.is_false(Configs.syncs(nil, "ui"), "界面默认留在本机")
Assert.is_false(Configs.syncs(nil, "home"))
Assert.is_false(Configs.syncs(nil, "utils"), "设备名称不跟着走")
Assert.is_false(Configs.syncs(nil, "remote"))
Assert.is_true(Configs.syncs(nil, "reader"))
Assert.is_true(Configs.syncs(nil, "ai"))
Assert.is_false(Configs.syncs(nil, "brand_new"), "不认识的文件默认关")
Assert.is_true(Configs.syncs({ ui = true }, "ui"), "用户打开后才同步")
Assert.is_false(Configs.syncs({ reader = false }, "reader"))

local items = Configs.items(nil, { moon = true, zlib = true }, { "moon", "zlib", "zz_extra" })
local by_id = {}
for _idx, item in ipairs(items) do
    Assert.is_nil(by_id[item.id], "不重复")
    by_id[item.id] = item
end
Assert.is_nil(by_id.moon, "登录凭证不进这张表")
Assert.is_nil(by_id.zlib)
Assert.is_nil(by_id.moon_sync)
Assert.is_true(by_id.ui.device)
Assert.is_false(by_id.ui.on)
Assert.is_false(by_id.reader.device)
Assert.is_true(by_id.reader.on)
Assert.is_true(by_id.zz_extra.device, "磁盘上多出来的默认留在本机")
Assert.is_false(by_id.zz_extra.on)
Assert.is_true(items[1].device, "本机项排在前面")
