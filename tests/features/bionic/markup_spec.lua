local Assert = require("support.assert")
local Markup = require("features.bionic.markup")

Assert.eq(Markup.apply("<p>Reading books</p>"), "<p><b>Read</b>ing <b>bo</b>oks</p>")
Assert.eq(Markup.apply("<p>the a</p>"), "<p><b>t</b>he <b>a</b></p>")
Assert.eq(Markup.apply("<p>他说，你好。</p>"), "<p><b>他</b>说，<b>你</b>好。</p>")
Assert.eq(Markup.apply("<p>A &amp; B</p>"), "<p><b>A</b> &amp; <b>B</b></p>")
Assert.eq(Markup.apply("<head><title>Hello</title></head><pre>code</pre><p>x</p>"),
    "<head><title>Hello</title></head><pre>code</pre><p><b>x</b></p>")
Assert.eq(Markup.apply("<p>word</p>", "strong"), "<p><strong>wo</strong>rd</p>")
