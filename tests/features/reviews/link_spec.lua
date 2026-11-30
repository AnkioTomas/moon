--[[-- features.reviews.link：哪些书能关联书城版。 --]]

local Assert = require("support.assert")
require("utils.extension").add("reader.paragraph_lender", { id = "wechat", label = "微信读书" })
local Stubs = require("support.stubs")
Stubs.install()
package.preload["ui.themes.widgets.toast"] = function() return {} end
package.preload["l10n"] = function() return { apply = function() end } end

local identity
local real_session = package.loaded["reader.session"]
package.loaded["reader.session"] = { current = function() return identity and { identity = identity } end }
local Link = require("features.reviews.link")
local ui = { document = { getPageXPointer = function() end, findText = function() end } }

identity = { source_id = "wechat", stable_id = "CB_9", chapter_idx = 1 }
Assert.is_true(Link.available(ui), "微信读书的书放开（上传书借正版段评）")
identity = { source_id = "jdread", stable_id = "30", chapter_idx = 1 }
Assert.is_true(Link.available(ui), "京东读书可关联")
identity = { source_id = "local", stable_id = "/a.epub" }
Assert.is_true(Link.available(ui))
Assert.is_false(Link.available({ document = { getPageXPointer = function() end } }), "PDF 不行")
identity = { source_id = "subscribe", stable_id = "3", chapter_idx = 1, ephemeral = true }
Assert.is_false(Link.available(ui), "订阅文章不能关联")
identity = nil
Assert.is_false(Link.available(ui))
package.loaded["reader.session"] = real_session

Assert.eq(Link.credit({ author = "[俄]陀思妥耶夫斯基", translator = "曾思艺" }),
    "[俄]陀思妥耶夫斯基 / 曾思艺 译", "译者补在作者后面")
Assert.eq(Link.credit({ author = "[俄]陀思妥耶夫斯基著 王语之 译", translator = "王语之" }),
    "[俄]陀思妥耶夫斯基著 王语之 译", "作者串里已有译者不再拼")
Assert.eq(Link.credit({ author = "陀思妥耶夫斯基", translator = "荣如德;刘晨" }),
    "陀思妥耶夫斯基 / 荣如德;刘晨 译")
Assert.eq(Link.credit({ author = "余华" }), "余华", "没有译者只显示作者")
Assert.eq(Link.credit({ author = "[俄]陀思妥耶夫斯基著\n王语之 译" }),
    "[俄]陀思妥耶夫斯基著 王语之 译", "作者里的换行收成一行")
Assert.eq(Link.credit({ translator = "曾思艺" }), "曾思艺 译", "只有译者")
Assert.is_nil(Link.credit({}), "作者译者都空")
