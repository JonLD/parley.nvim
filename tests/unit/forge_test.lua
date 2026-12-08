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
        "uninstall takes the made-up forge away",
        function()
            Fake.install()
            Fake.uninstall()
            H.eq(Forge.get("fake"), nil)
            H.eq(Forge.of("forge.example"), nil)
        end,
    },
}
