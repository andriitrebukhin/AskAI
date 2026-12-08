-- Ask AI: wire format shared with the companion app (see companion/askai_companion.py).
local ADDON, ns = ...

local Codec = {}
ns.Codec = Codec

local floor, char, byte, concat = math.floor, string.char, string.byte, table.concat

Codec.HEADER_BYTES = 12
Codec.KIND_QUESTION = 1
Codec.KIND_READY = 2
Codec.KIND_PING = 3

function Codec.Adler32(s)
    local a, b = 1, 0
    for i = 1, #s do
        a = (a + byte(s, i)) % 65521
        b = (b + a) % 65521
    end
    return b * 65536 + a
end

local function u16(n)
    return char(floor(n / 256) % 256, n % 256)
end

local function u32(n)
    return char(floor(n / 16777216) % 256, floor(n / 65536) % 256, floor(n / 256) % 256, n % 256)
end

-- Frame = "AI", version, kind, id (2), payload length (2), adler32 of payload (4), payload.
function Codec.Frame(kind, id, payload)
    return "AI" .. char(1, kind) .. u16(id) .. u16(#payload) .. u32(Codec.Adler32(payload)) .. payload
end

local B64 = {}
do
    local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    for i = 1, 64 do
        B64[byte(alphabet, i)] = i - 1
    end
end

function Codec.Base64Decode(s)
    local out, n = {}, 0
    local acc, bits = 0, 0
    for i = 1, #s do
        local v = B64[byte(s, i)]
        if v then
            acc = acc * 64 + v
            bits = bits + 6
            if bits >= 8 then
                bits = bits - 8
                local p = 2 ^ bits
                local b = floor(acc / p)
                acc = acc - b * p
                n = n + 1
                out[n] = char(b)
            end
        end
    end
    return concat(out)
end
