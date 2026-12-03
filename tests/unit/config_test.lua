local H = require("tests.harness")
local config = require("parley.config")

return {
    {
        "setup merges options over the defaults",
        function()
            config.setup({ save_delay_ms = 20, keys = { down = false } })
            H.eq(config.options.save_delay_ms, 20)
            H.eq(config.options.keys.down, false)
            H.eq(config.options.keys.up, "k")
            H.eq(config.options.bars, "kind")
        end,
    },
    {
        "changing the options does not change the defaults",
        function()
            config.setup()
            config.options.keys.down = "x"
            config.options.save_delay_ms = 1
            config.setup()
            H.eq(config.options.keys.down, "j")
            H.eq(config.options.save_delay_ms, 500)
        end,
    },
}
