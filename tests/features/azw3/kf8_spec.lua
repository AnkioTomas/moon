---@diagnostic disable: undefined-field, missing-fields, redundant-parameter, missing-parameter, inject-field, assign-type-mismatch, param-type-mismatch, cast-type-mismatch, return-type-mismatch, cast-local-type

--[[-- features.azw3.kf8：独立 KF8 重建 HTML / 资源 / 目录 / 元数据 --]]

local Assert = require("support.assert")
local Fixture = require("support.kf8_fixture")
local Config = require("support.config")

package.loaded["features.azw3.kf8"] = nil
local Kf8 = require("features.azw3.kf8")

local root = Config.dir() .. "/kf8_spec"
os.execute("rm -rf '" .. root .. "' && mkdir -p '" .. root .. "'")

local function readFile(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

local function has(s, sub)
    Assert.is_true(s ~= nil and s:find(sub, 1, true) ~= nil, "missing: " .. sub)
end

local function extract(name, opts)
    local book = root .. "/" .. name .. ".azw3"
    local dir = root .. "/" .. name
    os.execute("mkdir -p '" .. dir .. "'")
    Fixture.write(book, opts)
    return Kf8.extract(book, dir), dir
end

local function checkBook(info, dir)
    Assert.eq(info.html, "book.html")
    Assert.eq(info.cover, "res0001.jpg")
    Assert.eq(info.metadata.title, Fixture.TITLE)
    Assert.eq(info.metadata.author, Fixture.AUTHOR)
    Assert.is_nil(info.metadata.cover_offset, "内部字段不外泄")

    local html = readFile(dir .. "/book.html")
    has(html, "<title>测试书</title>")
    has(html, '<link rel="stylesheet" type="text/css" href="flow0001.css"/>')
    has(html, '<a id="azwfid0000"></a><p>第一章 开头 Hello Hello Hello</p><img src="res0001.jpg"/>')
    has(html, '<div style="background:url(res0001.jpg); color:red">bg</div>')
    -- 第二部分插入点落在 <body> 标签里，按 aid 修到标签之后
    has(html, '<a id="azwfid0001"></a><p>第二章 <a href="#azwfid0000">回到开头</a></p>')
    Assert.is_nil(html:find("kindle:", 1, true), "不残留 kindle: 引用")
    Assert.is_nil(html:find("<head><link", 1, true), "各部分的 head 不进正文")

    Assert.eq(readFile(dir .. "/res0001.jpg"), "\255\216\255\224fake-jpeg")
    has(readFile(dir .. "/flow0001.css"), "url(res0001.jpg)")

    -- NCX 按层级存，输出按正文顺序：同一位置父级在前
    Assert.len(info.toc, 3)
    Assert.eq(info.toc[1].title, "第一章")
    Assert.eq(info.toc[1].depth, 1)
    Assert.eq(info.toc[1].anchor, "#azwfid0000")
    Assert.eq(info.toc[2].title, "第一节")
    Assert.eq(info.toc[2].depth, 2)
    Assert.eq(info.toc[3].title, "第二章")
    Assert.eq(info.toc[3].anchor, "#azwfid0001")
end

-- 无压缩
do
    local info, dir = extract("plain", { compression = 1 })
    checkBook(info, dir)
end

-- PalmDOC + 多字节尾巴：解压结果与无压缩一致
do
    local info, dir = extract("palmdoc", { compression = 2, extra_flags = 1 })
    checkBook(info, dir)
    Assert.eq(readFile(dir .. "/book.html"), readFile(root .. "/plain/book.html"))
end

-- 头里的文本长度偏小：正文缓冲按需扩容，结果不变
do
    local info, dir = extract("short_len", { compression = 2, text_length = 16 })
    checkBook(info, dir)
    Assert.eq(readFile(dir .. "/book.html"), readFile(root .. "/plain/book.html"))
end

-- MOBI6 / 合并文件：不是独立 KF8，交回 CREngine
do
    local info, dir = extract("mobi6", { version = 6 })
    Assert.is_nil(info)
    Assert.is_nil(readFile(dir .. "/book.html"), "不写任何产物")
end

-- MOBI6 头里「首个非正文记录」是 0xFFFFFFFF（漫画转换器产物）：CREngine 读不了
do
    local function u32(raw, o) return raw:byte(o + 1) * 16777216 + raw:byte(o + 2) * 65536 + raw:byte(o + 3) * 256 + raw:byte(o + 4) end
    local function bad(name, pad)
        local book = root .. "/" .. name .. ".mobi"
        local dir = root .. "/" .. name
        os.execute("mkdir -p '" .. dir .. "'")
        Fixture.write(book, { version = 6 })
        local raw = readFile(book)
        local count = raw:byte(77) * 256 + raw:byte(78)
        local table_end = 78 + count * 8
        local entries = {}
        for i = 0, count - 1 do
            local o = 78 + i * 8
            local shifted = u32(raw, o) + pad
            entries[#entries + 1] = string.char(math.floor(shifted / 16777216) % 256, math.floor(shifted / 65536) % 256,
                math.floor(shifted / 256) % 256, shifted % 256) .. raw:sub(o + 5, o + 8)
        end
        local body = raw:sub(1, 78) .. table.concat(entries) .. raw:sub(table_end + 1, u32(raw, 78)) ..
            string.rep("\0", pad) .. raw:sub(u32(raw, 78) + 1)
        local record0 = u32(body, 78)
        local at = record0 + 80
        body = body:sub(1, at) .. "\255\255\255\255" .. body:sub(at + 5)
        local f = assert(io.open(book, "wb"))
        f:write(body)
        f:close()
        return book, dir, body, at
    end

    -- 字节落在 partialMD5 采样窗口里：不动原文件，存改好头的副本
    local book, dir, body, at = bad("mobi6_ffff_copy", 0)
    local info = Kf8.extract(book, dir)
    Assert.eq(info.html, "book.mobi")
    local copy = readFile(dir .. "/book.mobi")
    Assert.eq(#copy, #body)
    Assert.eq(copy:sub(at + 1, at + 4), "\0\0\0\2", "改成正文记录数 + 1（夹具正文 1 条）")
    Assert.eq(copy:sub(1, at), body:sub(1, at))
    Assert.eq(copy:sub(at + 5), body:sub(at + 5))
    Assert.eq(readFile(book), body, "原文件不改")

    -- 采样窗口之外：原地改四字节，不复制整本，info 为 nil 交回 CREngine
    book, dir, body, at = bad("mobi6_ffff_inplace", 2000)
    Assert.is_nil(Kf8.extract(book, dir))
    Assert.is_nil(readFile(dir .. "/book.mobi"), "不复制")
    local fixed = readFile(book)
    Assert.eq(#fixed, #body)
    Assert.eq(fixed:sub(at + 1, at + 4), "\0\0\0\2")
    Assert.eq(fixed:sub(1, at), body:sub(1, at))
    Assert.eq(fixed:sub(at + 5), body:sub(at + 5))
end

-- DRM：明确报错
do
    Assert.errors(function() extract("drm", { encryption = 2 }) end, "DRM")
end

-- 非 MOBI / 截断文件：报错而不是产出坏 HTML
do
    local junk = root .. "/junk.azw3"
    local f = assert(io.open(junk, "wb"))
    f:write("PK\3\4 not a mobi")
    f:close()
    Assert.errors(function() Kf8.extract(junk, root) end, "BOOKMOBI")

    local book = root .. "/cut.azw3"
    Fixture.write(book)
    local raw = readFile(book)
    f = assert(io.open(book, "wb"))
    f:write(raw:sub(1, 400))
    f:close()
    Assert.errors(function() Kf8.extract(book, root) end)
end

-- probe：只读头部与封面记录；正文解压失败（缺 HUFF 表 / DRM）也能取元数据，MOBI6 返回 nil，坏文件报错
do
    local book = root .. "/probe.azw3"
    Fixture.write(book, { compression = 2 })
    local info = Kf8.probe(book)
    Assert.eq(info.metadata.title, Fixture.TITLE)
    Assert.eq(info.metadata.author, Fixture.AUTHOR)
    Assert.is_nil(info.metadata.cover_offset, "内部字段不外泄")
    Assert.eq(info.cover_data, "\255\216\255\224fake-jpeg")

    -- 夹具标了 HUFF 压缩但没有 HUFF/CDIC 记录：probe 仍可读头，extract 报缺表
    Fixture.write(book, { compression = 0x4448 })
    Assert.eq(Kf8.probe(book).metadata.title, Fixture.TITLE)
    Assert.errors(function() Kf8.extract(book, root) end, "HUFF/CDIC")
    Fixture.write(book, { encryption = 2 })
    Assert.eq(Kf8.probe(book).metadata.title, Fixture.TITLE)

    Fixture.write(book, { version = 6 })
    Assert.is_nil(Kf8.probe(book))
    Assert.errors(function() Kf8.probe(root .. "/junk.azw3") end, "BOOKMOBI")
    Assert.errors(function() Kf8.probe(root .. "/cut.azw3") end)
end

os.execute("rm -rf '" .. root .. "'")
return true
