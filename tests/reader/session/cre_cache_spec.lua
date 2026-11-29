--[[--
切章缓存：小 HTML 补到引擎肯查找的大小，注释不改正文。

@module tests.reader.session.cre_cache_spec
--]]
---@diagnostic disable: undefined-field

local Assert = require("support.assert")
local Config = require("support.config")
local lfs = require("libs/libkoreader-lfs")

local dir = Config.dir() .. "/cre-cache-spec"
lfs.mkdir(dir)

local function write(name, body)
    local path = dir .. "/" .. name
    local file = assert(io.open(path, "wb"))
    file:write(body)
    file:close()
    return path
end

local CreCache = require("reader.session.cre_cache")

local small = write("1.html", "<h1>章</h1><p>正文</p>")
local before = assert(io.open(small, "rb")):read("*a")
local size = CreCache.ensureSize(small)
Assert.is_true(size >= 65537)
local after = assert(io.open(small, "rb")):read("*a")
Assert.eq(after:sub(1, #before), before)
Assert.is_true(after:sub(#before + 1, #before + 4) == "<!--")
Assert.eq(after:sub(-3), "-->")
Assert.eq(CreCache.ensureSize(small), size, "第二次不再加长")

local exact = write("edge.html", string.rep("a", 65536))
local exact_before = assert(io.open(exact, "rb")):read("*a")
local exact_size = CreCache.ensureSize(exact)
Assert.is_true(exact_size >= 65537)
Assert.eq(assert(io.open(exact, "rb")):read("*a"):sub(1, 65536), exact_before)

local big = write("big.html", string.rep("b", 65537))
Assert.eq(CreCache.ensureSize(big), 65537)
Assert.eq(assert(io.open(big, "rb")):read("*a"), string.rep("b", 65537))

local temp = write("temp.html", "<!--moon:temp--><p>未购买</p>")
local temp_body = assert(io.open(temp, "rb")):read("*a")
Assert.is_nil(CreCache.ensureSize(temp))
Assert.eq(assert(io.open(temp, "rb")):read("*a"), temp_body)

Assert.is_nil(CreCache.ensureSize(write("page.epub", "not html")))
Assert.is_nil(CreCache.ensureSize(dir .. "/missing.html"))

CreCache.finish(small)
CreCache.stop()
