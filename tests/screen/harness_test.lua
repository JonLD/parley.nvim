local H = require("tests.harness")
return {
    {
        "child shows virtual lines and a float, and takes keys one at a time",
        function()
            local child = H.child()
            child:lua([[
                vim.api.nvim_buf_set_lines(0, 0, -1, false, { "one", "two", "three" })
                local ns = vim.api.nvim_create_namespace("t")
                vim.api.nvim_buf_set_extmark(0, ns, 1, 0, {
                    virt_lines = { { { "HEADER", "Comment" } }, { { "", "Normal" } } },
                })
                local b = vim.api.nvim_create_buf(false, true)
                vim.api.nvim_buf_set_lines(b, 0, -1, false, { "float text" })
                vim.api.nvim_open_win(b, false, {
                    relative = "win", win = 0, row = 3, col = 4, width = 20, height = 1, style = "minimal",
                })
            ]])
            child:keys("jjiZ<Esc>")
            local s = child:screen()
            H.has(s[3], "HEADER")
            H.has(s[4], "float text")
            H.has(s[5], "Zthree")
            H.eq(child:row("float text"), 4)
        end,
    },
    {
        "git_repo makes a committed repo",
        function()
            local root = H.git_repo({ ["src/a.lua"] = { "x" } })
            H.eq(H.read(root .. "/src/a.lua"), { "x" })
            H.eq(H.git(root, "status", "--porcelain"), "")
            H.eq(H.git(root, "branch", "--show-current"), "main")
        end,
    },
}
