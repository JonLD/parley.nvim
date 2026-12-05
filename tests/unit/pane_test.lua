local Config = require("parley.config")
local H = require("tests.harness")
local Pane = require("parley.pane")

--- Runs `body` with a revision buffer that a made-up diffview shows in its right pane as a.lua of a project, the
--- diffview file being `file` with `bufnr`, `symbol`, `path` and `adapter` filled in, and `rev_module` as the loaded
--- `diffview.vcs.rev`. `body` is given the buffer and the project.
local function with_diffview(file, rev_module, body)
    local p = H.project({ ["a.lua"] = { "a" } })
    Config.setup({ dir = p.base })
    local buf = vim.api.nvim_create_buf(true, false)
    vim.bo[buf].buftype = "nofile"
    vim.api.nvim_buf_set_name(buf, "diffview:///fake/a.lua")
    file = vim.tbl_extend(
        "force",
        { bufnr = buf, symbol = "b", path = "a.lua", adapter = { ctx = { toplevel = p.root } } },
        file
    )
    package.loaded["diffview.vcs.rev"] = rev_module
    package.loaded["diffview.lib"] = {
        views = {
            {
                cur_entry = {
                    layout = {
                        symbols = { "a", "b" },
                        files = function()
                            return { file }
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

local REV = { RevType = { COMMIT = 1 } }

return {
    {
        "a diffview file of a commit gives its pane with the commit",
        function()
            with_diffview({ rev = { type = 1, commit = "abc123" } }, REV, function(buf)
                local pane = assert(Pane.of(buf), "no pane")
                H.eq({ pane.side, pane.path, pane.commit }, { "new", "a.lua", "abc123" })
            end)
        end,
    },
    {
        "a diffview file without a rev still gives its pane, with no commit",
        function()
            with_diffview({}, REV, function(buf)
                local pane = assert(Pane.of(buf), "no pane")
                H.eq({ pane.side, pane.path, pane.commit }, { "new", "a.lua", nil })
            end)
        end,
    },
    {
        "a diffview file still gives its pane, with no commit, when diffview's revision module is not loaded",
        function()
            with_diffview({ rev = { type = 1, commit = "abc123" } }, nil, function(buf)
                local pane = assert(Pane.of(buf), "no pane")
                H.eq({ pane.side, pane.path, pane.commit }, { "new", "a.lua", nil })
            end)
        end,
    },
}
