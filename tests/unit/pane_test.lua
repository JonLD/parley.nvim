local Config = require("parley.config")
local H = require("tests.harness")
local Pane = require("parley.pane")

--- Runs `body` with a revision buffer that a made-up diffview shows in its right pane as a.lua of a project, the
--- diffview file being `file` with `bufnr`, `symbol`, `path` and `adapter` filled in, and `rev_module` as the loaded
--- `diffview.vcs.rev`. `body` is given the buffer and the project. With `opts.original`, it is made as the original
--- diffview (sindrets) makes its index: the layout has no `symbols`, and the buffer is a normal one. `opts.others` are
--- the symbols of the layout's other panes, "a" by default.
---@param opts { original?: boolean, others?: string[] }
local function with_diffview(file, rev_module, opts, body)
    local p = H.project({ ["a.lua"] = { "a" } })
    Config.setup({ dir = p.base })
    local buf = vim.api.nvim_create_buf(true, false)
    vim.bo[buf].buftype = opts.original and "" or "nofile"
    vim.api.nvim_buf_set_name(buf, "diffview:///fake/a.lua")
    file = vim.tbl_extend(
        "force",
        { bufnr = buf, symbol = "b", path = "a.lua", adapter = { ctx = { toplevel = p.root } } },
        file
    )
    local files = { file }
    for _, symbol in ipairs(opts.others or { "a" }) do
        table.insert(files, { symbol = symbol, path = "a.lua", adapter = file.adapter })
    end
    package.loaded["diffview.vcs.rev"] = rev_module
    package.loaded["diffview.lib"] = {
        views = {
            {
                cur_entry = {
                    layout = {
                        symbols = not opts.original and { "a", "b" } or nil,
                        files = function()
                            return files
                        end,
                    },
                },
            },
        },
    }
    local ok, err = pcall(body, buf, p)
    package.loaded["diffview.lib"], package.loaded["diffview.vcs.rev"] = nil, nil
    Pane.forget(buf)
    vim.api.nvim_buf_delete(buf, { force = true })
    Config.setup()
    assert(ok, err)
end

local REV = { RevType = { COMMIT = 1, STAGE = 3 } }

return {
    {
        "a diffview file of a commit gives its pane with the commit",
        function()
            with_diffview({ rev = { type = 1, commit = "abc123" } }, REV, {}, function(buf)
                local pane = assert(Pane.of(buf), "no pane")
                H.eq({ pane.side, pane.path, pane.commit }, { "new", "a.lua", "abc123" })
            end)
        end,
    },
    {
        "a diffview file without a rev still gives its pane, with no commit",
        function()
            with_diffview({}, REV, {}, function(buf)
                local pane = assert(Pane.of(buf), "no pane")
                H.eq({ pane.side, pane.path, pane.commit }, { "new", "a.lua", nil })
            end)
        end,
    },
    {
        "a diffview file still gives its pane, with no commit, when diffview's revision module is not loaded",
        function()
            with_diffview({ rev = { type = 1, commit = "abc123" } }, nil, {}, function(buf)
                local pane = assert(Pane.of(buf), "no pane")
                H.eq({ pane.side, pane.path, pane.commit }, { "new", "a.lua", nil })
            end)
        end,
    },
    {
        "the original diffview's index buffer, a normal one in a layout without symbols, gives its pane and is no file",
        function()
            local index = { symbol = "a", rev = { type = 3, stage = 0 } }
            with_diffview(index, REV, { original = true, others = { "b" } }, function(buf)
                H.eq(Pane.is_file(buf), false)
                local pane = assert(Pane.of(buf), "no pane")
                H.eq({ pane.side, pane.path, pane.commit }, { "old", "a.lua", nil })
            end)
        end,
    },
    {
        "a merge layout's file gives no pane",
        function()
            with_diffview({}, REV, { original = true, others = { "a", "c" } }, function(buf)
                H.eq(Pane.of(buf), nil)
            end)
        end,
    },
}
