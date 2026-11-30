--[[--
local_scan 表：本地书库扫盘索引，路径 → 文件指纹（大小:修改时间）/ 内容 md5 /
是否试过补封面（cover）/ 文件名形态的书名是否已拿文档元数据核对过（props）。

只是加速缓存：行丢了就重算 md5、补齐进程再试一次封面；扫盘本身不开文档。不关联 books，不发也不订阅事件。
只在主进程读写（子进程不碰库）：扫盘批内 / 补齐逐本 save(partial)，整轮结束 save() 收敛删盘上没了的。

@module koplugin.book.source.local.scan_db
--]]

local DB = require("utils.db")

local ScanDB = {}

DB.schema("local_scan", function()
    if not DB.exec([[
CREATE TABLE IF NOT EXISTS local_scan (
  path TEXT PRIMARY KEY, fp TEXT NOT NULL, md5 TEXT,
  cover INTEGER NOT NULL DEFAULT 0, props INTEGER NOT NULL DEFAULT 0
);
]]) then return false end
    -- props：文件名形态的书名已经拿文档元数据核对过。旧库没有这列。
    local columns, nrows = DB.query("PRAGMA table_info(local_scan);")
    local has_props = false
    if columns then
        for i = 1, nrows do
            if columns[2][i] == "props" then has_props = true end
        end
    end
    if not has_props and not DB.exec(
        "ALTER TABLE local_scan ADD COLUMN props INTEGER NOT NULL DEFAULT 0;") then
        return false
    end
    return true
end)

---@alias LocalScanIndex table<string, { fp: string, md5: string|nil, cover: boolean, props: boolean }>

---@return LocalScanIndex
function ScanDB.all()
    local result, nrows = DB.query("SELECT path, fp, md5, cover, props FROM local_scan;")
    local out = {}
    for i = 1, nrows do
        out[result[1][i]] = {
            fp = result[2][i], md5 = result[3][i],
            cover = tonumber(result[4][i]) == 1, props = tonumber(result[5][i]) == 1,
        }
    end
    return out
end

--- 按本轮扫盘结果收敛：有变化的行写入，盘上没了的删掉；没变化不写。
--- props_tried 缺省时保留原值（扫盘批次不带这个字段，不能把已核对清掉）。
---@param old LocalScanIndex 扫盘前 all() 的结果
---@param files { path: string, fp: string, md5: string|nil, cover_tried: boolean|nil, props_tried: boolean|nil }[]
---@param partial boolean|nil 扫盘中途的一批：只写有变化的行并同步进 old，不删盘上没了的（后面的批次还没到）
---@return boolean
function ScanDB.save(old, files, partial)
    return DB.transaction(function()
        local seen = {}
        for _idx, f in ipairs(files) do
            seen[f.path] = true
            local was, cover = old[f.path], f.cover_tried == true
            local props = f.props_tried
            if props == nil then props = was and was.props or false else props = props == true end
            if (not was or was.fp ~= f.fp or was.md5 ~= f.md5 or was.cover ~= cover or was.props ~= props)
                and not DB.exec(
                [[INSERT INTO local_scan (path, fp, md5, cover, props) VALUES (?,?,?,?,?)
                  ON CONFLICT(path) DO UPDATE SET fp=excluded.fp, md5=excluded.md5,
                  cover=excluded.cover, props=excluded.props;]],
                f.path, f.fp, f.md5, cover and 1 or 0, props and 1 or 0
            ) then
                return nil
            end
            old[f.path] = { fp = f.fp, md5 = f.md5, cover = cover, props = props }
        end
        if partial then return true end
        for path in pairs(old) do
            if not seen[path] and not DB.exec("DELETE FROM local_scan WHERE path=?;", path) then return nil end
        end
        return true
    end) ~= nil
end

--- 清空「试过补封面」标记：封面缓存（.moon/cache）被整体清掉后调用，下一轮扫盘对缺封面的书重新提取。
--- 不动 fp / md5，扫盘仍走指纹快路径，不会整库重算。
---@return boolean
function ScanDB.resetCovers()
    return DB.exec("UPDATE local_scan SET cover=0 WHERE cover<>0;") ~= nil
end

return ScanDB
