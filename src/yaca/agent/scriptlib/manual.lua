--[[
Author: WaterRun
Date: 2026-12-26
File: manual.lua
Description: Short reference of the helpers and bundled modules offered to the model's Lua scripts. A script prints an entry with help(name), and a failed script receives the entries it used, so the system prompt need not carry them.
]]

-- One entry per helper table or module, written for the model.
return {
    fs = [=[fs.read(path[, limit]) returns bytes, truncated; fs.write(path, bytes) replaces a file; fs.list(path) returns a list of
entries {name, size, mtime, dir, reparse}, not of strings: for _, e in ipairs(fs.list("conf")) do print(e.name) end;
fs.stat(path) returns one such entry or nil. Paths are relative to the workspace or absolute.]=],
    sqlite = [=[open(path[, "rw"]) is read-only by default; nil or ":memory:" opens a scratch database. db:exec(sql, ...) returns the
number of changes, db:rows(sql, ...) yields tables keyed by column name, db:value(sql, ...) returns the first column,
db:prepare(sql) gives stmt:exec(...) and stmt:rows(...); db:changes(), db:last_insert_rowid(), db:close(). Bind ? values
in order or :name fields of one table. NULL reads as nil.]=],
    regex = [=[PCRE2 syntax on UTF-8 text: find, match, gmatch, gsub (with $1 or ${name}), split, compile, escape; exec returns a table
with named groups. Optional flags string "imsxub" comes last. Positions as in string.find; unset groups are false.]=],
    lpeg = [=[LPeg 1.1: P, S, R, V, C, Ct, Cc, Cs, match and so on.]=],
    re = [=[PEG syntax of LPeg re, not regular expressions: compile, find, gsub, match.]=],
    csv = [=[parse(text[, sep or {sep=, header=true}]) returns rows, keyed by column name with header=true;
format(rows[, sep or {sep=, header=names}]) returns text.]=],
    json = [=[decode(text) returns a value, or nil and a message; encode(value). JSON null is json.null; json.array(t) marks an empty list.]=],
    xml = [=[parse(text) or read(path) returns {name, attrs, children, value}; all(node, name) returns matching descendants.]=],
    yaml = [=[decode(text), decode_all(text), encode(value).]=],
    toml = [=[decode(text).]=],
    ini = [=[parse(text) returns a document; get(document, section, key), set(document, section, key, value), serialize(document).
Comments and order are kept.]=],
    date = [=[parse(text) reads ISO 8601, 2026-12-14 08:30:00, 14/Dec/2026:08:30:00 +0800 or RFC 1123 to UTC epoch seconds; a missing
zone counts as UTC. diff(a, b) in seconds; format(t[, os.date pattern]).]=],
    dump = [=[dump(value[, {depth=, items=}]) returns bounded readable text of nested tables. The module is a function.]=],
    diff = [=[unified(old, new[, {context=, from=, to=}]) returns text; apply(text, patch) returns text, or nil and a message;
parse(patch) splits multi-file patches; lines(old, new).]=],
    glob = [=[find(pattern[, {dirs=, max=}]) with * ? [] {a,b} and ** returns paths; match(path, pattern);
walk(dir[, {depth=}]) yields path, entry. Links are not followed.]=],
    archive = [=[list(path); read(path[, member[, limit]]) for zip, rar, tar, tgz, cab, iso and single .gz files;
zip(out, paths[, {base=, level=}]).]=],
    pe = [=[read(path) of an EXE or DLL returns machine, subsystem, os_version, imports, exports and version strings.]=],
    win = [=[Read-only. reg(key[, name[, "32"]]) returns a value and its type, or {keys, values, types} without a name; processes();
services([drivers]); events(log[, {max=, since=, level=, source=, id=}]); info(); drives().]=],
    http = [=[get(url[, options]) uses yaca's own TLS 1.3 and returns {status, headers, url, body}, or nil and a message; an HTTP error
status is a response, so check r.status. Options: file="x.zip" downloads to a file and returns {file, size, ...}; the
same call continues an interrupted download. headers={}, method, body, timeout (seconds without data, 60), limit (bytes in
memory, 16 MiB), proxy (the Windows setting; "host:port", or false for none). text(r) returns a page as readable text;
links(r) returns a list of {text, url}. Header names in r.headers are lower case.]=],
    net = [=[resolve(host); tcp(host, port[, ms]) returns the elapsed ms, or nil and a message.]=],
    fmt = [=[table(rows[, {header=, align=}]), size(bytes), duration(seconds), number(n), hexdump(bytes).]=],
    url = [=[parse, build, encode, decode, query, form.]=],
    version = [=[compare(a, b) returns -1, 0 or 1; sort(list).]=],
    uuid = [=[uuid() returns a random UUID. The module is a function.]=],
    base64 = [=[encode(bytes), decode(text).]=],
    path = [=[join, dirname, basename, canonical.]=],
    text = [=[decode(bytes, name) and encode(text, name) for UTF-8, UTF-8 BOM, UTF-16 LE, UTF-16 BE, GBK, Big5, ANSI or a code page
such as cp932; decode without a name detects the encoding, with a name it replaces bytes that do not fit; eol(s[, "lf" or "crlf"]). fs.read returns the raw bytes, so decode a file that is not UTF-8 first and encode
it again before fs.write.]=],
    hash = [=[file(path[, alg]) hashes a file of any size, sha256 by default. md5(s), sha1(s), sha256(s), sha512(s) and crc32(s)
hash the string itself, not a file of that name; hmac(alg, key, s).]=],
    zlib = [=[compress, decompress, gzip, gunzip, deflate, inflate; the optional limit bounds the output.]=],
}
