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
        "edit opens a titled markdown float and gives its lines once written and closed, each answer once",
        function()
            local origin = vim.api.nvim_get_current_win()
            for _, case in ipairs({
                { "wq", { "Looks good", "", "two lines" } },
                { "x", { "Looks good", "", "two lines" } },
                { "w | quit", { "Looks good", "", "two lines" } },
                { "wq", { "" }, {} },
            }) do
                local answers = {}
                Util.edit("Summary of #7", function(lines)
                    table.insert(answers, lines or "none")
                end)
                local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
                H.ok(win ~= origin, "edit opened no window")
                local cfg = vim.api.nvim_win_get_config(win)
                local shown = { cfg.relative, cfg.title[1][1], vim.bo[buf].filetype }
                H.eq(shown, { "editor", " Summary of #7 ", "markdown" })
                vim.api.nvim_buf_set_lines(buf, 0, -1, false, case[3] or case[2])
                vim.cmd(case[1])
                H.eq(answers, {}, "answered before the loop turned")
                vim.wait(50)
                H.eq({ answers, vim.api.nvim_buf_is_valid(buf) }, { { case[2] }, false }, case[1])
                H.eq(vim.api.nvim_get_current_win(), origin)
                vim.cmd.stopinsert()
            end
        end,
    },
    {
        "edit gives nil when its window closes without being written, and the text last written when it was",
        function()
            local cases = {
                {
                    "q!",
                    function()
                        vim.cmd("q!")
                    end,
                    "none",
                },
                {
                    "close untouched",
                    function()
                        vim.cmd("close")
                    end,
                    "none",
                    true,
                },
                {
                    "x untouched",
                    function()
                        vim.cmd("x")
                    end,
                    "none",
                    true,
                },
                {
                    "window closed",
                    function()
                        vim.api.nvim_win_close(0, true)
                    end,
                    "none",
                },
                {
                    "buffer wiped",
                    function()
                        vim.cmd("bwipeout!")
                    end,
                    "none",
                },
                {
                    "written, changed, then q!",
                    function()
                        vim.cmd("write")
                        vim.api.nvim_buf_set_lines(0, 0, -1, false, { "changed" })
                        vim.cmd("q!")
                    end,
                    { "typed" },
                },
            }
            for _, case in ipairs(cases) do
                local answers = {}
                Util.edit("Summary", function(lines)
                    table.insert(answers, lines or "none")
                end)
                local buf = vim.api.nvim_get_current_buf()
                if not case[4] then
                    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "typed" })
                end
                case[2]()
                vim.wait(50)
                H.eq({ answers, vim.api.nvim_buf_is_valid(buf) }, { { case[3] }, false }, case[1])
                vim.cmd.stopinsert()
            end
        end,
    },
}
