--[[--
Moon 目录布局（$DATA/.moon）

  .moon/
    book.sqlite3         结构化数据
    book.log             插件日志
    dictionary*.sqlite3  输入法词库
    cache/
      <source>/
        book/<slug>/     slug = md5(stable_id)。章节是 N.html，整本是 book.*
                         衍生版一律在子目录里：bilingual/ reflow/ bionic/
                         整本是 book.epub（或 fb2/html）加 meta.json
                         双语章是 bilingual/N.html、仿生章是 bionic/N.html，路径由章号拼出，不跟原章坐在一层
        image/           网络图片 / 封面
      image/             不属于特定源的网络图片
      online/            ankio.net 接口 JSON；必应 / 摸鱼日报图同目录
      tmp/               进程内临时文件（目录交接、字体还原）；别用 os.tmpname，Android 沙箱写不了 /tmp
    settings/            <拥有者末段>.lua、<源 id>.lua；common.lua 等拆分前的旧分区只作迁移来源
    screensaver/         锁屏资源
    backups/
      patches/<feature>/ 核心补丁安装前的原始文件备份
    fonts/               UI 字体

ensure* 只负责建目录；路径函数只拼路径，没有副作用。

@module koplugin.book.utils.paths
--]]

local DataStorage = require("datastorage")
local lfs = require("libs/libkoreader-lfs")
local md5 = require("ffi/sha2").md5
local ffi = require("ffi")
ffi.cdef[[ int getpid(void); ]]

local P = {}

--- 递归创建目录（已存在则跳过）
---@param path string|nil
---@return boolean|nil ok, string|nil err 目录可用时为 true；创建失败返回 nil 与原因
function P.ensureDir(path)
    if not path or path == "" then
        return nil, "empty path"
    end
    if lfs.attributes(path, "mode") == "directory" then
        return true
    end
    local parent = path:match("(.+)/[^/]+/?$")
    if parent then
        local ok, err = P.ensureDir(parent)
        if not ok then return nil, err end
    end
    return lfs.mkdir(path)
end

--- 源 id 用作目录名：只留安全字符；缺参直接失败（禁止猜活跃源）
---@param id string
---@return string
function P.sanitizeSourceId(id)
    if type(id) ~= "string" or id == "" then
        error("sanitizeSourceId: source_id required")
    end
    -- 非法字符一对一换成 _，长度不变，不可能变空
    return (id:gsub("[^%w%._%-]", "_"))
end

--- $DATA/.moon
---@return string
function P.root()
    return DataStorage:getDataDir() .. "/.moon"
end

--- 给用户看的路径：相对 KOReader 数据目录，固定以 `koreader/` 开头。
--- USB / 文件管理器里用户认的是 koreader 文件夹，不认 /mnt/us、.adds 这类绝对前缀。
--- 不在数据目录下时：能截到 `/koreader/` 就截；否则原样返回（已是相对路径或外部路径）。
---@param path string|nil
---@return string
function P.userPath(path)
    if type(path) ~= "string" or path == "" then
        return "koreader"
    end
    path = path:gsub("/+", "/"):gsub("/$", "")
    local data = tostring(DataStorage:getDataDir() or ""):gsub("/+", "/"):gsub("/$", "")
    local rel
    if data ~= "" and path == data then
        rel = ""
    elseif data ~= "" and path:sub(1, #data + 1) == data .. "/" then
        rel = path:sub(#data + 2)
    else
        local rest = path:match("/koreader/(.*)$") or path:match("^koreader/(.*)$")
        if rest then
            return rest == "" and "koreader" or ("koreader/" .. rest)
        end
        if path == "koreader" then
            return "koreader"
        end
        return path
    end
    return rel == "" and "koreader" or ("koreader/" .. rel)
end

--- 缓存根：$DATA/.moon/cache
---@return string
function P.cacheDir()
    return P.root() .. "/cache"
end

--- 临时文件目录：$DATA/.moon/cache/tmp
---@return string
function P.tmpDir()
    return P.cacheDir() .. "/tmp"
end

local tmp_seq = 0

--- 可写的临时文件路径。只返回路径、不预建文件；调用方写完后自己 `os.remove`。
--- 禁止 `os.tmpname()`：Android 上走系统 `/tmp`，沙箱写不了会抛
--- `unable to generate a unique filename`（见 toc 冷读、字体还原）。
---@param suffix string|nil 可选后缀，如 ".ttf"
---@return string
function P.tmpname(suffix)
    assert(suffix == nil or type(suffix) == "string", "tmpname: suffix must be a string")
    suffix = suffix or ""
    local dir = P.tmpDir()
    local ok, err = P.ensureDir(dir)
    if not ok then
        error("tmpname: " .. tostring(err or "cannot create tmp dir"), 2)
    end
    for _try = 1, 32 do
        tmp_seq = tmp_seq + 1
        -- fork 会复制序号和随机数状态，PID 必须在调用时读取。
        local path = string.format("%s/m%x_%x_%x_%x%s",
            dir, os.time(), ffi.C.getpid(), tmp_seq, math.random(0, 0xfffffff), suffix)
        if not lfs.attributes(path) then
            return path
        end
    end
    error("tmpname: unable to generate a unique filename", 2)
end

--- 路径是否位于插件自己的 .moon 数据目录。
---@param path string|nil
---@return boolean
function P.isMoonPath(path)
    if type(path) ~= "string" then
        return false
    end
    local root = P.root()
    return path == root or path:sub(1, #root + 1) == root .. "/"
end

--- 锁屏资源目录：$DATA/.moon/screensaver
---@return string
function P.screensaverDir()
    return P.root() .. "/screensaver"
end

function P.ensureScreensaverDir()
    P.ensureDir(P.screensaverDir())
end

--- 某源的缓存目录：cache/<source>/
---@param id string
---@return string
function P.sourceCacheDir(id)
    return P.cacheDir() .. "/" .. P.sanitizeSourceId(id)
end

--- 正文 epub 根目录：cache/<source>/book/
---@param id string
---@return string
function P.bookDir(id)
    return P.sourceCacheDir(id) .. "/book"
end

--- 封面/网络图目录：cache/<source>/image/
---@param id string
---@return string
function P.imageDir(id)
    return P.sourceCacheDir(id) .. "/image"
end

--- stable_id → 文件系统安全的目录/文件名片段。
--- stable_id 本身可能含 / 等路径分隔符，不能直接当目录名用；
--- 目录已按 source 分段，这里只需保证同源内不同 stable_id 不冲突。
---@param stable_id string
---@return string
function P.slugFor(stable_id)
    -- 缺参直接失败：nil/空串会撞到一个固定 slug，多本书共用工作目录
    if type(stable_id) ~= "string" or stable_id == "" then
        error("slugFor: stable_id required")
    end
    return md5(stable_id) --[[@as string]]
end

--- 单书封面缓存：cache/<source>/image/<slug>.png
--- 扫描提取与刮削下载共用；文件存在即封面可用，不入库。
---@param stable_id string
---@param id string
---@return string
function P.coverPath(stable_id, id)
    return P.imageDir(id) .. "/" .. P.slugFor(stable_id) .. ".png"
end

--- 单书工作目录：cache/<source>/book/<slug>/
---@param stable_id string
---@param id string
---@return string
function P.bookWorkDir(stable_id, id)
    return P.bookDir(id) .. "/" .. P.slugFor(stable_id)
end

--- 单章 HTML 路径（在线按章阅读落盘）。
---@param stable_id string
---@param idx integer
---@param id string
---@return string
function P.chapterPath(stable_id, idx, id)
    return P.bookWorkDir(stable_id, id) .. "/" .. idx .. ".html"
end

--- 章节双语版：与整本一样放在 bilingual/ 下。`.../N.html` → `.../bilingual/N.html`。
---@param path string 原章或双语章
---@return string
function P.bilingualChapterPath(path)
    local origin = P.chapterOrigin(path)
    local dir, idx = origin:match("^(.*)/(%d+)%.html$")
    if not dir then return origin end
    return dir .. "/bilingual/" .. idx .. ".html"
end

--- 章节里自带的译文全文。`.../N.html` → `.../N.embed.html`。
--- 原章默认去掉译文节点；打开双语对照时读这份。
---@param path string 原章或带译文的副本
---@return string
function P.embedChapterPath(path)
    local origin = P.chapterOrigin(path)
    return (origin:gsub("%.html$", ".embed.html"))
end

--- 旧排版：与原章同目录的 `N.bi-<tag>.html`。只用来探测已经生成的文件，不新建。
---@param path string 原章或双语章
---@param tag string `<engine>-<lang>`
---@return string
function P.legacyBilingualChapterPath(path, tag)
    local origin = P.chapterOrigin(path)
    return (origin:gsub("%.html$", "")) .. ".bi-" .. tag .. ".html"
end

--- 双语章 / 仿生章 → 原章。新排版在 bilingual/ 下（`N.html` 或全文 `N.full.html`），
--- 自带译文是同目录的 `N.embed.html`，旧排版是 `N.bi-<tag>.html`。其它路径原样返回。
---@param path string
---@return string
function P.chapterOrigin(path)
    local dir, idx = path:match("^(.*)/bilingual/(%d+)%.full%.html$")
    if not dir then dir, idx = path:match("^(.*)/bilingual/(%d+)%.html$") end
    if not dir then dir, idx = path:match("^(.*)/bionic/(%d+)%.html$") end
    if dir then return dir .. "/" .. idx .. ".html" end
    path = path:gsub("%.embed%.html$", ".html")
    return (path:gsub("%.bi%-[^/]+%.html$", ".html"))
end

--- 章节仿生版：`.../N.html` → `.../bionic/N.html`。
---@param path string 原章
---@return string
function P.bionicChapterPath(path)
    local dir, idx = path:match("^(.*)/(%d+)%.html$")
    if not dir then return path end
    return dir .. "/bionic/" .. idx .. ".html"
end

--- 是不是章节仿生版（加粗标签改了文本节点序号，划线坐标和原章不通用）。
---@param path string
---@return boolean
function P.isBionicChapter(path)
    return path:match("/bionic/%d+%.html$") ~= nil
end

--- 插件 SQLite 路径：$DATA/.moon/book.sqlite3
---@return string
function P.dbPath()
    return P.root() .. "/book.sqlite3"
end

--- 插件独立日志：$DATA/.moon/book.log
---@return string
function P.logPath()
    return P.root() .. "/book.log"
end

--- 中文输入法词库路径；拼音用 dictionary.sqlite3，其余 dictionary-<id>.sqlite3。
---@param id "pinyin"|"wubi"|"cangjie"|"zhuyin"
---@return string
function P.imeDictPath(id)
    if id == "pinyin" then
        return P.root() .. "/dictionary.sqlite3"
    end
    if id ~= "wubi" and id ~= "cangjie" and id ~= "zhuyin" then
        error("imeDictPath: unsupported input method " .. tostring(id))
    end
    return P.root() .. "/dictionary-" .. id .. ".sqlite3"
end

--- settings 目录
---@return string
function P.settingsDir()
    return P.root() .. "/settings"
end

--- UI 字体目录
---@return string
function P.fontsDir()
    return P.root() .. "/fonts"
end

--- 通用配置文件路径 common.lua
---@return string
function P.commonPath()
    return P.settingsDir() .. "/common.lua"
end

--- 拥有者配置路径：settings/<section>.lua（section = 拥有者模块路径末段，或旧分区名）
---@param section string
---@return string
function P.sectionPath(section)
    return P.settingsDir() .. "/" .. section .. ".lua"
end

--- 源专用配置路径：settings/<id>.lua
---@param id string
---@return string
function P.sourcePath(id)
    return P.settingsDir() .. "/" .. id .. ".lua"
end

--- 保证 settings 目录存在。
function P.ensureSettings()
    P.ensureDir(P.settingsDir())
end

--- 某功能的补丁备份目录：$DATA/.moon/backups/patches/<feature>/
---@param feature string
---@return string
function P.patchBackupDir(feature)
    return P.root() .. "/backups/patches/" .. feature
end

--- 只保证共享缓存根存在；清理流程不能凭空猜测活跃 source_id。
function P.ensureCacheRoot()
    P.ensureDir(P.cacheDir())
end

--- ankio.net 接口缓存：cache/online/<name>.json
---@return string
function P.onlineCacheDir()
    return P.cacheDir() .. "/online"
end

function P.ensureOnlineCache()
    P.ensureDir(P.onlineCacheDir())
end

--- 通用网络图片目录（不属于特定源）：cache/image/
---@return string
function P.imageRootDir()
    return P.cacheDir() .. "/image"
end

--- 确保通用网络图片目录存在。
function P.ensureImageRoot()
    P.ensureDir(P.imageRootDir())
end

--- 确保指定源的 cache/<source>/book 与 image 目录存在
---@param id string
function P.ensureLayout(id)
    P.ensureDir(P.bookDir(id))
    P.ensureDir(P.imageDir(id))
end

--- 确保某书的工作目录存在：cache/<source>/book/<slug>/。
--- slug 是 md5(stable_id)，阅读时通过 books 表反查，不落额外身份文件。
---@param stable_id string
---@param id string
function P.ensureBookWork(stable_id, id)
    P.ensureLayout(id)
    P.ensureDir(P.bookWorkDir(stable_id, id))
end

return P
