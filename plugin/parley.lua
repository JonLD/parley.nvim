vim.api.nvim_create_user_command("Parley", function(cmd)
    require("parley.command").run(cmd)
end, {
    nargs = "*",
    range = true,
    desc = "parley.nvim",
    complete = function(lead, line)
        return require("parley.command").complete(lead, line)
    end,
})
