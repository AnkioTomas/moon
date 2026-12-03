--[[-- utils.charset：声明编码的探测与转 UTF-8。 --]]

local Assert = require("support.assert")
local Charset = require("utils.charset")
local Text = require("utils.text")

local gbk = "\214\208\206\196" -- 「中文」GBK

Assert.eq(Charset.detect("x", "text/html; charset=GBK"), "gbk", "HTTP 头")
Assert.eq(Charset.detect('<?xml version="1.0" encoding="GB2312"?><rss/>'), "gb2312", "XML 声明")
Assert.eq(Charset.detect('<meta http-equiv="Content-Type" content="text/html; charset=gbk">'), "gbk", "meta http-equiv")
Assert.eq(Charset.detect('<META charset="big5">'), "big5", "meta charset")
Assert.eq(Charset.detect("\239\187\191<rss/>", "text/xml; charset=gbk"), "utf-8", "BOM 优先")
Assert.eq(Charset.detect("\255\254\110\109"), "utf-16", "UTF-16 LE BOM")
Assert.eq(Charset.detect("\254\255\109\110"), "utf-16", "UTF-16 BE BOM")
Assert.is_nil(Charset.detect("<rss/>"), "没声明")

Assert.eq(Charset.toUtf8("中文", "text/html; charset=utf-8"), "中文")
Assert.eq(Charset.toUtf8("\239\187\191中文"), "中文", "去 BOM")
Assert.eq(Charset.toUtf8("<meta charset=gbk>" .. gbk), "<meta charset=gbk>中文", "meta 声明的 GBK")
Assert.eq(Charset.toUtf8(gbk, "text/html;charset=GB2312"), "中文", "GB2312 按 GBK 超集解")
Assert.eq(Charset.toUtf8(gbk .. "\255" .. gbk, "text/html;charset=gbk"):find("中文", 1, true), 1, "坏字节跳过不丢后文")
local text, name = Charset.toUtf8("abc", "text/html; charset=no-such-charset")
Assert.is_nil(text)
Assert.eq(name, "no-such-charset", "转不了如实报编码名")

-- 设备 libc 缺 GBK 模块时的纯 Lua 兜底，要和 iconv 结果一致。
Assert.eq(Charset.gbkToUtf8("a" .. gbk .. "\255\255b" .. "\163\172"), "a中文b，", "兜底：ASCII / 双字节 / 坏字节跳过")
Assert.eq(Charset.gbkToUtf8("\176\161\200\254"), "啊叁", "兜底：区边界字")

-- 「浮图塔」UTF-16 LE / BE，以及无 BOM 的显式端序。孤立代理丢掉，增补平面保留。
local futu_le = "\255\254\110\109\254\86\84\88"
local futu_be = "\254\255\109\110\86\254\88\84"
Assert.eq(Charset.utf16ToUtf8(futu_le), "浮图塔", "LE BOM")
Assert.eq(Charset.utf16ToUtf8(futu_be), "浮图塔", "BE BOM")
Assert.eq(Charset.utf16ToUtf8("\110\109\254\86\84\88", "utf-16le"), "浮图塔", "显式 LE")
Assert.eq(Charset.utf16ToUtf8("\109\110\86\254\88\84", "utf-16be"), "浮图塔", "显式 BE")
Assert.is_nil(Charset.utf16ToUtf8("\110\109"), "无 BOM 且未声明端序")
Assert.eq(Charset.utf16ToUtf8("\255\254\0\216\110\109\1"), "浮", "孤立代理与半个码元丢掉")
Assert.eq(Charset.utf16ToUtf8("\255\254\61\216\0\222"), "\240\159\152\128", "增补平面")
Assert.eq(Charset.toUtf8(futu_le), "浮图塔", "toUtf8 不走 iconv")
local only_bom, bom_name = Charset.toUtf8("\255\254")
Assert.is_nil(only_bom)
Assert.eq(bom_name, "utf-16", "只有 BOM 不算正文")

Assert.eq(Text.xmlDecode("a&#0;b&#xD800;c&#20013;"), "abc中", "NUL 与代理区丢掉")
