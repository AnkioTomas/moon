--[[--
阅读侧栏「阅读票根」页：经 `reader.side_pages` 挂点登记，侧栏不认识锁屏。
每次打开侧栏首次进入本页时生成一张，进度和今日统计跟着变；关侧栏取消生成任务。

@module koplugin.book.features.lockscreen.side_page
--]]

require("l10n").apply()

local _ = require("gettext")

require("utils.extension").add("reader.side_pages", {
    id = "ticket", order = 70, text = _("阅读票根"), icon = "confirmation_number",
    available = function() return true end,
    widget = function(ctx)
        local state = ctx.state
        if not state.ticket then
            local ticket
            ticket = require("features.lockscreen.ticket").new(ctx.snapshot, ctx.book(), function()
                -- 可能在 new 里同步回调，推迟到下一 tick，别在 render 里嵌套 render
                require("ui/uimanager"):nextTick(require("ui.guard").wrap("sidebar ticket", function()
                    if state.ticket == ticket and ctx.active() then ctx.redraw() end
                end))
            end)
            state.ticket = ticket
        end
        return state.ticket:widget(ctx.width, ctx.height)
    end,
    on_close = function(ctx)
        if ctx.state.ticket then
            ctx.state.ticket:cancel()
            ctx.state.ticket = nil
        end
    end,
})
