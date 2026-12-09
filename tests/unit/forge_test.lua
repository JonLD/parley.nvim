local Config = require("parley.config")
local Fake = require("tests.forge_fake")
local Forge = require("parley.forge")
local H = require("tests.harness")

--- Runs `body` with the made-up forge installed and the forge options `forge`, then puts both back.
local function with_fake(forge, body)
    Fake.install()
    Config.setup({ forge = forge })
    local ok, err = pcall(body)
    Fake.uninstall()
    Config.setup()
    assert(ok, err)
end

--- A provider that serves `served` and names nothing else.
---@param served string
---@return parley.Forge
local function serving(served)
    return {
        title = "Other",
        serves = function(host)
            return host == served
        end,
    }
end

return {
    {
        "get gives a registered forge by its name, and nil for a name parley does not know",
        function()
            with_fake({}, function()
                H.eq(Forge.get("fake").name, "fake")
                H.eq(Forge.get("nope"), nil)
                H.eq(Forge.forges.nope, nil)
            end)
        end,
    },
    {
        "get registers the GitLab provider when first asked for, and forges holds only what was registered",
        function()
            Forge.forges.gitlab = nil
            H.eq(Forge.forges, {})
            local gitlab = Forge.get("gitlab")
            H.eq(gitlab, require("parley.forge.gitlab"))
            H.eq(gitlab.name, "gitlab")
            H.eq(Forge.forges, { gitlab = gitlab })
            H.eq(Forge.get("gitlab"), gitlab)
        end,
    },
    {
        "register names the provider, keeps it under its name and gives it back",
        function()
            local provider = serving("one.example")
            local ok, err = pcall(function()
                H.eq(Forge.register("other", provider), provider)
                H.eq(provider.name, "other")
                H.eq(Forge.forges.other, provider)
                H.eq(Forge.get("other"), provider)
            end)
            Forge.forges.other = nil
            assert(ok, err)
        end,
    },
    {
        "a second register of a name replaces the first",
        function()
            local first, second = serving("one.example"), serving("two.example")
            local ok, err = pcall(function()
                Forge.register("other", first)
                Forge.register("other", second)
                H.eq(Forge.get("other"), second)
                H.eq(Forge.of("one.example"), nil)
                H.eq(Forge.of("two.example"), second)
            end)
            Forge.forges.other = nil
            assert(ok, err)
        end,
    },
    {
        "of finds the forge that serves a host",
        function()
            with_fake({}, function()
                H.eq(Forge.of("forge.example"), Forge.get("fake"))
                H.eq(Forge.of("other.example"), nil)
            end)
        end,
    },
    {
        "of finds a built-in forge that serves a host before it is registered",
        function()
            Forge.forges.gitlab = nil
            local gitlab = Forge.of("gitlab.example.com")
            H.eq(gitlab, require("parley.forge.gitlab"))
            H.eq(Forge.forges.gitlab, gitlab)
        end,
    },
    {
        "of takes the forge forge.hosts names for a host",
        function()
            with_fake({ hosts = { ["other.example"] = "fake" } }, function()
                H.eq(Forge.of("other.example"), Forge.get("fake"))
            end)
            with_fake({ hosts = { ["forge.example"] = "nope" } }, function()
                H.eq(Forge.of("forge.example"), nil)
            end)
        end,
    },
    {
        "unknown says why no forge serves a host, naming the forges parley knows",
        function()
            with_fake({}, function()
                H.eq(
                    Forge.unknown("Other.Example"),
                    "no forge parley knows (fake, gitlab) serves other.example by its name: if one of them does, name "
                        .. "it in forge.hosts"
                )
            end)
            with_fake({ hosts = { ["other.example"] = "gitlub" } }, function()
                H.eq(
                    Forge.unknown("other.example"),
                    "forge.hosts names gitlub for other.example, but parley knows no such forge (it knows fake, gitlab)"
                )
            end)
            Forge.forges.gitlab = nil
            H.has(Forge.unknown("other.example"), "(gitlab)")
        end,
    },
    {
        "stamp gives the forge, host and repo of the checkout",
        function()
            local checkout = H.project({ ["a.lua"] = { "x" } })
            H.git(checkout.root, "remote", "add", "origin", "git@forge.example:group/repo.git")
            with_fake({}, function()
                H.eq({ Forge.stamp(checkout.root) }, { { name = "fake", host = "forge.example", repo = "group/repo" } })
            end)
        end,
    },
    {
        "stamp refuses a host no forge serves",
        function()
            local checkout = H.project({ ["a.lua"] = { "x" } })
            H.eq({ Forge.stamp(checkout.root) }, { nil, "this checkout has no origin remote" })
            H.git(checkout.root, "remote", "add", "origin", "git@other.example:group/repo.git")
            with_fake({}, function()
                H.eq({ Forge.stamp(checkout.root) }, { nil, Forge.unknown("other.example") })
            end)
        end,
    },
    {
        "display gives a forge's label and words, and the neutral ones for a thread naming no known forge",
        function()
            with_fake({}, function()
                local fake = { label = "FK", thread = "change thread", draft = "change draft, not posted" }
                H.eq(Forge.display({ forge = { name = "fake" } }), fake)
                local neutral = { label = "RV", thread = "review thread", draft = "review draft, not posted" }
                H.eq(Forge.display({ forge = { name = "nope" } }), neutral)
                H.eq(Forge.display({}), neutral)
            end)
            local gitlab = { label = "GL", thread = "MR discussion", draft = "MR draft, not posted" }
            H.eq(Forge.display({ forge = { name = "gitlab" } }), gitlab)
        end,
    },
    {
        "the made-up forge's write calls answer in turn, are listed as given, and fail or hold as named",
        function()
            local fake = Fake.install({ diffs = { { old_path = "a", new_path = "a" } } })
            local ok, err = pcall(function()
                local conn, request, draft = { host = "forge.example" }, { number = 7 }, { lines = { "x" } }
                local got = {}
                local function keep(...)
                    table.insert(got, { n = select("#", ...), ... })
                end
                fake.post(conn, request, draft, {}, keep)
                fake.reply(conn, request, "thread-1", { "y" }, {}, keep)
                fake.comment(conn, request, { "z" }, {}, keep)
                fake.resolve(conn, request, "thread-1", true, keep)
                fake.diff(conn, request, keep)
                vim.wait(1000, function()
                    return #got == 5
                end)
                H.eq(got, {
                    { n = 1, { thread_id = "thread-1", comment_id = 1 } },
                    { n = 1, { thread_id = "thread-2", comment_id = 2 } },
                    { n = 1, { thread_id = "thread-3", comment_id = 3 } },
                    { n = 1, { thread_id = "thread-4", comment_id = 4 } },
                    { n = 1, { { old_path = "a", new_path = "a" } } },
                })
                H.eq(Fake.calls[1], { "post", conn, request, draft, {} })
                H.eq(Fake.calls[2], { "reply", conn, request, "thread-1", { "y" }, {} })
                H.eq(Fake.calls[3], { "comment", conn, request, { "z" }, {} })
                H.eq(Fake.calls[4], { "resolve", conn, request, "thread-1", true })
                H.ok(Fake.calls[1][4] == draft, "the draft is listed as given")

                fake =
                    Fake.install({ fail = { call = "post", err = "curl failed (7)", unsent = true }, hold = "reply" })
                got = {}
                fake.post(conn, request, draft, {}, keep)
                fake.reply(conn, request, "thread-1", { "y" }, {}, keep)
                vim.wait(1000, function()
                    return #got == 1
                end)
                H.eq(got, { { n = 4, nil, "curl failed (7)", nil, true } })
                Fake.held[1]()
                H.eq(got[2], { n = 1, { thread_id = "thread-2", comment_id = 2 } })
            end)
            Fake.uninstall()
            assert(ok, err)
        end,
    },
    {
        "the made-up forge's pending writes give a stand-in for a new review thread, and its edit, delete and submit "
            .. "answer, are listed, and fail or hold as named",
        function()
            local ok, err = pcall(function()
                local conn, request, draft = { host = "forge.example" }, { number = 7 }, { lines = { "x" } }
                local review = { event = "approve", summary = { "s" }, ids = { 1, 2 } }
                local fake = Fake.install()
                H.eq(fake.events, { "comment", "approve", "request_changes" })
                H.eq({ H.await(fake.post, conn, request, draft, { pending = true }) }, {
                    { thread_id = "pending-1", comment_id = 1 },
                })
                H.eq({ H.await(fake.reply, conn, request, "t", { "y" }, { pending = true }) }, {
                    { thread_id = "thread-2", comment_id = 2 },
                })
                H.eq({ H.await(fake.edit_pending, conn, request, 2, { "z" }) }, { {} })
                H.eq({ H.await(fake.delete_pending, conn, request, 2) }, { {} })
                H.eq({ H.await(fake.submit, conn, request, review) }, { {} })
                H.eq({ H.await(fake.comment, conn, request, { "c" }, { pending = true }) }, {
                    { thread_id = "thread-3", comment_id = 3 },
                })
                H.eq(Fake.calls, {
                    { "post", conn, request, draft, { pending = true } },
                    { "reply", conn, request, "t", { "y" }, { pending = true } },
                    { "edit_pending", conn, request, 2, { "z" } },
                    { "delete_pending", conn, request, 2 },
                    { "submit", conn, request, review },
                    { "comment", conn, request, { "c" }, { pending = true } },
                })

                fake =
                    Fake.install({ events = { "comment" }, fail = { call = "submit", err = "HTTP 500", status = 500 } })
                H.eq(fake.events, { "comment" })
                H.eq({ H.await(fake.submit, conn, request, review) }, { nil, "HTTP 500", 500 })
                fake = Fake.install({ fail = { call = "edit_pending", err = "HTTP 404", status = 404 } })
                H.eq({ H.await(fake.edit_pending, conn, request, 2, { "z" }) }, { nil, "HTTP 404", 404 })
                fake = Fake.install({ hold = "delete_pending" })
                local got
                fake.delete_pending(conn, request, 2, function(...)
                    got = { ... }
                end)
                Fake.wait_held(1)
                H.eq(got, nil)
                Fake.held[1]()
                H.eq(got, { {} })
            end)
            Fake.uninstall()
            assert(ok, err)
        end,
    },
    {
        "the made-up forge's pending answers from its spec, a list or a function of the request, and threads carry "
            .. "pending comments as given",
        function()
            local ok, err = pcall(function()
                local conn, request = { host = "forge.example" }, { number = 7 }
                local on_line = { comment_id = 3, lines = { "x" }, path = "a.lua", side = "new", first = 1, last = 1 }
                local listed = { on_line, { comment_id = 5, lines = { "general" } } }
                local comment = { author = "You", lines = { "y" }, forge_id = 4, pending = true }
                local fake = Fake.install({ pending = listed, threads = { { id = "t", comments = { comment } } } })
                H.eq(fake.pending_general, true)
                H.eq({ H.await(fake.pending, conn, request, "me") }, { listed })
                H.eq(Fake.calls[1], { "pending", conn, request, "me" })
                H.eq(H.await(fake.threads, conn, request, "me")[1].comments, { comment })

                fake = Fake.install({
                    pending_general = false,
                    pending = function(given)
                        return { { comment_id = given.number, lines = { "z" } } }
                    end,
                })
                H.eq(fake.pending_general, false)
                H.eq({ H.await(fake.pending, conn, request, "me") }, { { { comment_id = 7, lines = { "z" } } } })
                fake = Fake.install({ fail = { call = "pending", err = "HTTP 500", status = 500 } })
                H.eq({ H.await(fake.pending, conn, request, "me") }, { nil, "HTTP 500", 500 })
                fake = Fake.install()
                H.eq({ H.await(fake.pending, conn, request, "me") }, { {} })
            end)
            Fake.uninstall()
            assert(ok, err)
        end,
    },
    {
        "uninstall takes the made-up forge away",
        function()
            Fake.install()
            Fake.uninstall()
            H.eq(Forge.get("fake"), nil)
            H.eq(Forge.of("forge.example"), nil)
        end,
    },
}
