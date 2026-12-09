local Diff = require("parley.forge.diff")
local H = require("tests.harness")

local function text(lines)
    return table.concat(lines, "\n") .. "\n"
end

---@return parley.ForgeFileDiff
local function file(diff, fields)
    return vim.tbl_extend("force", {
        old_path = "src/a.lua",
        new_path = "src/a.lua",
        new_file = false,
        deleted_file = false,
        renamed_file = false,
        diff = diff,
    }, fields or {})
end

-- Old lines 1-6 are a, b, c, d, e, f. New: a, b, C, X, d, e, f (c rewritten as C and X added after it).
local CHANGE = text({
    "@@ -1,6 +1,7 @@",
    " a",
    " b",
    "-c",
    "+C",
    "+X",
    " d",
    " e",
    " f",
})

local function pair(diff, side, line)
    return Diff.pair(file(diff), side, line)
end

return {
    {
        "hunk headers with and without counts",
        function()
            local hunks = Diff.hunks(text({
                "@@ -3,2 +3,4 @@ local function f()",
                " a",
                "-b",
                "+B",
                "+C",
                "+D",
                "@@ -10 +12 @@",
                "-x",
                "+y",
                "@@ -20,0 +22,1 @@",
                "+z",
            }))
            H.eq(hunks, {
                {
                    old_start = 3,
                    old_count = 2,
                    new_start = 3,
                    new_count = 4,
                    lines = { " a", "-b", "+B", "+C", "+D" },
                },
                { old_start = 10, old_count = 1, new_start = 12, new_count = 1, lines = { "-x", "+y" } },
                { old_start = 20, old_count = 0, new_start = 22, new_count = 1, lines = { "+z" } },
            })
        end,
    },
    {
        "file headers before the first hunk are not lines",
        function()
            local hunks = Diff.hunks(text({
                "diff --git a/src/a.lua b/src/a.lua",
                "--- a/src/a.lua",
                "+++ b/src/a.lua",
                "@@ -1,2 +1,2 @@",
                "--- removed",
                "+++ added",
                " kept",
            }))
            H.eq(hunks, {
                {
                    old_start = 1,
                    old_count = 2,
                    new_start = 1,
                    new_count = 2,
                    lines = { "--- removed", "+++ added", " kept" },
                },
            })
        end,
    },
    {
        "an added line has only a new number",
        function()
            H.eq({ pair(CHANGE, "new", 3) }, { { new_line = 3, kind = "added" } })
            H.eq({ pair(CHANGE, "new", 4) }, { { new_line = 4, kind = "added" } })
        end,
    },
    {
        "a removed line on the old side has only an old number",
        function()
            H.eq({ pair(CHANGE, "old", 3) }, { { old_line = 3, kind = "removed" } })
        end,
    },
    {
        "an unmodified line inside a hunk has both",
        function()
            H.eq({ pair(CHANGE, "new", 5) }, { { old_line = 4, new_line = 5, kind = "unmodified" } })
            H.eq({ pair(CHANGE, "old", 4) }, { { old_line = 4, new_line = 5, kind = "unmodified" } })
            H.eq({ pair(CHANGE, "new", 2) }, { { old_line = 2, new_line = 2, kind = "unmodified" } })
        end,
    },
    {
        "a line after two hunks is paired by their offsets",
        function()
            local diff = text({
                "@@ -3,2 +3,4 @@",
                " c",
                "-d",
                "+D1",
                "+D2",
                "+D3",
                "@@ -20,3 +22,1 @@",
                " t",
                "-u",
                "-v",
            })
            H.eq({ pair(diff, "new", 40) }, { { old_line = 40, new_line = 40, kind = "unmodified" } })
            H.eq({ pair(diff, "new", 10) }, { { old_line = 8, new_line = 10, kind = "unmodified" } })
            H.eq({ pair(diff, "old", 8) }, { { old_line = 8, new_line = 10, kind = "unmodified" } })
            H.eq({ pair(diff, "old", 40) }, { { old_line = 40, new_line = 40, kind = "unmodified" } })
        end,
    },
    {
        "a line before every hunk pairs with itself",
        function()
            local diff = text({ "@@ -10,2 +10,3 @@", " j", "+J", " k" })
            H.eq({ pair(diff, "new", 4) }, { { old_line = 4, new_line = 4, kind = "unmodified" } })
            H.eq({ pair(diff, "old", 9) }, { { old_line = 9, new_line = 9, kind = "unmodified" } })
        end,
    },
    {
        "a hunk with no lines on one side starts after its line",
        function()
            -- Old lines 5 and 6 removed after new line 4; new lines 9 and 10 added after old line 10.
            local diff = text({ "@@ -5,2 +4,0 @@", "-e", "-f", "@@ -10,0 +9,2 @@", "+X", "+Y" })
            H.eq({ pair(diff, "new", 4) }, { { old_line = 4, new_line = 4, kind = "unmodified" } })
            H.eq({ pair(diff, "new", 5) }, { { old_line = 7, new_line = 5, kind = "unmodified" } })
            H.eq({ pair(diff, "old", 6) }, { { old_line = 6, kind = "removed" } })
            H.eq({ pair(diff, "old", 10) }, { { old_line = 10, new_line = 8, kind = "unmodified" } })
            H.eq({ pair(diff, "new", 10) }, { { new_line = 10, kind = "added" } })
            H.eq({ pair(diff, "new", 11) }, { { old_line = 11, new_line = 11, kind = "unmodified" } })
        end,
    },
    {
        "`\\ No newline at end of file` is not a line",
        function()
            local diff = text({
                "@@ -1,2 +1,3 @@",
                " a",
                "-b",
                "\\ No newline at end of file",
                "+b",
                "+c",
                "\\ No newline at end of file",
            })
            H.eq(Diff.hunks(diff)[1].lines, { " a", "-b", "+b", "+c" })
            H.eq({ pair(diff, "new", 3) }, { { new_line = 3, kind = "added" } })
            H.eq({ pair(diff, "old", 2) }, { { old_line = 2, kind = "removed" } })
        end,
    },
    {
        "a file the forge gave no diff text for refuses",
        function()
            local found, err = Diff.pair(file(nil, { old_path = "src/old.lua", new_path = "src/big.lua" }), "new", 3)
            H.eq(found, nil)
            H.has(err, "src/big.lua")
            H.has(err, "the forge left the diff")
            local _, old_err = Diff.pair(file(nil, { old_path = "src/old.lua", new_path = "src/big.lua" }), "old", 3)
            H.has(old_err, "src/old.lua")
        end,
    },
    {
        "a rename-only file pairs every line as unmodified",
        function()
            local renamed = file("", { old_path = "src/old.lua", new_path = "src/new.lua", renamed_file = true })
            H.eq(Diff.hunks(""), {})
            H.eq({ Diff.pair(renamed, "new", 7) }, { { old_line = 7, new_line = 7, kind = "unmodified" } })
            H.eq({ Diff.pair(renamed, "old", 1) }, { { old_line = 1, new_line = 1, kind = "unmodified" } })
        end,
    },
    {
        "an empty diff of a new or deleted file refuses, as one left out",
        function()
            local added = file("", { old_path = "src/n.lua", new_path = "src/n.lua", new_file = true })
            local found, err = Diff.pair(added, "new", 3)
            H.eq({ found, err }, { nil, "the forge left the diff of src/n.lua out" })
            local gone = file("", { old_path = "src/d.lua", new_path = "src/d.lua", deleted_file = true })
            found, err = Diff.pair(gone, "old", 3)
            H.eq({ found, err }, { nil, "the forge left the diff of src/d.lua out" })
        end,
    },
    {
        "a hunk cut short refuses, its text's last line end being no blank line",
        function()
            local diff = "@@ -1,3 +1,3 @@\n l1\n-l2\n+L2\n"
            H.eq(Diff.hunks(diff)[1].lines, { " l1", "-l2", "+L2" })
            local found, err = pair(diff, "new", 3)
            H.eq({ found, err }, { nil, "the diff of src/a.lua is cut short in its hunk at new line 1" })
        end,
    },
    {
        "file finds a renamed file by either side's path",
        function()
            local renamed = file(CHANGE, { old_path = "src/old.lua", new_path = "src/new.lua", renamed_file = true })
            local other = file(CHANGE, { old_path = "src/b.lua", new_path = "src/b.lua" })
            local files = { other, renamed }
            H.eq(Diff.file(files, "new", "src/new.lua"), renamed)
            H.eq(Diff.file(files, "old", "src/old.lua"), renamed)
            H.eq(Diff.file(files, "new", "src/old.lua"), nil)
            H.eq(Diff.file(files, "old", "src/new.lua"), nil)
            H.eq(Diff.file(files, "new", "src/b.lua"), other)
        end,
    },
    {
        "file finds no new side of a deleted file and no old side of a new one",
        function()
            local added =
                file("@@ -0,0 +1 @@\n+a\n", { old_path = "src/n.lua", new_path = "src/n.lua", new_file = true })
            local gone =
                file("@@ -1 +0,0 @@\n-a\n", { old_path = "src/d.lua", new_path = "src/d.lua", deleted_file = true })
            local files = { added, gone }
            H.eq(Diff.file(files, "new", "src/n.lua"), added)
            H.eq(Diff.file(files, "old", "src/n.lua"), nil)
            H.eq(Diff.file(files, "old", "src/d.lua"), gone)
            H.eq(Diff.file(files, "new", "src/d.lua"), nil)
            H.eq({ Diff.pair(added, "new", 1) }, { { new_line = 1, kind = "added" } })
            H.eq({ Diff.pair(gone, "old", 1) }, { { old_line = 1, kind = "removed" } })
        end,
    },
    {
        "a new-side line beyond the end of the last hunk still pairs",
        function()
            H.eq({ pair(CHANGE, "new", 8) }, { { old_line = 7, new_line = 8, kind = "unmodified" } })
            H.eq({ pair(CHANGE, "new", 50) }, { { old_line = 49, new_line = 50, kind = "unmodified" } })
        end,
    },
    {
        "an empty line inside a hunk is an unmodified blank line",
        function()
            local diff = text({ "@@ -1,3 +1,3 @@", " a", "", "-c", "+C" })
            H.eq(Diff.hunks(diff)[1].lines, { " a", "", "-c", "+C" })
            H.eq({ pair(diff, "new", 2) }, { { old_line = 2, new_line = 2, kind = "unmodified" } })
            H.eq({ pair(diff, "new", 3) }, { { new_line = 3, kind = "added" } })
        end,
    },
}
