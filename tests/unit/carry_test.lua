local Carry = require("parley.carry")
local H = require("tests.harness")
local carry = Carry.carry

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
            case({ "a", "b", "c", "d", "e" }, 3, 4, { first = 3, last = 4, outdated = false, changed = false })
        end,
    },
    {
        "lines added above",
        function()
            case(
                { "X", "Y", "a", "b", "c", "d", "e" },
                3,
                4,
                { first = 5, last = 6, outdated = false, changed = false }
            )
        end,
    },
    {
        "lines added below",
        function()
            case({ "a", "b", "c", "d", "e", "X" }, 3, 4, { first = 3, last = 4, outdated = false, changed = false })
        end,
    },
    {
        "a line added inside the range",
        function()
            case({ "a", "b", "X", "c", "d", "e" }, 2, 3, { first = 2, last = 4, outdated = false, changed = false })
        end,
    },
    {
        "one line rewritten as three",
        function()
            case(
                { "a", "b", "C1", "C2", "C3", "d", "e" },
                3,
                3,
                { first = 3, last = 5, outdated = false, changed = true }
            )
        end,
    },
    {
        "three lines rewritten as one",
        function()
            case({ "a", "X", "e" }, 2, 4, { first = 2, last = 2, outdated = false, changed = true })
        end,
    },
    {
        "a line inside a larger rewrite",
        function()
            case({ "a", "X", "Y", "Z", "e" }, 3, 3, { first = 3, last = 3, outdated = false, changed = true })
        end,
    },
    {
        "the whole range removed",
        function()
            case({ "a", "b", "e" }, 3, 4, { first = 2, last = 2, outdated = true, changed = true })
        end,
    },
    {
        "part of the range removed",
        function()
            case({ "a", "b", "e" }, 2, 4, { first = 2, last = 2, outdated = false, changed = true })
        end,
    },
    {
        "the first line removed",
        function()
            case({ "b", "c", "d", "e" }, 1, 1, { first = 1, last = 1, outdated = true, changed = true })
        end,
    },
    {
        "the last line, with lines added above",
        function()
            case({ "X", "a", "b", "c", "d", "e" }, 5, 5, { first = 6, last = 6, outdated = false, changed = false })
        end,
    },
    {
        "everything removed",
        function()
            case({}, 2, 3, { first = 1, last = 1, outdated = true, changed = true })
        end,
    },
    {
        "no final newline in the new text",
        function()
            local r = carry(OLD, "X\na\nb\nc\nd\ne", 5, 5)
            H.eq({ r.first, r.last, r.outdated }, { 6, 6, false })
        end,
    },
    {
        "carry reports rewritten lines as changed",
        function()
            local r = Carry.carry("a\nb\nc\n", "a\nB\nc\n", 2, 2)
            H.eq({ r.first, r.last, r.outdated, r.changed }, { 2, 2, false, true })
            H.eq(Carry.carry("a\nb\nc\n", "x\na\nb\nc\n", 2, 2).changed, false)
        end,
    },
    {
        "place: with the base's text, carried",
        function()
            H.eq(
                Carry.place({ snapshot = "s" }, "a\nb\n", "x\na\nb\n", 2, 2),
                { first = 3, last = 3, outdated = false, changed = false, shown = true }
            )
            H.eq(Carry.place({ snapshot = "s" }, "a\nb\n", "a\n", 2, 2).outdated, Carry.REMOVED)
        end,
    },
    {
        "place: a missing snapshot is unsure and still shown; a missing commit is not shown",
        function()
            H.eq(
                Carry.place({ snapshot = "s" }, nil, "a\n", 4, 5),
                { first = 4, last = 5, outdated = Carry.UNSURE, changed = false, shown = true }
            )
            H.eq(
                Carry.place({ commit = "c", path = "a.lua" }, nil, "a\n", 4, 5),
                { first = 4, last = 5, outdated = Carry.NO_COMMIT, changed = false, shown = false }
            )
        end,
    },
    {
        "outdated gives placing's word, else outdated for a rewritten range of a thread that is not an AI thread",
        function()
            local function placed(outdated, changed)
                return { first = 1, last = 1, outdated = outdated, changed = changed, shown = true }
            end
            for _, word in ipairs({ Carry.REMOVED, Carry.UNSURE, Carry.NO_COMMIT }) do
                H.eq(Carry.outdated("ai", placed(word, true)), word)
                H.eq(Carry.outdated("review", placed(word, false), Carry.CHANGED), word)
            end
            H.eq(Carry.outdated("review", placed(false, true)), Carry.CHANGED)
            H.eq(Carry.outdated("review", placed(false, true), false), Carry.CHANGED)
            H.eq(Carry.outdated("review", placed(false, true), "not on Fake any more"), false)
            H.eq(Carry.outdated("ai", placed(false, true)), false)
            H.eq(Carry.outdated("review", placed(false, false)), false)
            H.eq(Carry.outdated("ai", placed(false, false)), false)
        end,
    },
    {
        "the flags' words",
        function()
            H.eq(
                { Carry.REMOVED, Carry.UNSURE, Carry.NO_COMMIT, Carry.CHANGED },
                { "lines removed", "position unsure", "commit not in this repo", "outdated" }
            )
        end,
    },
}
