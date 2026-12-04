--[[-- X-Ray / 翻译设置：往「查词」页追加分节，开关落盘到各自 feature 分区。 --]]

local Assert = require("support.assert")
package.preload["device"] = package.preload["device"] or function() return { screen = { isColorEnabled = function() return false end } } end

package.preload["gettext"] = function() return function(text) return text end end
package.preload["ffi/util"] = function()
    return { template = function(text, value) return (text:gsub("%%1", tostring(value))) end }
end
package.preload["ui.themes.widgets.row"] = function()
    return {
        widget = function(opts) return opts end,
        -- 单选行替身：与 Row.choice 同约定，真实现由 row_spec 测
        choice = function(opts)
            for _idx, item in ipairs(opts.items) do
                if item.value == opts.current and opts.status == nil then opts.status = item.text end
            end
            opts.callback = function()
                require("ui.themes.widgets.list"):new{
                    title = opts.title, items = opts.items, current = opts.current,
                    on_select = function(v) if v ~= nil and v ~= opts.current then opts.on_select(v) end end,
                }:show()
            end
            return opts
        end,
    }
end
local lists = {}
package.preload["ui.themes.widgets.list"] = function()
    return {
        new = function(_self, opts)
            lists[#lists + 1] = opts
            return { show = function() end }
        end,
    }
end
local conf = {
    xray = { book_xray_enabled = true, book_xray_show_marks = true, book_xray_mark_style = "dashed", book_xray_mark_gray = 73, book_xray_mark_opacity = 100, book_xray_mark_offset = 0, book_xray_quality = "standard" },
    translate = { edge_translation_enabled = false },
}
local saved = {}
package.preload["utils.settings"] = function()
    return {
        get = function(owner) return conf[owner:match("[^.]+$")] end,
        save = function(owner) saved[#saved + 1] = owner end,
    }
end
local invalidated = 0
package.preload["features.xray.marks"] = function()
    return { invalidate = function() invalidated = invalidated + 1 end }
end
package.preload["apps/reader/readerui"] = function() return {} end
package.preload["desktop.pages.setting.ai"] = function()
    return { assistantOn = function() return true end, rows = function() return {} end }
end

local updates = 0
local desktop = { updateView = function() updates = updates + 1 end }

package.loaded["features.xray.setting"] = nil
local xray = require("features.xray.setting").entries(desktop)
Assert.len(xray, 1)
Assert.eq(xray[1].group, "reader")
Assert.eq(xray[1].order, 13)
local sections = xray[1].page.sections()
local section, marks = sections[1], sections[2]
Assert.eq(section.title, "识别")
Assert.eq(marks.title, "画线")
Assert.len(section.rows, 4)
Assert.len(marks.rows, 7)
local quality_row = section.rows[4](600)
Assert.eq(quality_row.current, "standard")
Assert.len(quality_row.items, 3)
Assert.eq(quality_row.items[1].value, "save")
Assert.eq(quality_row.items[2].value, "standard")
Assert.eq(quality_row.items[3].value, "high")
quality_row.callback()
Assert.len(lists, 1)
Assert.eq(lists[1].current, "standard")
lists[1].on_select("high")
Assert.eq(conf.xray.book_xray_quality, "high")
Assert.eq(saved[#saved], "features.xray")
Assert.eq(invalidated, 0, "档位不影响画线")
Assert.eq(updates, 1)
Assert.eq(marks.rows[2](600).status, "虚线")
marks.rows[2](600).callback()
lists[#lists].on_select("solid")
Assert.eq(conf.xray.book_xray_mark_style, "solid")
Assert.eq(saved[#saved], "features.xray")
Assert.eq(invalidated, 0, "样式只重画，不作废扫描缓存")
Assert.eq(updates, 2)
Assert.eq(marks.rows[3](600).status, "+0 px")
Assert.eq(marks.rows[4](600).status, "73%")
Assert.eq(marks.rows[5](600).status, "100%")
Assert.eq(require("reader.mark_style").resolve(conf.xray, require("features.xray.setting").KEYS),
    "solid", "换算出样式")
invalidated = 1
section = xray[1].page.sections()[1]
section.rows[1](600).callback()
Assert.is_false(conf.xray.book_xray_enabled)
Assert.eq(invalidated, 2)
marks = xray[1].page.sections()[2]
marks.rows[1](600).callback()
Assert.eq(invalidated, 2, "X-Ray 关闭时画线开关不响应")

package.loaded["ui.themes"] = { colorful = function() return false end }
package.loaded["features.translate.setting"] = nil
local translate = require("features.translate.setting").entries(desktop)
Assert.eq(translate[1].group, "reader")
Assert.eq(translate[1].order, 14)
section = translate[1].page.sections()[1]
Assert.eq(section.title, "翻译")
Assert.len(section.rows, 1, "关闭时不显示常用语言")
section.rows[1](600).callback()
Assert.is_true(conf.translate.edge_translation_enabled)
Assert.eq(saved[#saved], "features.translate")
Assert.len(translate[1].page.sections()[1].rows, 2)

-- 对照翻译是独立分组，颜色和字号直接是页内的单选行，不再开二级弹窗；对照方式在翻译时选，不写进设置。
package.loaded["ui.themes"] = { colorful = function() return false end }
local bilingual = translate[1].page.sections()[2]
Assert.eq(bilingual.title, "对照翻译")
Assert.len(bilingual.rows, 2)
local color_row, scale_row = bilingual.rows[1](600), bilingual.rows[2](600)
Assert.eq(color_row.title, "译文颜色")
Assert.eq(scale_row.title, "译文字号")
Assert.len(color_row.items, 4, "灰度屏没有主题色")
local updates_before = updates
color_row.on_select("#555555")
scale_row.on_select(90)
Assert.eq(conf.translate.bilingual_color, "#555555")
Assert.eq(conf.translate.bilingual_scale, 90)
Assert.is_nil(conf.translate.bilingual_unit, "对照方式不进设置")
Assert.eq(saved[#saved], "features.translate")
Assert.eq(updates, updates_before + 2)
package.loaded["ui.themes"] = { colorful = function() return true end }
Assert.len(translate[1].page.sections()[2].rows[1](600).items, 5)
