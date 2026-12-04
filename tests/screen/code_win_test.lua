local H = require("tests.harness")

local function numbered(n)
    local out = {}
    for i = 1, n do
        out[i] = "line " .. i
    end
    return out
end
local TWO = { { "Claude", "first" }, { "You", "second" } }
local HEADER = "╭─ AI you and Claude"

local function open(specs)
    local p = H.project({ ["a.lua"] = numbered(40), ["b.lua"] = numbered(10) })
    for _, spec in ipairs(specs) do
        H.seed(p, vim.tbl_extend("force", { path = "a.lua" }, spec))
    end
    local child = H.child()
    child:parley(p)
    child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/a.lua"))
    child:lua([[
        require("parley.view").setup()
        require("parley.threads").attach(0)
        require("parley.view").refresh(true)
    ]])
    child:settle()
    return child, p
end

local function count_rows(child, plain)
    local n = 0
    for _, line in ipairs(child:screen()) do
        if line:find(plain, 1, true) then
            n = n + 1
        end
    end
    return n
end

local function float_count(child)
    return child:lua([[
        local code_win = require("parley.view.code_win").get(vim.api.nvim_get_current_win())
        return code_win and vim.tbl_count(code_win.floats) or 0
    ]])
end

local function namespace_names(child)
    return child:lua([[
        local names = {}
        for name in pairs(vim.api.nvim_get_namespaces()) do
            if vim.startswith(name, "parley_win_") then
                table.insert(names, name)
            end
        end
        return names
    ]])
end

return {
    {
        "a window switched to another buffer and back draws its threads once",
        function()
            local child, p = open({ { first = 5, comments = TWO } })
            child:cmd("edit " .. vim.fn.fnameescape(p.root .. "/b.lua"))
            child:settle()
            H.eq(count_rows(child, HEADER), 0)
            H.eq(float_count(child), 0)
            child:cmd("buffer #")
            child:settle()
            H.eq(count_rows(child, HEADER), 1)
            H.eq(float_count(child), 1)
        end,
    },
    {
        "no float outlives its window",
        function()
            local child = open({ { first = 5, comments = TWO } })
            child:cmd("split")
            child:settle()
            child:cmd("close")
            child:settle()
            local result = child:lua([[
                local CodeWin = require("parley.view.code_win")
                local owned = {}
                local count = 0
                for _, code_win in pairs(CodeWin.all()) do
                    count = count + 1
                    for _, float in pairs(code_win.floats) do
                        owned[float] = true
                    end
                end
                local stray = {}
                for _, win in ipairs(vim.api.nvim_list_wins()) do
                    local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win))
                    if vim.startswith(name, "parley://") and not owned[win] then
                        table.insert(stray, win)
                    end
                end
                return { count = count, stray = stray }
            ]])
            H.eq(result.stray, {})
            H.eq(result.count, 1)
        end,
    },
    {
        "closing and opening splits reuses namespaces",
        function()
            local child = open({ { first = 5, comments = TWO } })
            for _ = 1, 5 do
                child:cmd("split")
                child:settle()
                child:cmd("close")
                child:settle()
            end
            local names = namespace_names(child)
            H.eq(#names, 2, "parley_win_ namespaces: " .. vim.inspect(names))
        end,
    },
    {
        "closing a window's threads twice gives its namespace back once",
        function()
            local child = open({ { first = 5, comments = TWO } })
            local ns = child:lua([[
                local CodeWin = require("parley.view.code_win")
                local win = vim.api.nvim_get_current_win()
                local code_win = CodeWin.get(win)
                code_win:close()
                code_win:close()
                vim.cmd("noautocmd split")
                return { CodeWin.ensure(vim.api.nvim_get_current_win()).ns, CodeWin.ensure(win).ns }
            ]])
            H.ok(ns[1] ~= ns[2], "two windows share namespace " .. ns[1])
        end,
    },
    {
        "a reused namespace draws only in its new window",
        function()
            local child = open({ { first = 5, comments = TWO } })
            child:cmd("vsplit")
            child:settle()
            child:cmd("close")
            child:settle()
            child:cmd("vsplit")
            child:cmd("vertical resize 50")
            child:settle()
            local result = child:lua(
                [[
                    local header = ...
                    vim.cmd("redraw")
                    local out = {}
                    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
                        if vim.api.nvim_win_get_config(win).relative == "" then
                            local info = vim.fn.getwininfo(win)[1]
                            local rows = {}
                            for r = info.winrow, info.winrow + info.height - 1 do
                                local cells = {}
                                for c = info.wincol + info.textoff, info.wincol + info.width - 1 do
                                    cells[#cells + 1] = vim.fn.screenstring(r, c)
                                end
                                local text = table.concat(cells):gsub("%s+$", "")
                                if text:find(header, 1, true) then
                                    table.insert(rows, vim.fn.strdisplaywidth(text))
                                end
                            end
                            table.insert(out, { width = info.width - info.textoff, rows = rows })
                        end
                    end
                    return out
                ]],
                -- A narrow window shortens the title, so only its start is sure to show.
                "╭─ AI "
            )
            H.eq(#result, 2)
            H.ok(result[1].width ~= result[2].width, "windows of one width: " .. vim.inspect(result))
            for _, win in ipairs(result) do
                H.eq(win.rows, { win.width })
            end
            local names = namespace_names(child)
            H.eq(#names, 2, "parley_win_ namespaces: " .. vim.inspect(names))
        end,
    },
}
