local Format = require("parley.format")

local M = {}

local api = vim.api

-- A review thread's label is its forge's, from `Render.label`.
local KINDS = {
    ai = { label = "AI", accent = "DiagnosticInfo" },
    review = { accent = "DiagnosticWarn" },
}

-- Who wrote a comment decides the colour of its name. The unsent reply has a colour of its own.
local AUTHOR_SOURCES = {
    claude = "DiagnosticInfo",
    you = "DiagnosticOk",
    draft = "DiagnosticWarn",
}

-- Other people share the first few of these that the colourscheme gives a colour not already in use, by a name or
-- by text inside a comment.
local OTHER_SOURCES = { "String", "Statement", "Number", "Special", "Identifier", "DiagnosticHint", "Constant", "Type" }
local OTHERS = 4

-- What markdown colours inside a comment's text: a name in one of these colours reads as part of the text.
local TEXT_CAPTURES = {
    "@markup.raw.markdown_inline",
    "@markup.strong.markdown_inline",
    "@markup.italic.markdown_inline",
    "@markup.strikethrough.markdown_inline",
    "@markup.link.label.markdown_inline",
    "@markup.link.url.markdown_inline",
    "@markup.quote.markdown",
}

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

--- The kind's highlight groups, and its label: none for "review", whose label is its forge's.
---@param kind "ai"|"review"
---@return { label?: string, hl: string, line_hl: string, sign_hl: string }
function M.kind(kind)
    local hl = "Parley" .. part(kind)
    return { label = KINDS[kind].label, hl = hl, line_hl = hl .. "Line", sign_hl = hl .. "Sign" }
end

--- The group of an author's name: `key` is an author key or "draft".
function M.label(key)
    return "ParleyLabel" .. part(key)
end

--- The group of the bar beside a comment: `key` an author key, "draft", "ai" or "review", `shade` "a" or "b".
function M.bar(key, shade)
    return "ParleyBar" .. part(key) .. part(shade)
end

--- The background of every second comment: `shade` "a" or "b".
function M.shade(shade)
    return "ParleyShade" .. part(shade)
end

--- The group of the word pending beside a pending comment's author.
M.PENDING = "ParleyPending"

--- The groups of the notices in the list a submit shows: a draft that may have been posted, and the drafts not posted.
M.SUBMIT_WARNING = "ParleySubmitWarning"
M.SUBMIT_UNSENT = "ParleySubmitUnsent"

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
    if author == Format.OWN_AUTHORS.claude then
        return "claude"
    elseif author == Format.OWN_AUTHORS.you then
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
    set(M.PENDING, { link = "DiagnosticHint" })
    set(M.SUBMIT_WARNING, { link = "DiagnosticWarn" })
    set(M.SUBMIT_UNSENT, { link = "DiagnosticInfo" })
    for _, shade in ipairs(SHADES) do
        set(M.shade(shade), { bg = shades[shade] })
    end

    local colours, taken = {}, {}
    for key, source in pairs(AUTHOR_SOURCES) do
        colours[key] = fg_of(source) or normal.fg
        taken[colours[key] or 0] = true
    end
    -- Plain text has Normal's colour, which stays free for a name: it is bold, and a colourscheme with few colours
    -- would leave none.
    for _, capture in ipairs(TEXT_CAPTURES) do
        local fg = fg_of(capture)
        if fg and fg ~= normal.fg then
            taken[fg] = true
        end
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
    local group = api.nvim_create_augroup("parley.view.highlights", { clear = true })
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
