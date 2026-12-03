local H = require("tests.harness")
local carry = require("parley.carry").carry

local function text(lines)
    return #lines == 0 and "" or table.concat(lines, "\n") .. "\n"
end
local OLD = text({ "a", "b", "c", "d", "e" })
local function case(new, first, last, expected)
    H.eq(carry(OLD, text(new), first, last), expected)
end

return {
    {
        "unchanged text",
        function()
            case({ "a", "b", "c", "d", "e" }, 3, 4, { first = 3, last = 4, outdated = false })
        end,
    },
    {
        "lines added above",
        function()
            case({ "X", "Y", "a", "b", "c", "d", "e" }, 3, 4, { first = 5, last = 6, outdated = false })
        end,
    },
    {
        "lines added below",
        function()
            case({ "a", "b", "c", "d", "e", "X" }, 3, 4, { first = 3, last = 4, outdated = false })
        end,
    },
    {
        "a line added inside the range",
        function()
            case({ "a", "b", "X", "c", "d", "e" }, 2, 3, { first = 2, last = 4, outdated = false })
        end,
    },
    {
        "one line rewritten as three",
        function()
            case({ "a", "b", "C1", "C2", "C3", "d", "e" }, 3, 3, { first = 3, last = 5, outdated = false })
        end,
    },
    {
        "three lines rewritten as one",
        function()
            case({ "a", "X", "e" }, 2, 4, { first = 2, last = 2, outdated = false })
        end,
    },
    {
        "a line inside a larger rewrite",
        function()
            case({ "a", "X", "Y", "Z", "e" }, 3, 3, { first = 3, last = 3, outdated = false })
        end,
    },
    {
        "the whole range removed",
        function()
            case({ "a", "b", "e" }, 3, 4, { first = 2, last = 2, outdated = true })
        end,
    },
    {
        "part of the range removed",
        function()
            case({ "a", "b", "e" }, 2, 4, { first = 2, last = 2, outdated = false })
        end,
    },
    {
        "the first line removed",
        function()
            case({ "b", "c", "d", "e" }, 1, 1, { first = 1, last = 1, outdated = true })
        end,
    },
    {
        "the last line, with lines added above",
        function()
            case({ "X", "a", "b", "c", "d", "e" }, 5, 5, { first = 6, last = 6, outdated = false })
        end,
    },
    {
        "everything removed",
        function()
            case({}, 2, 3, { first = 1, last = 1, outdated = true })
        end,
    },
    {
        "no final newline in the new text",
        function()
            H.eq(carry(OLD, "X\na\nb\nc\nd\ne", 5, 5), { first = 6, last = 6, outdated = false })
        end,
    },
}
