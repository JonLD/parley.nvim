local M = {}

local api = vim.api

local KINDS = {
    ai = { label = "AI", accent = "DiagnosticInfo" },
    gl = { label = "GL", accent = "DiagnosticWarn" },
}

-- Who wrote a comment decides the colour of its name. The unsent reply has a colour of its own.
local AUTHOR_SOURCES = {
    claude = "DiagnosticInfo",
    you = "DiagnosticOk",
    draft = "DiagnosticWarn",
}

-- Other people share the first few of these that the colourscheme gives a colour not already in use.
local OTHER_SOURCES = { "String", "Statement", "Number", "Special", "Identifier", "DiagnosticHint", "Constant", "Type" }
local OTHERS = 4

local SHADES = { "a", "b" }

local function fg_of(group)
    return api.nvim_get_hl(0, { name = group, link = false }).fg
end

local function blend(fg, bg, alpha)
    local function channel(shift)
        local f = bit.band(bit.rshift(fg, shift), 0xff)
        local b = bit.band(bit.rshift(bg, shift), 0xff)
        return math.floor(f * alpha + b * (1 - alpha) + 0.5)
    end
    return channel(16) * 0x10000 + channel(8) * 0x100 + channel(0)
end

--- "other1" becomes "Other1".
local function part(s)
    return s:sub(1, 1):upper() .. s:sub(2)
end

---@param kind "ai"|"gl"
---@return { label: string, hl: string, line_hl: string, sign_hl: string }
function M.kind(kind)
    local hl = "Parley" .. part(kind)
    return { label = KINDS[kind].label, hl = hl, line_hl = hl .. "Line", sign_hl = hl .. "Sign" }
end

--- The group of an author's name, or of a kind's: `key` is an author key, "draft", "ai" or "gl".
function M.label(key)
    return "ParleyLabel" .. part(key)
end

--- The group of the bar beside a comment: `key` as for `label`, `shade` "a" or "b".
function M.bar(key, shade)
    return "ParleyBar" .. part(key) .. part(shade)
end

--- The background of every second comment: `shade` "a" or "b".
function M.shade(shade)
    return "ParleyShade" .. part(shade)
end

-- [group] = its definition as parley last set it, read back from Neovim.
local ours = {}

-- Loading a colourscheme drops the `default` mark from groups it does not clear, so it is not compared.
local function get(name)
    local hl = api.nvim_get_hl(0, { name = name })
    hl.default = nil
    return hl
end

--- Defines group `name` when it is empty or still as parley last set it. A definition the user or the
--- colourscheme gave it is kept.
local function set(name, spec)
    local current = get(name)
    if not vim.tbl_isempty(current) then
        if not vim.deep_equal(current, ours[name]) then
            ours[name] = nil
            return
        end
        api.nvim_set_hl(0, name, {})
    end
    spec.default = true
    api.nvim_set_hl(0, name, spec)
    ours[name] = get(name)
end

---@return string "claude", "you" or "other1" to "other4"
function M.author_key(author)
    if author == "Claude" then
        return "claude"
    elseif author == "You" then
        return "you"
    end
    local sum = 0
    for i = 1, #author do
        sum = sum + author:byte(i)
    end
    return "other" .. (sum % OTHERS + 1)
end

local function define()
    local normal = api.nvim_get_hl(0, { name = "Normal", link = false })
    local body_bg = normal.bg
    -- A thread sits on the editor's own background. Every second comment is lifted a touch.
    local shades = {
        a = body_bg,
        b = (normal.bg and normal.fg) and blend(normal.fg, normal.bg, 0.05)
            or api.nvim_get_hl(0, { name = "CursorLine", link = false }).bg,
    }
    set("ParleyBody", { fg = normal.fg, bg = body_bg })
    set("ParleyMeta", { fg = fg_of("Comment"), bg = body_bg })
    for _, shade in ipairs(SHADES) do
        set(M.shade(shade), { bg = shades[shade] })
    end

    local colours, taken = {}, {}
    for key, source in pairs(AUTHOR_SOURCES) do
        colours[key] = fg_of(source) or normal.fg
        taken[colours[key] or 0] = true
    end
    local others = {}
    for _, source in ipairs(OTHER_SOURCES) do
        local fg = fg_of(source)
        if fg and not taken[fg] and #others < OTHERS then
            taken[fg] = true
            table.insert(others, fg)
        end
    end
    for i = 1, OTHERS do
        colours["other" .. i] = others[(i - 1) % math.max(#others, 1) + 1] or normal.fg
    end
    for key, fg in pairs(colours) do
        set(M.label(key), { fg = fg, bold = true })
        for _, shade in ipairs(SHADES) do
            set(M.bar(key, shade), { fg = fg, bg = shades[shade] })
        end
    end

    -- The outline of a thread is in the colour of its kind: bold for the label, plain for the lines.
    for kind, k in pairs(KINDS) do
        local accent = fg_of(k.accent) or normal.fg
        local names = M.kind(kind)
        set(names.hl, { fg = accent, bg = body_bg, bold = true })
        set(names.line_hl, { fg = accent, bg = body_bg })
        set(names.sign_hl, { fg = accent, bold = true })
        set(M.label(kind), { fg = accent, bold = true })
        for _, shade in ipairs(SHADES) do
            set(M.bar(kind, shade), { fg = accent, bg = shades[shade] })
        end
    end
end

local DESC = "parley: highlights"

--- Defines the groups, and again whenever the colourscheme changes. Under the default colourscheme a change of
--- 'background', such as the one Neovim makes once the terminal reports its colour, changes the colours without a
--- ColorScheme event. Called during startup, it defines them once more when startup is over, as neither event fires
--- for a 'background' set before VimEnter or a colourscheme loaded by a VimEnter autocommand that is not nested.
function M.setup()
    define()
    local group = api.nvim_create_augroup("Parley", { clear = false })
    for _, autocmd in ipairs(api.nvim_get_autocmds({ group = group })) do
        if autocmd.desc == DESC then
            api.nvim_del_autocmd(autocmd.id)
        end
    end
    api.nvim_create_autocmd("ColorScheme", { group = group, desc = DESC, callback = define })
    api.nvim_create_autocmd("OptionSet", { group = group, pattern = "background", desc = DESC, callback = define })
    if vim.v.vim_did_enter == 0 then
        api.nvim_create_autocmd("VimEnter", {
            group = group,
            desc = DESC,
            once = true,
            callback = function()
                vim.schedule(define)
            end,
        })
    end
end

return M
