--[[
Author: WaterRun
Date: 2026-12-13
File: ink.lua
Description: Paired light and dark RichEdit colors and a small diagnostic line formatter shared by tool previews and Markdown log blocks.
]]

local M = {}

-- Each pair has the foreground or background for white paper first and dark graphite second.
M.body = { 0x161922, 0xF4F4F4 }
M.muted = { 0x586170, 0xB3BCCE }
M.indigo = { 0x172F9A, 0xAEC1FF }
M.red = { 0xB41933, 0xFF99A5 }
M.orange = { 0xA43F00, 0xFFAE70 }
M.yellow = { 0x5A4000, 0xFFE260 }
M.gold = { 0x806000, 0xDCB654 }
M.green = { 0x086A43, 0x64DBA1 }
M.sky = { 0x006392, 0x81D1FF }
M.purple = { 0x7136AC, 0xCEABFF }
M.highlight = { 0xFFEA88, 0x463B11 }
M.code = { 0xF3F5F9, 0x282D3A }
M.panel = { 0xF4F6FB, -1 }
M.path = { 0xE7F4FD, 0x1D3448 }
M.problem = { 0xFFECEF, 0x46232D }
-- Message and quotation rules painted beside the text, never inserted as characters.
M.rail = { 0x1A369D, 0x6F8BF0 }
M.rule = { 0xC9D0DE, 0x4A505E }

local levels = {
    ERROR = M.red, ERR = M.red, FATAL = M.red, FAIL = M.red, FAILED = M.red, CRITICAL = M.red,
    WARN = M.orange, WARNING = M.orange, RETRY = M.orange, SKIPPED = M.orange,
    TODO = M.yellow, PENDING = M.yellow, WAIT = M.yellow, WAITING = M.yellow,
    INFO = M.sky, NOTE = M.sky, DEBUG = M.muted, TRACE = M.muted,
    SUCCESS = M.green, OK = M.green, PASS = M.green, DONE = M.green, COMPLETED = M.green,
    WROTE = M.green, RENAMED = M.green, DELETED = M.green, REPLACED = M.green,
    ["错误"] = M.red, ["失败"] = M.red, ["警告"] = M.orange, ["重试"] = M.orange,
    ["待处理"] = M.yellow, ["等待"] = M.yellow, ["信息"] = M.sky, ["提示"] = M.sky,
    ["完成"] = M.green, ["成功"] = M.green,
}

-- Identify a severity field near the start of a log entry, avoiding arbitrary words in the body.
--@param line string Original output line.
--@param cursor integer First byte after the optional row number and timestamp.
--@return integer|nil First byte of the marker or nil.
--@return integer|nil Last byte of the marker.
--@return table|nil Corresponding color pair.
local function marker(line, cursor)
    local first, last, code = line:find("^%s*%[exit code (%-?%d+)%]", cursor)
    if first then return first, last, code == "0" and M.green or M.red end
    local start = line:match("^%s*%[?%s*()", cursor)
    local token = line:match("^[a-zA-Z]+", start)
    if token then
        local after = line:sub(start + #token, start + #token)
        if after == "" or after:match("[%s:%],%.]") then
            return start, start + #token - 1, levels[token:upper()]
        end
    else
        for _, size in ipairs({ 9, 6 }) do
            local label = line:sub(start, start + size - 1)
            if #label == size and levels[label] then return start, start + size - 1, levels[label] end
        end
    end
end

local keywords = {}
local words = [[
if then else elseif elsif elif end while for do repeat until function local return break continue in not and or
const let var async await class def import from try catch except finally throw throws switch case default select as
true false nil null none undefined public private protected static void int string bool byte char long float double
echo set call param foreach process begin export fi done esac new readonly declare using with delete typeof type
fn pub impl mut mod dyn use crate self match move struct enum trait interface package namespace func go defer range
yield extends extends virtual abstract async lambda assert pass raise return global nonlocal is super this override
val fun suspend data object operator when by extension init protocol guard throws val elif include define ifdef
endif include_once require module print puts println printf main where join left right inner outer group order
having insert into values update create table alter drop distinct limit on union asc desc count sum primary key
cast case null database view index exists returning format out ref record sealed implements instance final
synchronized volatile auto unsigned signed short constexpr nullptr template typename friend inline class sizeof
typedef union goto restrict extern register static_assert macro_rules unsafe binding typealias readonly type
then esac elif export done read test shift source write exit rem defined errorlevel else echo let unset
sub my our foreach say print elsif unless last next require library begin rescue ensure alias end package
dim as shared imports public property event get set loop step next select call nothing me each option explicit
integer real implicit program contains subroutine parameter intent allocate print format end if use module
case of let rec type deriving import qualified class map filter fold print where then and in begin end unit
data type query mutation fragment schema syntax service message optional required repeated rpc returns
resource variable provider output locals terraform backend depends_on for_each dynamic run env workdir
copy entrypoint arg from cmd expose add volume user label shell healthcheck stopsignal maintainer instruction
]]
for word in words:gmatch("[%w_]+") do keywords[word] = true end

-- Aliases are exact tokens only. No input is evaluated to identify a file or a highlighted block.
local groups = {
    { "c", "//", "h cpp c++ cxx cc hpp hh hxx objc objective-c objcpp mm cuda cu zig glsl hlsl glslv metal" },
    { "cs", "//", "c# csharp csx" },
    { "js", "//", "javascript jsx node nodejs mjs cjs ts tsx typescript mts cts jsdoc" },
    { "java", "//", "kotlin kt kts scala sc groovy gradle dart swift sol solidity vala" },
    { "go", "//", "golang" }, { "rust", "//", "rs" },
    { "php", "//", "php8 phtml" }, { "css", "/*", "scss less sass stylus" },
    { "lua", "--", "luau" }, { "py", "#", "python python3 py3 pyw pyi" },
    { "ps1", "#", "pwsh powershell psm1 psd1 powershell7" },
    { "sh", "#", "bash shell zsh ksh fish console bashrc zshrc shellsession" },
    { "bat", "::", "batch cmd dos batchfile" },
    { "ruby", "#", "rb rake gemspec perl pl pm r rscript julia jl nim crystal cr elixir ex exs" },
    { "sql", "--", "mysql sqlite postgresql postgres plsql tsql hql" },
    { "xml", "<!--", "html htm xhtml svg xsl xslt xsd xaml plist pom csproj vbproj vue svelte astro" },
    { "json", "\0", "jsonl ndjson geojson har lock" }, { "jsonc", "//", "json5 json-with-comments" },
    { "yaml", "#", "yml" }, { "toml", "#", "cargo" },
    { "ini", ";", "cfg properties props dotenv env editorconfig gitconfig gitmodules inf reg desktop cnf" },
    { "config", "#", "conf nginx apache httpd ssh_config sshd_config hosts service systemd gitignore dockerignore" },
    { "hcl", "#", "tf tfvars terraform" }, { "proto", "//", "protobuf thrift" },
    { "graphql", "#", "gql" }, { "dockerfile", "#", "docker containerfile" },
    { "make", "#", "makefile mk cmake cmakelists.txt" }, { "diff", "", "patch udiff" },
    { "md", "", "markdown mdx rst adoc asciidoc" },
    { "vb", "'", "vba vbnet vb.net vbs visualbasic bas" }, { "pascal", "//", "delphi pas dpr" },
    { "matlab", "%", "m octave tex latex prolog erlang erl" }, { "fortran", "!", "f f90 f95 f03" },
    { "haskell", "--", "hs elm ada adb ads lean" }, { "ocaml", "(*", "ml mli fs fsx fsharp f#" },
    { "lisp", ";", "scheme scm clojure clj cljs elisp el racket lsp asm assembly s nasm" },
    { "awk", "#", "tcl tk coffee coffeescript gdscript gd raku ps bicep" },
    { "csv", "\0", "tsv" },
}
local aliases, scripts = {}, {}
for _, row in ipairs(groups) do
    scripts[row[1]] = row[2]
    for word in row[3]:gmatch("%S+") do aliases[word] = row[1] end
end

-- Normalize a Markdown language tag or filename, including dotfiles and files without an extension.
--@param name string Original language token, extension or file name.
--@return string Language family used for coloring.
function M.language(name)
    local key = name:lower():gsub("^language%-", ""):gsub("^.*[\\/]", "")
    if key:match("^%.env%.") then return "ini" end
    if key:match("^dockerfile%.") then return "dockerfile" end
    if scripts[key] or aliases[key] then return aliases[key] or key end
    key = key:match("%.([^%.]+)$") or key
    return aliases[key] or key
end

-- Enumerate the supported case-insensitive tags for the built-in syntax reference.
--@param none Reads the fixed family definitions.
--@return table Language name and extension groups in display order.
function M.languages()
    local rows = {}
    for i, group in ipairs(groups) do rows[i] = { group[1], group[3] } end
    return rows
end

-- Scan one bounded source line with state scoped to this fence or editor. Unknown text is never rewritten.
--@param line string One UTF-8 line without the line break.
--@param language string Normalized language id.
--@param add function Receives slices and their non-executable presentation attributes.
--@param state table Terminator for an open comment or multiline literal in this document.
--@return nil No return value.
--@effect Appends token runs and retains only a pending delimiter and its color between lines.
local function script(line, language, add, state)
    local comment = scripts[language]
    local position, plain, count = 1, 1, 0
    while position <= #line and count < 120 do
        local start, stop, color, italic = position, nil, nil, nil
        local c, pair = line:sub(start, start), line:sub(start, start + 1)
        local triple = line:sub(start, start + 2)
        local opening, ending, tint
        if state.ending then opening, ending, tint = "", state.ending, state.tint
        elseif (comment == "//" or language == "css" or language == "sql" or language == "hcl") and pair == "/*" then
            opening, ending, tint = pair, "*/", M.muted
        elseif language == "ps1" and pair == "<#" then opening, ending, tint = pair, "#>", M.muted
        elseif language == "ocaml" and pair == "(*" then opening, ending, tint = pair, "*)", M.muted
        elseif language == "haskell" and pair == "{-" then opening, ending, tint = pair, "-}", M.muted
        elseif language == "py" and (triple == '"""' or triple == "'''") then
            opening, ending, tint = triple, triple, M.green
        elseif language == "lua" and (pair == "--" or c == "[") then
            local pre = pair == "--" and "--" or ""
            local eq = line:match("^%[(=*)%[", start + #pre)
            if eq then opening, ending, tint = pre .. "[" .. eq .. "[", "]" .. eq .. "]", pre == "" and M.green or M.muted end
        end
        if ending then
            local _, last = line:find(ending, start + #opening, true)
            state.ending, state.tint = nil, nil
            if not last then state.ending, state.tint = ending, tint end
            stop, color, italic = last or #line, tint, tint == M.muted
        elseif comment ~= "" and line:sub(start, start + #comment - 1) == comment
            or language == "bat" and triple:lower() == "rem" and line:sub(start + 3, start + 3):match("%s") then
            stop, color, italic = #line, M.muted, true
        elseif c == '"' or c == "'" or c == string.char(96) then
            stop, color = position + 1, M.green
            while stop <= #line and line:sub(stop, stop) ~= c do
                stop = stop + (line:sub(stop, stop) == "\\" and 2 or 1)
            end
            stop = math.min(stop, #line)
            if line:match("^%s*:", stop + 1) then color = M.sky end
        elseif c == "%" and language == "bat" then
            local token = line:match("^%%[%w_]+%%", start)
            if token then stop, color = start + #token - 1, M.sky end
        elseif c == "#" and language == "c" then
            local directive = line:match("^#%s*%w+", start)
            if directive then stop, color = start + #directive - 1, M.purple end
        elseif c:match("[%w_$@]") then
            local word = line:match("^[%w_$@]+", start)
            stop = start + #word - 1
            if language == "css" and line:match("^%s*:", stop + 1) then color = M.sky
            elseif word:match("^%d") then color = M.gold
            elseif keywords[word:lower()] then color = M.purple
            elseif word:match("^[$@]") or line:match("^%s*%(", stop + 1)
                or line:match("^%s*=[^=]", stop + 1) then color = M.sky end
        end
        position = (stop or position) + 1
        if color then
            if start > plain then add(line:sub(plain, start - 1), M.body) end
            add(line:sub(start, stop), color, color == M.purple, nil, italic)
            plain, count = position, count + 1
        end
    end
    add(line:sub(plain) .. "\n", M.body)
end

-- Split one diagnostic line without altering text, order, whitespace or line numbers.
--@param line string UTF-8 line without the newline.
--@param failed boolean Whether the tool reported failure.
--@param code boolean|nil True for a fenced model reply, false for a tool preview.
--@param language string|nil Optional fenced code language.
--@param state table|nil Optional open multiline delimiter state owned by the caller.
--@return table Styled text segments including a final newline.
function M.line(line, failed, code, language, state)
    local out = {}
    -- Add one run using the same font and indentation as its neighbours.
    --@param text string Unmodified byte range.
    --@param color table Day and night foreground pair.
    --@param bold boolean|nil Emphasize the severity label.
    --@param background table|nil Optional day and night emphasis fill.
    --@param italic boolean|nil Distinguish a source comment.
    --@return nil No return value.
    --@effect Appends one segment without allocating empty runs.
    local function add(text, color, bold, background, italic)
        if text == "" then return end
        out[#out + 1] = { text = text, style = { mono = true, scale = code and 96 or 90, indent = code and 12 or 14,
            color = color, bold = bold, italic = italic, back = background or (code and M.code or nil) } }
    end
    if code then language = M.language(language or "") end
    if code and (language == "ini" or language == "toml" or language == "yaml" or language == "config") then
        local key, sep, value = line:match(language == "yaml" and "^(%s*[^:#]+)(:%s*)(.*)$" or "^(%s*[^=]+)(=%s*)(.*)$")
        if line:match("^%s*[;#]") then add(line, M.muted, false, nil, true)
        elseif line:match("^%s*%[.-%]%s*$") then add(line, M.purple, true)
        elseif key then
            add(key, M.sky)
            add(sep, M.muted)
            local token = value:lower()
            add(value, tonumber(token) and M.gold or (token == "true" or token == "false" or token == "null") and M.purple or M.green)
        elseif language == "config" then
            local directive, value = line:match("^(%s*[%w_.%-]+)(.*)$")
            if directive then add(directive, M.sky) add(value, M.green) else add(line, M.body) end
        else add(line, M.body) end
        add("\n", M.body)
        return out
    end
    if code and language == "diff" then
        local ch = line:sub(1, 1)
        add(line .. "\n", ch == "+" and M.green or ch == "-" and M.red or ch == "@" and M.purple or M.body)
        return out
    end
    if code and language == "xml" then
        local start = 1
        while start <= #line and #out < 100 do
            local a, b = line:find("<[^<>]*>", start)
            if not a then break end
            add(line:sub(start, a - 1), M.body)
            add(line:sub(a, b), line:sub(a, a + 3) == "<!--" and M.muted or M.sky)
            start = b + 1
        end
        add(line:sub(start) .. "\n", M.body)
        return out
    end
    if code and language == "md" then
        local heading = line:match("^%s*#+%s")
        local bullet = line:match("^%s*[*>%-+]%s")
        add(line .. "\n", heading and M.indigo or bullet and M.sky or M.body, heading ~= nil)
        return out
    end
    if code and scripts[language] then
        script(line, language, add, state or {})
        return out
    end
    local cursor = 1
    local number = not code and line:match("^%s*%d+[%s]+()")
    if number then
        add(line:sub(1, number - 1), M.muted)
        cursor = number
    end
    local stamp = line:match("^%s*%[?%d%d%d%d%-%d%d%-%d%d[ T]%d%d:%d%d:%d%d[%.%d]*%]?()", cursor)
        or line:match("^%s*%[?%d%d:%d%d:%d%d[%.%d]*%]?()", cursor)
    if stamp then
        add(line:sub(cursor, stamp - 1), M.gold)
        cursor = stamp
    end
    local first, last, color = marker(line, cursor)
    local base = failed and M.red or M.body
    if color then
        add(line:sub(cursor, first - 1), M.muted)
        local back = color == M.yellow and M.highlight or color == M.red and M.problem or nil
        add(line:sub(first, last), color, true, back)
        cursor = last + 1
    elseif line:match("^%[end of file") then
        base = M.muted
    end
    add(line:sub(cursor) .. "\n", base)
    return out
end

return M
