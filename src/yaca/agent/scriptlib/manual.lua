--[[
Author: WaterRun
Date: 2027-01-01
File: manual.lua
Description: Short reference of the helpers and bundled modules offered to the model's Lua scripts. A script prints an entry with help(name), and a failed script receives the entries it used, so the system prompt need not carry them.
]]

-- One entry per helper table or module, written for the model.
return {
    fs = [=[fs.read(path[, limit]) returns bytes, and true as well when the limit cut them off; fs.write(path, bytes) replaces a file and creates
missing folders; fs.replace(path, {{old, new}, ...}) changes exact texts that occur once each, all of them or none, keeps the
encoding and line ends, and returns the count, or nil and what did not match; fs.list(path) returns a list of entries {name, path, size, mtime, dir, reparse, readonly}, not of strings:
for _, e in ipairs(fs.list("conf")) do print(e.name, #fs.read(e.path)) end; fs.stat(path) returns one such entry or nil.
fs.usage(path) adds up everything below each entry of a folder and returns the entries largest first, each with size, files
(their number) and unreadable (folders without access); the list has the same three fields for the whole folder, and gaps, a
remark when folders could not be read, large files have several names or a drive has much more in use than was found.
fs.links(path) returns the number of names of a file and an id that all of them share. With more than one, deleting a name frees
nothing until the last one is gone.
Paths are relative to the workspace or absolute.]=],
    sqlite = [=[open(path[, "rw"]) is read-only by default; nil or ":memory:" opens a scratch database. db:exec(sql, ...) returns the
number of changes, db:rows(sql, ...) yields tables keyed by column name, db:value(sql, ...) returns the first column,
db:prepare(sql) gives stmt:exec(...) and stmt:rows(...); db:changes(), db:last_insert_rowid(), db:close(). Bind ? values
in order or :name fields of one table. NULL reads as nil.]=],
    regex = [=[PCRE2 syntax on UTF-8 text: find, match, gmatch, gsub (with $1 or ${name}), split, compile, escape; exec returns a table
with named groups. Optional flags string "imsxub" comes last. Positions as in string.find; unset groups are false.]=],
    lpeg = [=[LPeg 1.1: P, S, R, V, C, Ct, Cc, Cs, match and so on.]=],
    re = [=[PEG syntax of LPeg re, not regular expressions: compile, find, gsub, match.]=],
    csv = [=[parse(text[, sep or {sep=, header=true}]) returns rows, with header=true (or a list of names) keyed by column name,
followed by the names in order; format(rows[, sep or {sep=, header=names}]) returns text.]=],
    json = [=[decode(text) returns a value, or nil and a message; encode(value). JSON null is json.null; json.array(t) marks an empty list. A table with gaps or with names beside its numbers becomes an object.]=],
    xml = [=[parse(text) or read(path) returns {name, attrs, children, value}; all(node, name) returns matching descendants.]=],
    yaml = [=[decode(text), decode_all(text), encode(value).]=],
    toml = [=[decode(text).]=],
    ini = [=[parse(text) returns a document; get(document, section, key), set(document, section, key, value), serialize(document).
Comments and order are kept.]=],
    date = [=[parse(text) reads ISO 8601, 2026-12-14 08:30:00, 14/Dec/2026:08:30:00 +0800 or RFC 1123 to UTC epoch seconds; a missing
zone counts as UTC. now() in epoch seconds; diff(a, b) in seconds; format(t[, os.date pattern]) in UTC.]=],
    dump = [=[dump(value[, {depth=, items=}]) returns bounded readable text of nested tables. The module is a function.]=],
    diff = [=[unified(old, new[, {context=, from=, to=}]) returns text; apply(text, patch) returns text, or nil and a message;
parse(patch) splits multi-file patches; lines(old, new).]=],
    glob = [=[find(pattern[, {dirs=, max=}]) with * ? [] {a,b} and ** returns paths; match(path, pattern);
walk(dir[, {depth=}]) yields path, entry. Links are not followed.]=],
    archive = [=[For zip, rar, tar, tgz, cab, iso and single .gz files: list(path) returns a list of {name, type, size, mtime};
read(path[, member[, limit]]) returns the bytes of a member, with a limit the first ones only; zip(out, paths[, {base=, level=}]).]=],
    pe = [=[read(path) of an EXE or DLL returns {machine, bits, dll, subsystem, os_version, timestamp, signed, imports, exports,
version}, where imports is a list of {dll, functions, delay}, exports a list of names, and version holds FileVersion,
ProductName, CompanyName and so on.]=],
    win = [=[Read-only, sizes in bytes, times in epoch seconds. processes() returns a list of {pid, ppid, name, threads, priority}
with path, memory, private, cpu (seconds) and start where this account may look. windows([pid]) lists the open windows from front
to back as {title, class, pid, x, y, width, height, minimized, enabled, foreground, texts}: texts holds what the controls of a message box say,
buttons included, and with a pid those of every window of that process. services([drivers]) returns a list of
{name, display, kind, state, start, pid, path, account, depends}: state is "running", "stopped" and so on, start is "auto", "demand",
"disabled", "boot" or "system", depends lists the names of services that it needs. events(log[, {max=50, since=, before=,
level="error,warning", source=, id=}]) returns the newest first as {time, date, level, type, source, id, message, strings, category, computer,
record}: date is the local time as text, log is "System", "Application", any other log of the event viewer or the path of a saved .evtx file, since and before take
epoch seconds or "2026-12-14 08:30" in local time, id takes a number or a list, level (type is the same) is "critical", "error",
"warning" or "information", and asking for error includes critical. startup([true]) lists what starts with Windows or at sign-in as {kind, name,
command, path, maker, about, enabled, memory, where}: kind is "run" (registry), "folder", "logon", "app" (from the store), "service" (with
display, state, delayed, and runs for a program behind a wrapper) or "task", enabled is false for an entry switched off in the task manager, missing
is true if the program is gone. Automatic services and tasks of Windows itself are left out and counted in the field windows of the
list; true includes them. reg(key[, name[, "32"]]) returns a value and its type;
without a name it returns {keys, values, types}, where keys is a list and the other two are tables by value name.
drives() returns a list of {root, kind, label, fs, serial, total, free}. info() returns {major, minor, build, service_pack,
server, wow64, computer, user, ui_language, acp, oemcp, cpus, memory_mb, uptime, uptime_complete, windows, system, temp, memory}, where memory
is {total, available, load, commit_total, commit_available}. battery() returns {ac, percent, batteries = {{state, percent, rate_mw,
voltage_mv, remaining_mwh, full_mwh, designed_mwh, cycles, name, maker, chemistry}}}, where ac tells whether a power supply is connected and
rate_mw is negative while discharging.]=],
    http = [=[get(url[, options]) uses yaca's own TLS 1.3 and returns {status, headers, url, body}, or nil and a message; an HTTP error
status is a response, so check r.status. get_all(urls[, options]) requests a list of pages at the same time and returns a list in the
same order, {url, error} for one that failed: use it to try several sites or to read several pages. A site that does not
accept a connection is given up after 10 s. Options: file="x.zip" (get only) downloads to a file and returns {file, size, ...};
the same call continues an interrupted download. headers={}, method, body, timeout (seconds without data, 20, for a file 60),
 limit (reads only that many bytes of a page and sets r.truncated; without it a page may have 16 MiB), proxy (by default the shared proxy set in Settings > Network; "host:port" for another proxy, or false for none). text(r) returns a page as
readable text; links(r) returns a list of {text, url}. Header names in r.headers are lower case.]=],
    net = [=[resolve(host) returns a list of addresses; tcp(host, port[, ms]) returns the elapsed ms and the address that answered. Both
return nil and a message on failure.]=],
    fmt = [=[table(rows[, {header=, align=}]) returns text, header chooses and orders the fields of records; size(bytes),
duration(seconds), number(n), hexdump(bytes).]=],
    url = [=[parse(text) returns {scheme, user, password, host, port, path, query, fragment} and build(parts) joins them; query(text)
returns a table of the decoded fields, form(fields) the text; encode(text) and decode(text) work on one part.]=],
    version = [=[compare(a, b) returns -1, 0 or 1; sort(list).]=],
    uuid = [=[uuid() returns a random UUID. The module is a function.]=],
    base64 = [=[encode(bytes), decode(text).]=],
    path = [=[join, dirname, basename, canonical.]=],
    text = [=[decode(bytes[, name]) and encode(text, name) for UTF-8, UTF-8 BOM, UTF-16 LE, UTF-16 BE, GBK, Big5, ANSI or a code
page such as cp932; decode without a name detects the encoding, which detect(bytes) returns, and with a name it replaces
bytes that do not fit; encode returns nil and a message if the encoding lacks a character; eol(s[, "lf" or "crlf"]).
fs.read returns the raw bytes, so decode a file that is not UTF-8 first and encode it again before fs.write.]=],
    hash = [=[file(path[, alg]) hashes a file of any size, sha256 by default. md5(s), sha1(s), sha256(s), sha512(s) and crc32(s)
hash the string itself, not a file of that name; hmac(alg, key, s).]=],
    zlib = [=[compress, decompress, gzip, gunzip, deflate, inflate; the optional limit bounds the output.]=],
}
