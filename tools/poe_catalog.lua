--[[
Author: WaterRun
Date: 2026-12-13
File: poe_catalog.lua
Description: Build a deterministic offline Poe model table from a saved public GET /v1/models response. Only text models with tool support are considered. No keys, prompts, prices or remote artwork are read or stored.
]]

package.path = "src/?.lua;" .. package.path
local json = require("yaca.json")
local source = assert(arg[1], "supply a public model inventory JSON file")
local day = assert(arg[2] and arg[2]:match("^%d%d%d%d%-%d%d%-%d%d$"), "supply the observation date")
local file <close> = assert(io.open(source, "rb"))
local body = assert(file:read(4 * 1024 * 1024 + 1))
assert(#body <= 4 * 1024 * 1024, "oversized inventory")
local data = assert(json.decode(body)).data
local records, known = {}, {}
local levels = { "none", "instant", "minimal", "low", "medium", "high", "xhigh", "max" }
local names = { "reasoning_effort", "effort", "thinking_level", "output_effort", "enable_thinking" }

-- Match a public enum value in a JSON array, ignoring absent or null fields.
--@param values table|nil Candidate values.
--@param wanted string Expected token.
--@return boolean True if the token was explicitly advertised.
local function contains(values, wanted)
    if type(values) == "table" then
        for _, value in ipairs(values) do if value == wanted then return true end end
    end
    return false
end

-- Keep the provider's own request parameter and only the levels it enumerated.
--@param params table|nil Optional public model parameters.
--@return string Wire field, or an empty string for no supported control.
--@return string Ordered space-separated menu values.
local function options(params)
    if type(params) == "table" then
        for _, key in ipairs(names) do
            for _, field in ipairs(params) do
                if field.name == key and type(field.schema) == "table" then
                    if key == "enable_thinking" and field.schema.type == "boolean" then return key, "off on" end
                    local values = {}
                    for _, level in ipairs(levels) do
                        if contains(field.schema.enum, level) then values[#values + 1] = level == "none" and "off" or level end
                    end
                    if #values > 0 then return key, table.concat(values, " ") end
                end
            end
        end
    end
    return "", ""
end

for _, entry in ipairs(data) do
    local id = entry.id
    local arch = type(entry.architecture) == "table" and entry.architecture or {}
    local endpoints = type(entry.supported_endpoints) == "table" and entry.supported_endpoints or {}
    local confirmed = contains(endpoints, "/v1/chat/completions")
    if type(id) == "string" and id:match("^[%w_.%+%-/]+$") and #id <= 100 and not known[id] and
       contains(arch.input_modalities, "text") and contains(arch.output_modalities, "text") and
       contains(entry.supported_features, "tools") and (confirmed or #endpoints == 0) then
        local key, values = options(entry.parameters)
        local owner = type(entry.owned_by) == "string" and entry.owned_by or "Poe"
        assert(#owner <= 64 and not owner:find("%c"), "invalid provider")
        local context = math.tointeger(entry.context_length) or 0
        if context < 4096 or context > 10000000 then context = 0 end
        records[#records + 1] = { id, owner, context, confirmed, key, values }
        known[id] = true
    end
end
assert(known["claude-sonnet-5.5"] and #records >= 10, "unexpected or incomplete catalog")

-- List known chat endpoints first and group each section by brand and id.
--@param a table First extracted model.
--@param b table Second extracted model.
--@return boolean True when the first row should come before the second.
table.sort(records, function(a, b)
    if a[4] ~= b[4] then return a[4] end
    if a[2] ~= b[2] then return a[2] < b[2] end
    return a[1] < b[1]
end)

local out = {
    "--[[", "Author: WaterRun", "Date: " .. day, "File: poe.lua",
    "Description: Offline text and tool inventory from https://api.poe.com/v1/models. Recreate with tools/poe_catalog.lua.",
    "]]", "", "-- Model id, publisher, context (0 if unknown), explicit Chat Completions endpoint, reasoning field and values.",
    "return {",
}
for _, record in ipairs(records) do
    out[#out + 1] = ("    { %q, %q, %d, %s, %q, %q },"):format(table.unpack(record))
end
out[#out + 1] = "}"
local output <close> = assert(io.open("src/yaca/providers/poe.lua", "wb"))
assert(output:write(table.concat(out, "\n"), "\n"))
print("Poe tool models", #records)
