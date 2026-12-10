local H = require("tests.harness")
local Util = require("parley.util")

--- Runs `body` as if Neovim had a UI, with `confirm` as `vim.fn.confirm`.
local function with_confirm(confirm, body)
    local list_uis, original = vim.api.nvim_list_uis, vim.fn.confirm
    vim.api.nvim_list_uis = function()
        return { {} }
    end
    vim.fn.confirm = confirm
    local ok, err = pcall(body)
    vim.api.nvim_list_uis, vim.fn.confirm = list_uis, original
    assert(ok, err)
end

return {
    {
        "a confirm() that raises (<C-c>) gives no answer from choose and ask",
        function()
            with_confirm(function()
                error("Keyboard interrupt")
            end, function()
                H.eq(Util.choose("Submit?", { "&Comment", "&Approve" }), nil)
                H.eq(Util.ask("Delete?"), false)
            end)
        end,
    },
    {
        "ask is choose with Yes and No, No the default, and only Yes is yes",
        function()
            local asked
            local answer = 1
            with_confirm(function(question, buttons, default)
                asked = { question, buttons, default }
                return answer
            end, function()
                H.eq(Util.ask("Delete?"), true)
                H.eq(asked, { "Delete?", "&Yes\n&No", 2 })
                answer = 2
                H.eq(Util.ask("Delete?"), false)
                answer = 0
                H.eq(Util.ask("Delete?"), false)
                H.eq(Util.choose("Submit?", { "&Comment", "&Approve" }), nil)
            end)
        end,
    },
    {
        "edit opens a markdown float with its title, footer and lines, opened as changed so writing always submits",
        function()
            local origin = vim.api.nvim_get_current_win()
            local typed = { "Looks good", "", "two lines" }
            local cases = {
                { "wq", typed, typed },
                { "x", typed, typed },
                { "normal! ZZ", typed, typed },
                { "w | quit", typed, typed },
                { "x", nil, { "" } },
                { "wq", { "", "  " }, { "", "  " } },
                { "wq", nil, { "kept", "from before" }, { "kept", "from before" } },
            }
            for _, case in ipairs(cases) do
                local command, set, expected, opened = unpack(case)
                local answers = {}
                Util.edit({ title = "Summary of #7", footer = "how to finish", lines = opened }, function(lines)
                    table.insert(answers, lines or "none")
                end)
                local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
                H.ok(win ~= origin, "edit opened no window")
                local cfg = vim.api.nvim_win_get_config(win)
                local shown = { cfg.relative, cfg.title[1][1], cfg.footer[1][1], vim.bo[buf].filetype }
                H.eq(shown, { "editor", " Summary of #7 ", " how to finish ", "markdown" })
                H.eq(
                    { vim.api.nvim_buf_get_lines(buf, 0, -1, false), vim.bo[buf].modified },
                    { opened or { "" }, true }
                )
                if set then
                    vim.api.nvim_buf_set_lines(buf, 0, -1, false, set)
                end
                vim.cmd(command)
                H.eq(answers, {}, "answered before the loop turned")
                vim.wait(50)
                H.eq({ answers, vim.api.nvim_buf_is_valid(buf) }, { { expected }, false }, command)
                H.eq(vim.api.nvim_get_current_win(), origin)
                H.eq(pcall(vim.api.nvim_get_autocmds, { group = ("parley.edit.%d"):format(buf) }), false)
                vim.cmd.stopinsert()
            end
        end,
    },
    {
        "edit gives nil when closed with changes not written, the lines last written when closed saved, once",
        function()
            local origin = vim.api.nvim_get_current_win()
            local cases = {
                { "typed, q!", { "typed" }, "q!", "none" },
                { "untouched, close!", nil, "close!", "none" },
                { "untouched, q!", nil, "q!", "none" },
                {
                    "window closed",
                    { "typed" },
                    function()
                        vim.api.nvim_win_close(0, true)
                    end,
                    "none",
                },
                { "buffer wiped", { "typed" }, "bwipeout!", "none" },
                {
                    "written, changed, then q!",
                    { "typed" },
                    function()
                        vim.cmd("write")
                        vim.api.nvim_buf_set_lines(0, 0, -1, false, { "changed" })
                        vim.cmd("q!")
                    end,
                    "none",
                },
                { "written, then q!", { "typed" }, "write | q!", { "typed" } },
                { "written, then close", { "typed" }, "write | close", { "typed" } },
                { "its buffer left unwritten", { "typed" }, "enew!", "none" },
                { "its buffer left written", { "typed" }, "write | enew", { "typed" } },
            }
            for _, case in ipairs(cases) do
                local name, set, close, expected = unpack(case)
                local answers = {}
                Util.edit({ title = "Summary", footer = "how" }, function(lines)
                    table.insert(answers, lines or "none")
                end)
                local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
                if set then
                    vim.api.nvim_buf_set_lines(buf, 0, -1, false, set)
                end
                if type(close) == "function" then
                    close()
                else
                    vim.cmd(close)
                end
                vim.wait(50)
                H.eq({ answers, vim.api.nvim_buf_is_valid(buf) }, { { expected }, false }, name)
                H.eq({ vim.api.nvim_win_is_valid(win), vim.api.nvim_get_current_win() }, { false, origin }, name)
                H.eq(pcall(vim.api.nvim_get_autocmds, { group = ("parley.edit.%d"):format(buf) }), false, name)
                vim.cmd.stopinsert()
            end
        end,
    },
    {
        "edit's window refuses :q and :close while its buffer is changed, as it opens",
        function()
            local answers = {}
            Util.edit({ title = "Summary", footer = "how" }, function(lines)
                table.insert(answers, lines or "none")
            end)
            local win = vim.api.nvim_get_current_win()
            H.eq(pcall(vim.cmd, "quit"), false)
            H.eq(pcall(vim.cmd, "close"), false)
            vim.wait(50)
            H.eq({ answers, vim.api.nvim_win_is_valid(win) }, { {}, true })
            vim.cmd("q!")
            vim.wait(50)
            H.eq(answers, { "none" })
            vim.cmd.stopinsert()
        end,
    },
}
