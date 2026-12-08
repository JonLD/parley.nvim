-- Adapted from atlas.nvim's lua/atlas/pulls/providers/gitlab/api/line_code.lua, under the MIT licence in
-- ../ATLAS-LICENSE. atlas names its SHA-1 as copied from plantuml.nvim's lua/plantuml/sha1.lua.
local bit = require("bit")

local M = {}

local band, bor, bxor, bnot = bit.band, bit.bor, bit.bxor, bit.bnot
local lshift, rshift, rol, tobit = bit.lshift, bit.rshift, bit.rol, bit.tobit

--- `value` as four bytes, the most significant first.
---@param value integer
---@return string
local function big_endian(value)
    return string.char(
        band(rshift(value, 24), 255),
        band(rshift(value, 16), 255),
        band(rshift(value, 8), 255),
        band(value, 255)
    )
end

--- The SHA-1 digest of `s`, as 40 lower-case hex digits.
---@param s string
---@return string
function M.sha1(s)
    local h0, h1, h2, h3, h4 = 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0
    local length = #s
    s = s .. "\128" .. string.rep("\0", (55 - length) % 64) .. big_endian(0) .. big_endian(length * 8)
    for offset = 1, #s, 64 do
        local words = {}
        for i = 0, 15 do
            local start = offset + i * 4
            words[i] = bor(
                lshift(s:byte(start), 24),
                lshift(s:byte(start + 1), 16),
                lshift(s:byte(start + 2), 8),
                s:byte(start + 3)
            )
        end
        for i = 16, 79 do
            words[i] = rol(bxor(words[i - 3], words[i - 8], words[i - 14], words[i - 16]), 1)
        end

        local a, b, c, d, e = h0, h1, h2, h3, h4
        for i = 0, 79 do
            local f, k
            if i < 20 then
                f, k = bor(band(b, c), band(bnot(b), d)), 0x5a827999
            elseif i < 40 then
                f, k = bxor(b, c, d), 0x6ed9eba1
            elseif i < 60 then
                f, k = bor(band(b, c), band(b, d), band(c, d)), 0x8f1bbcdc
            else
                f, k = bxor(b, c, d), 0xca62c1d6
            end
            local next_a = tobit(rol(a, 5) + f + e + k + words[i])
            e, d, c, b, a = d, c, rol(b, 30), a, next_a
        end
        h0, h1, h2, h3, h4 = tobit(h0 + a), tobit(h1 + b), tobit(h2 + c), tobit(h3 + d), tobit(h4 + e)
    end

    return bit.tohex(h0) .. bit.tohex(h1) .. bit.tohex(h2) .. bit.tohex(h3) .. bit.tohex(h4)
end

--- GitLab's code for a line of a file's diff: the SHA-1 of the path, then the old and new line numbers, 0 for a
--- number the line does not have.
---@param path string
---@param old_line? integer
---@param new_line? integer
---@return string
function M.encode(path, old_line, new_line)
    return ("%s_%d_%d"):format(M.sha1(path), old_line or 0, new_line or 0)
end

return M
