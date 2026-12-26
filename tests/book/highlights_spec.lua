--[[--
book.highlights 离线用例。

@module tests.book.highlights_spec
--]]
---@diagnostic disable: undefined-field, missing-fields, redundant-parameter, missing-parameter, inject-field, assign-type-mismatch, param-type-mismatch, cast-type-mismatch, return-type-mismatch, cast-local-type

local Assert = require("support.assert")
local notes_stamp, full_reads = "2:100", 0

package.preload["reader.session"] = function()
    return { current = function() return nil end }
end
package.preload["book.note_db"] = function()
    return {
        get = function(_, stable_id, chapter_idx)
            if stable_id == "book-1" and chapter_idx == 0 then
                return {
                    payload = '[{"drawer":"lighten","text":"划线句子","chapter":"序章","pageno":3}]',
                }
            end
            if stable_id == "book-3" then
                return { payload = '{"authoritative":true,"items":[权威快照]}' }
            end
            return nil
        end,
        stamp = function() return notes_stamp end,
        allWithBook = function()
            full_reads = full_reads + 1
            return {
                {
                    source_id = "moon",
                    stable_id = "book-1",
                    payload = '[{"drawer":"lighten","text":"划线句子","chapter":"序章","pageno":3}]',
                    title = "活着",
                    authors = "余华",
                },
                {
                    source_id = "moon",
                    stable_id = "book-2",
                    payload = '[{"drawer":"lighten","text":"另一句","chapter":"尾声"}]',
                    title = "兄弟",
                    authors = "余华",
                },
            }
        end,
    }
end
package.preload["utils.json"] = function()
    return {
        decode = function(s)
            if s:find("划线") then
                return { { drawer = "lighten", text = "划线句子", chapter = "序章", pageno = 3 } }
            end
            if s:find("权威快照") then
                return { authoritative = true, items = { { drawer = "lighten", text = "权威句子" } } }
            end
            if s:find("另一句") then
                return { { drawer = "lighten", text = "另一句", chapter = "尾声" } }
            end
            return nil
        end,
    }
end
package.preload["l10n"] = function()
    return { apply = function() end }
end
package.preload["gettext"] = function()
    return function(s) return s end
end

local Highlights = require("book.highlights")
local items = Highlights.collect("moon", "book-1", 0)
Assert.eq(#items, 1)
Assert.eq(items[1].text, "划线句子")
local text, source = Highlights.pick("moon", "book-1", 0, 1)
Assert.eq(text, "划线句子")
Assert.is_true(source and source:find("序章"))

-- 权威快照 { items, authoritative } 与裸数组同样能取出条目。
local authoritative = Highlights.collect("moon", "book-3", 0)
Assert.len(authoritative, 1)
Assert.eq(authoritative[1].text, "权威句子")

local all = Highlights.collectAll()
Assert.len(all, 2)
Assert.eq(all[1].author, "余华")
Assert.eq(all[1].title, "活着")

full_reads = 0
local first = Highlights.random("不存在")
Assert.is_true(first.text == "划线句子" or first.text == "另一句")
local other = Highlights.random(first.text)
Assert.is_true(other.text ~= first.text)
Assert.eq(full_reads, 1, "notes 表没变不重读全表")
notes_stamp = "3:101"
Highlights.random()
Assert.eq(full_reads, 2, "notes 表变了重读")

return true
