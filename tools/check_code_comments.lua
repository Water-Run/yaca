--[[
Author: WaterRun
Date: 2026-12-21
File: check_code_comments.lua
Description: Audit every maintained C and Lua declaration using the pinned Tree-sitter grammars. Verify headers, parameter order, fields, explicit returns and one-to-one comment ownership.
]]

local files, total, failures = 0, 0, 0
local inventory, summary
for i, option in ipairs(arg) do
    if option == "--summary-only" then summary = true end
    if option == "--inventory" then inventory = assert(io.open(assert(arg[i + 1]), "wb")) end
end
local file, source, comments, used
local resources = { manifest = true, svg = true, rc = true }
local functions = { function_definition = true, function_declaration = true, preproc_function_def = true }
local types = { struct_specifier = "struct", enum_specifier = "enum", union_specifier = "struct" }
local scopes = { chunk = true, translation_unit = true, block = true, compound_statement = true,
    function_declaration = true, function_definition = true, table_constructor = true, field_declaration_list = true }

-- Register a precise diagnostic and keep auditing the remaining declarations.
--@param line integer One-based source line.
--@param reason string Explanation of the missing contract.
--@return nil No return value.
--@effect Increments the failure count and emits a source location.
local function issue(line, reason)
    failures = failures + 1
    if not summary then io.stderr:write(file, ":", line, ": ", reason, "\n") end
end

-- Recover exact UTF-8 bytes for a syntax span.
--@param node table|nil Named syntax node.
--@return string Original text, or empty when absent.
local function text(node)
    return node and source:sub(node.start, node.last) or ""
end

-- Find the first direct child attached to a grammar field.
--@param node table|nil Syntax parent.
--@param key string Grammar field.
--@return table|nil Matching node.
local function field(node, key)
    for _, child in ipairs(node or {}) do if child.field == key then return child end end
end

-- Follow nested pointer, array and parenthesized C declarators to their name.
--@param node table|nil Nested declaration.
--@return string Identifier or empty text for an anonymous function.
local function name(node)
    if not node then return "" end
    if node.kind:find("identifier", 1, true) then return text(node) end
    return name(field(node, "declarator") or node[1])
end

-- Find all declared parameters, including Lua receiver and both languages' varargs.
--@param node table Function, callback or prototype.
--@param lua boolean True for a Lua source.
--@return table Parameters in source order.
--@return string Readable declaration label.
local function signature(node, lua)
    local values = {}
    local decl = node
    if not lua and node.kind == "function_definition" then
        while decl and decl.kind ~= "function_declarator" do decl = field(decl, "declarator") end
    end
    local label = lua and text(field(node, "name")) or name(field(decl, "declarator") or field(decl, "name"))
    if lua and label:find(":", 1, true) then values[1] = "self" end
    for _, param in ipairs(field(decl, "parameters") or {}) do
        if param.kind ~= "comment" and text(param) ~= "void" then
            local id = text(param)
            if param.kind == "variadic_parameter" or param.kind == "vararg_expression" then id = "..."
            elseif not lua and param.kind ~= "identifier" then id = name(field(param, "declarator")) end
            values[#values + 1] = id
        end
    end
    if #values == 0 then values[1] = "none" end
    return values, label ~= "" and label or "(anonymous)"
end

-- Count Lua return expressions without entering any nested function.
--@param node table Current function or a descendant.
--@return integer Largest number of explicit returned expressions in this function.
local function returns(node)
    local maximum = 0
    for _, child in ipairs(node) do
        if node.kind == "return_statement" and child.kind == "expression_list" then
            local count = 0
            for _, entry in ipairs(child) do if entry.kind ~= "comment" then count = count + 1 end end
            maximum = math.max(maximum, count)
        elseif not functions[child.kind] then maximum = math.max(maximum, returns(child)) end
    end
    return maximum
end

-- Find the immediately preceding comment block, walking up to the same-line statement.
--@param node table Node requiring documentation.
--@return string Combined adjacent comment text.
--@effect Verifies that another declaration has not already claimed this exact block.
local function documentation(node)
    local anchor = node
    while anchor.parent and not scopes[anchor.parent.kind] and anchor.parent.line == anchor.line do
        anchor = anchor.parent
    end
    local offset, block = anchor.start, {}
    for i = #comments, 1, -1 do
        local comment = comments[i]
        if comment.last < offset then
            if source:sub(comment.last + 1, offset - 1):find("%S") then break end
            table.insert(block, 1, text(comment))
            offset = comment.start
        end
    end
    if used[offset] then issue(node.line, "comment already assigned to line " .. used[offset]) end
    used[offset] = node.line
    return table.concat(block, "\n")
end

-- Classify C definitions, prototypes, callbacks, structured types and Lua metatable bindings.
--@param node table Current syntax node.
--@param lua boolean True for Lua.
--@return string|nil Contract category or nil for ordinary statements.
local function category(node, lua)
    if functions[node.kind] then return "function" end
    if types[node.kind] and field(node, "body") then return types[node.kind] end
    if node.kind == "function_declarator" then
        local parent = node.parent
        while parent and parent.kind ~= "function_definition" and parent.kind ~= "declaration"
            and parent.kind ~= "field_declaration" and parent.kind ~= "type_definition" do parent = parent.parent end
        if parent and parent.kind ~= "function_definition" then return "callback" end
    elseif node.kind == "function_call" or node.kind == "call_expression" then
        local call = text(field(node, lua and "name" or "function"))
        if call == "setmetatable" or call == "debug.setmetatable" or call == "luaL_newmetatable"
            or call == "luaL_setmetatable" or call == "lua_setmetatable" then return "metatable" end
    elseif node.kind == "table_constructor" then
        if node.parent and node.parent.kind == "arguments" and category(node.parent.parent, true) == "metatable" then return end
        for _, entry in ipairs(node) do
            if text(field(entry, "name")):match("^__%a+") then return "metatable" end
        end
    end
end

-- List explicit fields on all C declarators or the right-hand table of setmetatable.
--@param node table Structured type definition or metatable.
--@param lua boolean True for Lua.
--@return table Expected documented field names.
local function members(node, lua)
    local result, body = {}, field(node, "body")
    if lua then
        local arguments = field(node, "arguments")
        body = arguments and arguments[#arguments] or node
    end
    for _, item in ipairs(body or {}) do
        if item.kind == "field" or item.kind == "enumerator" then
            local id = text(field(item, "name"))
            if id ~= "" then result[#result + 1] = id end
        elseif item.kind == "field_declaration" then
            for _, member in ipairs(item) do
                if member.field == "declarator" then result[#result + 1] = name(member) end
            end
        end
    end
    return result
end

-- Audit one declaration against its adjacent documentation.
--@param node table Syntax node.
--@param kind string Classified contract.
--@param lua boolean Source language flag.
--@return nil No return value.
--@effect Records the declaration and emits signature, field and contract diagnostics.
local function audit(node, kind, lua)
    local doc = documentation(node)
    local label = text(field(node, "name"))
    local params = {}
    total = total + 1
    if kind == "function" or kind == "callback" then
        params, label = signature(node, lua)
        local markers, actual, purpose = 0, {}, false
        for line in doc:gmatch("[^\n]+") do
            local key, tail = line:match("@param%s+(%S+)%s*(.*)")
            if key then
                actual[#actual + 1] = key
                if not tail:match(key == "none" and "%S" or "%S+%s+%S") then issue(node.line, "incomplete @param " .. key) end
            elseif line:find("@return", 1, true) then
                markers = markers + 1
                if not line:match("@return%s+%S+%s+%S") then issue(node.line, "incomplete @return") end
            elseif not line:find("@", 1, true) and line:find("[%a\128-\255]") then purpose = true end
        end
        if not purpose then issue(node.line, "missing purpose for " .. label) end
        if table.concat(params, ",") ~= table.concat(actual, ",") then
            issue(node.line, label .. " expected @param " .. table.concat(params, ",") .. " got " .. table.concat(actual, ","))
        end
        local required = lua and math.max(1, returns(node)) or 1
        if markers < required then issue(node.line, label .. " needs " .. required .. " @return tags") end
    else
        if not doc:match("@" .. kind .. "%s+%S+%s+%S") then issue(node.line, "missing @" .. kind) end
        local counts = {}
        for line in doc:gmatch("[^\n]+") do
            local id = line:match("@field%s+(%S+)")
            if id then
                counts[id] = (counts[id] or 0) + 1
                if not line:match("@field%s+%S+%s+%S+%s+%S") then issue(node.line, "incomplete @field " .. id) end
            end
        end
        for _, id in ipairs(members(node, lua)) do
            if counts[id] ~= 1 then issue(node.line, "expected one @field " .. id) end
        end
    end
    if inventory then inventory:write(file, "\t", node.line, "\t", kind, "\t", label, "\t", table.concat(params, ","), "\n") end
end

-- Visit nested declarations in parser order, including anonymous callbacks.
--@param node table Syntax node.
--@param lua boolean Language flag.
--@return nil No return value.
--@effect Links syntax parents, maintains comment order and reports parse errors.
local function visit(node, lua)
    if node.invalid then issue(node.line, "syntax error " .. text(node):sub(1, 60)) end
    if node.kind == "comment" then comments[#comments + 1] = node return end
    local kind = category(node, lua)
    if kind then audit(node, kind, lua) end
    for _, child in ipairs(node) do
        child.parent = node
        visit(child, lua)
    end
end

-- Blank ABI attributes and preprocessor condition markers without changing byte positions.
--@param word string Single compiler spelling or directive.
--@return string Equal-length blank space.
local function blank(word) return string.rep(" ", #word) end

-- Check fixed metadata and project the syntax of a single tracked source.
--@param path string Git-relative path.
--@param extension string Source language or resource suffix.
--@return nil No return value.
--@effect Reads source, verifies the upstream mark separately, and reports all contract failures.
--@error Raises on input failures.
local function check(path, extension)
    file, comments, used = path, {}, {}
    local input <close> = assert(io.open(path, "rb"))
    source = input:read("a"):gsub("\r\n", "\n")
    files = files + 1
    if path == "third_party/brands/github.svg" then
        local pipe <close> = assert(io.popen('certutil -hashfile "third_party\\brands\\github.svg" SHA256'))
        if not pipe:read("a"):lower():find("6a9577cd4f7fa6b75bde1025af85b944e9dd1388373b55ccba6e9f80ac2eae60", 1, true) then
            issue(1, "unverified GitHub SVG")
        end
        return
    end
    local header = source:match("^%-%-%[%[(.-)%]%]") or source:match("^/%*(.-)%*/")
        or source:gsub("^<%?xml.-%?>%s*", ""):match("^<!%-%-(.-)%-%->")
    local date, filename, description = (header or ""):match("^%s*Author: WaterRun\nDate: (%d%d%d%d%-%d%d%-%d%d)\nFile: ([^\n]+)\nDescription: ([^\n]+)")
    if not date or filename ~= path:match("[^/]+$") or not description:find("%S") then issue(1, "invalid fixed header")
    else
        local y, m, d = date:match("^(%d+)%-(%d+)%-(%d+)$")
        local ok, stamp = pcall(os.time, { year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 12 })
        if not ok or not stamp or os.date("%Y-%m-%d", stamp) ~= date or date > os.date("%Y-%m-%d") then
            issue(1, "invalid or future date")
        end
    end
    if resources[extension] then return end
    local code = source
    if extension ~= "lua" then
        for _, word in ipairs({ "WINAPI", "CALLBACK", "LUA_API", "LUALIB_API", "LUAMOD_API", "NTAPI", "__cdecl", "__stdcall" }) do
            code = code:gsub("%f[%w_]" .. word .. "%f[^%w_]", blank)
        end
        for _, directive in ipairs({ "if", "elif", "else", "endif" }) do
            code = code:gsub("#[ \t]*" .. directive .. "[^\n]*", blank)
        end
    end
    local root, malformed = parse_source(extension, code)
    if malformed then issue(1, "syntax tree contains errors") end
    visit(root, extension == "lua")
end

-- Git reports an unstaged deletion as both a cached path and a removed path.
-- Audit the working tree, including new files, without suppressing any read errors.
local paths = assert(io.popen("git ls-files -t --cached --deleted --others --exclude-standard -z", "r"))
local tracked = paths:read("a")
assert(paths:close())
local deleted = {}
for record in tracked:gmatch("[^%z]+") do
    if record:sub(1, 2) == "R " then deleted[record:sub(3)] = true end
end
for record in tracked:gmatch("[^%z]+") do
    local path = assert(record:match("^. (.+)$"), "invalid git ls-files record")
    local suffix = path:match("%.([%w]+)$")
    if not deleted[path] and (suffix == "lua" or suffix == "c" or suffix == "h" or resources[suffix]) then
        check(path, suffix)
    end
end
if inventory then inventory:close() end
print(("comment coverage: files=%d declarations=%d violations=%d %s"):format(files, total, failures,
    failures == 0 and "PASS" or "FAIL"))
return failures == 0 and 0 or 1
