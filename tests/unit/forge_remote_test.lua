local H = require("tests.harness")
local Remote = require("parley.forge.remote")

local function p(url)
    local r = Remote.parse(url)
    return r and (r.host .. " " .. r.project)
end

return {
    {
        "parse reads the host and project of ssh and https remotes",
        function()
            H.eq(p("git@code.example.com:group/sub/repo.git"), "code.example.com group/sub/repo")
            H.eq(p("ssh://git@Code.Example.com:2222/group/repo.git"), "code.example.com group/repo")
            H.eq(p("https://code.example.com/group/repo.git"), "code.example.com group/repo")
            H.eq(p("https://user:secret@code.example.com/group/repo/"), "code.example.com group/repo")
            H.eq(p("https://code.example.com/group/my%20repo.git"), "code.example.com group/my repo")
        end,
    },
    {
        "parse refuses what is not a forge's remote, saying why without the URL",
        function()
            for _, url in ipairs({
                "https://code.example.com/repo.git",
                "C:/somewhere/repo.git",
                "",
                "https://user:secret@code.example.com/repo.git",
            }) do
                local r, err = Remote.parse(url)
                H.eq(r, nil, url)
                H.ok(type(err) == "string" and err ~= "", "no reason for " .. vim.inspect(url))
                H.eq(err:find("secret", 1, true), nil)
            end
        end,
    },
    {
        "of reads the origin remote of a checkout",
        function()
            local project = H.project({ ["a.lua"] = { "x" } })
            H.git(project.root, "remote", "add", "origin", "git@code.example.com:group/repo.git")
            H.eq(Remote.of(project.root), { host = "code.example.com", project = "group/repo" })
        end,
    },
    {
        "of in a checkout with no origin gives nil and why, notifying nothing",
        function()
            local project = H.project({ ["a.lua"] = { "x" } })
            local notes = {}
            local notify = vim.notify
            vim.notify = function(msg)
                table.insert(notes, msg)
            end
            local ok, err = pcall(function()
                local r, why = Remote.of(project.root)
                H.eq({ r, why }, { nil, "this checkout has no origin remote" })
                H.eq(notes, {})
            end)
            vim.notify = notify
            assert(ok, err)
        end,
    },
}
