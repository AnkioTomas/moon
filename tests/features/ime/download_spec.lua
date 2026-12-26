--[[--
features.ime.download：manifest → 原始分片下载 → 拼接 → 校验落位

不碰真网络：stub http.request（download 写假分片 / get 给 manifest），
stub workers.job 让 assemble 在主进程同步跑。

@module tests.features.ime.download_spec
--]]

local Assert = require("support.assert")
local Stubs = require("support.stubs")
local Config = require("support.config")

if not Config.available() then
    Assert.skip("沙箱数据目录未就绪，请用 ./tests/run.sh 运行")
end

-- 数据目录指到隔离的临时根，别碰真实 .moon
-- 先清后建：避免上一轮崩掉（进程被杀，cleanup 没跑）留下的残留影响断言
local TMP = Config.dir() .. "/.moon/cache/test_pinyin_download"
os.execute("rm -rf " .. TMP)
os.execute("mkdir -p " .. TMP)
package.preload["datastorage"] = function()
    return { getDataDir = function() return TMP .. "/data" end }
end

-- settings 不碰真实配置文件：内存表 mock（download 读写 manifest built_at）
local fake_settings = { ime_dict_built_at = {} }
package.preload["utils.settings"] = function()
    return {
        get = function(name)
            assert(name == "features.ime")
            return fake_settings
        end,
        save = function(name) assert(name == "features.ime") end,
    }
end

local part1 = "hello "
local part2 = "pinyin dict"
local raw = "hello pinyin dict"
local sha = require("ffi/sha2")
local raw_sha = sha.sha256(raw)

local manifest = {
    tag = "test-tag",
    built_at = "2026-08-19 13:17:06",
    entries = 2,
    raw_sha256 = raw_sha,
    raw_size = #raw,
    parts = {
        { file = "dictionary.sqlite3.part.001", size = #part1, sha256 = sha.sha256(part1) },
        { file = "dictionary.sqlite3.part.002", size = #part2, sha256 = sha.sha256(part2) },
    },
}

-- 本用例只验证 manifest 的消费逻辑，不重复测试 JSON 编解码器。
local encoded_manifest
package.preload["utils.json"] = function()
    return {
        encode = function(value)
            encoded_manifest = value
            return "{}"
        end,
        decode = function()
            return encoded_manifest
        end,
    }
end

-- stub http.request：get 给 manifest，download 写对应分片（并回报一次写字节进度）
local downloads = {}
local progress_events = {}
local fail_part_once = false
package.preload["http.request"] = function()
    return {
        get = function(_, _, cb)
            local JSON = require("utils.json")
            local body = JSON.encode(manifest)
            require("ui/uimanager"):nextTick(function()
                cb(body, nil, {})
            end)
            return { cancel = function() end }
        end,
        download = function(opts, dest, cb)
            downloads[#downloads + 1] = opts.url
            local data = dest:match("part%.001$") and part1 or part2
            local f = assert(io.open(dest, "wb"))
            if fail_part_once and dest:match("part%.002$") then
                f:write(data:sub(1, 3))
                f:close()
                require("ui/uimanager"):nextTick(function()
                    cb(false, "network failed")
                end)
                return { cancel = function() end }
            end
            f:write(data)
            f:close()
            if opts.on_progress then
                opts.on_progress(#data)
            end
            require("ui/uimanager"):nextTick(function()
                cb(true)
            end)
            return { cancel = function() end }
        end,
    }
end

-- Job 同步跑 worker（不真 fork），on_done/on_failed 直接调
package.preload["workers.job"] = function()
    return {
        run = function(worker, opts)
            local ok, err = pcall(worker, function(value)
                opts.on_progress(value)
            end)
            require("ui/uimanager"):nextTick(function()
                if ok then
                    opts.on_done()
                else
                    opts.on_failed(err)
                end
            end)
            return { abort = function() end }
        end,
    }
end

local Paths = require("utils.paths")
package.preload["features.ime.registry"] = function()
    return {
        reset = function() end,
    }
end
local Download = require("features.ime.download")
local MoonSettings = require("utils.settings")

local dest = Paths.imeDictPath("pinyin")

local function cleanup()
    os.remove(dest)
    os.remove(dest .. ".part")
    os.execute("rm -rf " .. TMP)
    fake_settings.ime_dict_built_at = {}
end

local ok_run, err_run = pcall(function()
    -- 远端 manifest 不可信：坏分片名不能进入下载状态，更不能把 _downloading 卡成 true。
    local original_parts = manifest.parts
    manifest.parts = {
        { file = "../outside", size = #part1, sha256 = sha.sha256(part1) },
        original_parts[2],
    }
    local bad_ok, bad_err
    Download.ensure("pinyin", function(ok, err)
        bad_ok, bad_err = ok, err
    end)
    Stubs.flush()
    Assert.is_false(bad_ok)
    Assert.matches(bad_err, "bad manifest part")
    Assert.is_false(Download.downloading())
    manifest.parts = original_parts

    -- 第一轮第二片在所有镜像都失败：逐个源回落后才报错，第一片必须保留，重试只拉失败的那片。
    fail_part_once = true
    local failed, failed_err
    Download.ensure("pinyin", function(ok, err)
        failed = not ok
        failed_err = err
    end)
    Stubs.flush()
    Assert.is_true(failed)
    Assert.matches(failed_err, "network failed")
    local mirrors = #require("http.github").FALLBACK_FILES
    Assert.eq(#downloads, 1 + mirrors)
    Assert.is_true(downloads[2] ~= downloads[3])
    fail_part_once = false
    Assert.is_true(require("libs/libkoreader-lfs").attributes(Paths.root() .. "/ime_pinyin_dict.dl/" .. manifest.parts[1].file) ~= nil)
    Assert.is_nil(require("libs/libkoreader-lfs").attributes(Paths.root() .. "/ime_pinyin_dict.dl/" .. manifest.parts[2].file))

    downloads = {}
    progress_events = {}
    local done, ok_cb
    Download.ensure("pinyin", function(ok, err)
        done = true
        ok_cb = ok
        if not ok then
            print("ensure err:", err)
        end
    end, function(...)
        progress_events[#progress_events + 1] = { ... }
    end)
    Stubs.flush()
    Assert.is_true(done)
    Assert.is_true(ok_cb)

    -- 续传只下载失败的第二片；全部源都在冷却时按默认顺序，首选 fastly 节点
    Assert.len(downloads, 1)
    Assert.is_true(downloads[1]:find("fastly%.jsdelivr%.net") ~= nil)
    Assert.is_true(downloads[1]:find("part%.002") ~= nil)

    -- manifest 在拿到大小后再次回报，进度框可无缝接到分片下载。
    local total = #part1 + #part2
    Assert.eq(progress_events[1][1], "manifest")
    Assert.eq(progress_events[2][1], "manifest")
    Assert.eq(progress_events[2][2], 0)
    Assert.eq(progress_events[2][3], total)
    Assert.eq(progress_events[2][5], 2)
    Assert.eq(progress_events[3][1], "part")
    Assert.eq(progress_events[3][2], #part1, "续传跳过第一片后累计字节")
    Assert.eq(progress_events[3][3], total)
    Assert.eq(progress_events[3][4], 1)
    Assert.eq(progress_events[4][1], "part")
    Assert.eq(progress_events[4][2], #part1, "开始下载第二片时累计保持第一片")
    Assert.eq(progress_events[4][4], 2)
    Assert.eq(progress_events[5][1], "part")
    Assert.eq(progress_events[5][2], total, "第二片完成后累计=总量")
    Assert.eq(progress_events[5][4], 2)
    -- 拼接校验同样按字节回报（带分片数），进度条从 0 走到 raw_size。
    Assert.eq(progress_events[6][1], "assemble")
    Assert.eq(progress_events[6][2], 0)
    Assert.eq(progress_events[6][3], total)
    Assert.eq(progress_events[6][5], 2)
    Assert.eq(progress_events[7][1], "assemble")
    Assert.eq(progress_events[7][2], #part1)
    Assert.eq(progress_events[8][1], "assemble")
    Assert.eq(progress_events[8][2], total, "拼接完成时进度=总量")
    Assert.len(progress_events, 8)

    -- 落位文件 = 解压拼接结果
    local f = assert(io.open(dest, "rb"))
    Assert.eq(f:read("*a"), raw)
    f:close()

    -- manifest built_at 是本地词库版本，供下次更新比较。
    Assert.eq(MoonSettings.get("features.ime").ime_dict_built_at.pinyin, manifest.built_at)

    -- 临时目录已清理
    Assert.is_nil(require("libs/libkoreader-lfs").attributes(Paths.root() .. "/ime_pinyin_dict.dl"))

    -- built_at 相同但词库被截断：大小不符时必须重新下载，不能把非空文件当成功。
    local downloads_before_repair = #downloads
    local truncated = assert(io.open(dest, "wb"))
    truncated:write("broken")
    truncated:close()
    local repaired, repair_ok
    Download.ensure("pinyin", function(ok)
        repaired = true
        repair_ok = ok
    end)
    Stubs.flush()
    Assert.is_true(repaired)
    Assert.is_true(repair_ok)
    Assert.eq(#downloads, downloads_before_repair + #manifest.parts)
    local repaired_file = assert(io.open(dest, "rb"))
    Assert.eq(repaired_file:read("*a"), raw)
    repaired_file:close()

    -- built_at 未变时只检查 manifest，不重复下载或拼接词库。
    local downloads_before = #downloads
    local done_again, ok_again
    Download.ensure("pinyin", function(ok)
        done_again = true
        ok_again = ok
    end)
    Stubs.flush()
    Assert.is_true(done_again)
    Assert.is_true(ok_again)
    Assert.eq(#downloads, downloads_before)

    -- 每片哈希都正确仍不够：拼接顺序/清单错误必须被整库 raw_sha256 拦住，
    -- 且安装失败不能破坏上一版有效词库。
    local old_built_at = manifest.built_at
    local old_raw_sha = manifest.raw_sha256
    manifest.built_at = "2026-08-20 00:00:00"
    manifest.raw_sha256 = string.rep("0", 64)
    local hash_ok, hash_err
    Download.ensure("pinyin", function(ok, err)
        hash_ok, hash_err = ok, err
    end)
    Stubs.flush()
    Assert.is_false(hash_ok)
    Assert.matches(tostring(hash_err), "dictionary sha256 mismatch")
    local preserved = assert(io.open(dest, "rb"))
    Assert.eq(preserved:read("*a"), raw)
    preserved:close()
    manifest.built_at = old_built_at
    manifest.raw_sha256 = old_raw_sha

    -- 非拼音布局使用独立 CDN 目录、文件名和版本记录，不能覆盖旧拼音词库。
    downloads = {}
    local wubi_done
    Download.ensure("wubi", function(ok)
        wubi_done = ok
    end)
    Stubs.flush()
    Assert.is_true(wubi_done)
    Assert.is_true(downloads[1]:find("/assets/ime/wubi/", 1, true) ~= nil)
    local wubi_dest = Paths.imeDictPath("wubi")
    local wubi_file = assert(io.open(wubi_dest, "rb"))
    Assert.eq(wubi_file:read("*a"), raw)
    wubi_file:close()
    Assert.eq(fake_settings.ime_dict_built_at.wubi, manifest.built_at)
    os.remove(wubi_dest)

    -- 只查版本不下分片：已装版本和远端一致 → false，不同 → true。
    downloads = {}
    local same, differ
    Download.outdated({ base_path = "assets/pinyin", installed = manifest.built_at }, function(v) same = v end)
    Stubs.flush()
    Download.outdated({ base_path = "assets/pinyin", installed = "old" }, function(v) differ = v end)
    Stubs.flush()
    Assert.is_false(same)
    Assert.is_true(differ)
    Assert.eq(#downloads, 0)

    -- 取消停掉在途请求：不回调，下载中标志清掉，半截拼接文件删掉。
    local assemble_part = dest .. ".part"
    local marker = assert(io.open(assemble_part, "wb"))
    marker:write("partial")
    marker:close()
    manifest.built_at = "2026-08-21 00:00:00"
    local cancel_calls = 0
    local cancel_handle = Download.ensure("pinyin", function()
        cancel_calls = cancel_calls + 1
    end)
    Assert.is_true(Download.downloading())
    cancel_handle:cancel()
    Stubs.flush()
    Assert.eq(cancel_calls, 0)
    Assert.is_false(Download.downloading())
    Assert.is_nil(io.open(assemble_part, "rb"))
    manifest.built_at = old_built_at
end)

cleanup()
if not ok_run then
    error(err_run)
end
