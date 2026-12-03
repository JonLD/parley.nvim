local M = {}

M.defaults = {
    -- nil: stdpath("data") .. "/parley". A string: that base folder.
    -- A function(info) -> folder, info = { root, branch, repo_slug, branch_slug }.
    dir = nil,
    save_delay_ms = 500,
    -- left bar of a thread: "kind" or "author"
    bars = "kind",
    -- false turns a key off
    keys = {
        down = "j",
        up = "k",
        fold_toggle = "za",
        fold_open = "zo",
        fold_close = "zc",
        next = "]r",
        prev = "[r",
        new_ai = "<leader>in",
        reply = "<leader>ir",
        resolve = "<leader>id",
        delete = "<leader>ix",
    },
}

local current = vim.deepcopy(M.defaults)

--- Deep-merges `opts` over the defaults and replaces the settings.
function M.set(opts)
    current = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {})
end

function M.get()
    return current
end

return M
