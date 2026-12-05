local Assert = require("support.assert")
local Paths = require("utils.paths")
local Bionic = require("features.bionic")

Assert.eq(Paths.chapterOrigin("/a/book/x/bionic/5.html"), "/a/book/x/5.html")
Assert.is_true(Paths.isBionicChapter("/a/book/x/bionic/5.html"))
Assert.is_true(not Paths.isBionicChapter("/a/book/x/5.html"))

local dir = os.tmpname()
os.remove(dir)
assert(Paths.ensureDir(dir))
local origin = dir .. "/5.html"
local f = assert(io.open(origin, "wb"))
f:write("<html><body><p>Reading</p></body></html>")
f:close()

local identity = { source_id = "weread", stable_id = "bionic-spec" }
Assert.is_true(not Bionic.chapterOn(identity))
Assert.is_nil(Bionic.resolveChapter(identity, 5, origin))

local settings = require("utils.settings").get("features.bionic")
settings.chapter["weread:bionic-spec"] = true
local dest = Bionic.resolveChapter(identity, 5, origin)
Assert.eq(dest, dir .. "/bionic/5.html")
Assert.matches(require("utils.fs").read(dest), "<b>Read</b>ing")
settings.chapter["weread:bionic-spec"] = nil
os.execute("rm -rf " .. dir)
