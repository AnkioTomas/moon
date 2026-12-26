--[[--
月读同步的本机记录：上一轮见过的远端修改时间和内容哈希，一类数据一个缓存文件。
丢了只会让下一轮多核对一遍，不影响数据。

@module koplugin.book.moon_sync.seen
--]]

local Fs = require("utils.fs")
local Paths = require("utils.paths")

local Seen = {}

---@param name string 缓存文件名
---@return table
function Seen.load(name)
    local raw = Fs.read(Paths.cacheDir() .. "/" .. name)
    if type(raw) ~= "string" or raw == "" then return {} end
    local ok, doc = pcall(require("utils.json").decode, raw)
    if not ok or type(doc) ~= "table" then return {} end
    return doc
end

---@param name string
---@param seen table
function Seen.save(name, seen)
    if not Paths.ensureDir(Paths.cacheDir()) then return end
    local file = io.open(Paths.cacheDir() .. "/" .. name, "wb")
    if not file then return end
    file:write(require("utils.json").encode(seen))
    file:close()
end

return Seen
