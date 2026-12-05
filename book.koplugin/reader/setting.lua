--[[--
阅读器的配置声明（settings/reader.lua，经 `utils.settings.get("reader")` 读写）。

@module koplugin.book.reader.setting
--]]

return {
    defaults = {
        refresh_diagnostics = false,
        auto_mark_read_at_99 = false,
        chapter_switch_notice = true,
        -- 按章书源的全书进度算法：words 按章节字数加权（与微信读书一致），chapters 每章等权。
        progress_basis = "words",
        margin_popup = false,
        back_to_desktop = false,
        mixed_fonts = false,
        -- 排版预设：{ name, font_id, font_name, font_face, copt, parts } 数组，按保存顺序。
        layout_presets = {},
        western_font_id = "",
        western_font_name = "",
        selection_handles_enabled = true,
        -- 划词菜单的显示顺序；关闭状态仍由 reader_popup_buttons 单独保存。
        reader_popup_button_order = {
            "select", "highlight", "copy", "add_note", "share", "dictionary", "translate",
            "wikipedia", "xray", "ai_explain", "search", "view_html", "qrcode",
        },
        reader_popup_buttons = {
            select = true,
            highlight = true,
            copy = true,
            add_note = true,
            share = true,
            wikipedia = true,
            dictionary = true,
            translate = true,
            xray = true,
            ai_explain = true,
            view_html = true,
            qrcode = true,
            search = true,
        },
        -- 划词弹窗扫描到的按钮：设置项 id → { title = 按钮文字, origin = 来源 }，供设置页列出。
        reader_popup_seen = {},
    },
}
