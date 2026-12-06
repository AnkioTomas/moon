--[[-- utils.version：语义化版本比较与 moon_source 抠字段。 --]]

local Assert = require("support.assert")
local Version = require("utils.version")

Assert.eq(Version.stripV("v1.2.3"), "1.2.3")
Assert.eq(Version.stripV("1.2.3"), "1.2.3")

Assert.eq(Version.compare("1.2.3", "1.2.3"), 0)
Assert.eq(Version.compare("1.2.4", "1.2.3"), 1)
Assert.eq(Version.compare("1.2.3", "1.2.4"), -1)
Assert.eq(Version.compare("1.2", "1.1.9"), 1)
Assert.eq(Version.compare("1.0.0", "1.0.0-beta.1"), 1)
Assert.eq(Version.compare("1.0.0-beta.1", "1.0.0"), -1)
Assert.is_nil(Version.compare("2026.05", "2026.04"), "KOReader 月发号不参与")
Assert.is_nil(Version.compare("nope", "1.0.0"))

Assert.is_true(Version.atLeast("0.8.9", "0.8.9"))
Assert.is_true(Version.atLeast("0.8.10", "0.8.9"))
Assert.is_false(Version.atLeast("0.8.5", "0.8.9"))
Assert.is_true(Version.atLeast("0.0.0-dev", "9.9.9"), "开发树不拦")
Assert.is_true(Version.atLeast("1.0.0", nil))
Assert.is_true(Version.atLeast("1.0.0", ""))

Assert.eq(Version.moonRequirement('return { api = 1, moon = "0.8.9", provides = {} }'), "0.8.9")
Assert.eq(Version.moonRequirement("return {\n    moon = '0.8.10-native.1',\n}"), "0.8.10-native.1")
Assert.is_nil(Version.moonRequirement('return { api = 1 }'))
Assert.is_nil(Version.moonRequirement(nil))
