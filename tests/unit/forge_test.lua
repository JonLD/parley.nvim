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

return {
    {
        "get requires a registered forge by its name",
        function()
            with_fake({}, function()
                H.eq(Forge.get("fake").name, "fake")
                H.eq(Forge.get("nope"), nil)
            end)
        end,
    },
    {
        "GitLab is registered, and nothing else but what a test installs",
        function()
            H.eq(Forge.forges, { gitlab = "parley.forge.gitlab" })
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
        "uninstall takes the made-up forge away",
        function()
            Fake.install()
            Fake.uninstall()
            H.eq(Forge.get("fake"), nil)
            H.eq(Forge.of("forge.example"), nil)
        end,
    },
}
