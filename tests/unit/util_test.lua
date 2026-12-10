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
}
