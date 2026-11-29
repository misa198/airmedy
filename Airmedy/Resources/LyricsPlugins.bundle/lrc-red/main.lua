local base = "https://lrc.red"
local client_id = "Airmedy (https://github.com/misa198/airmedy; airmedy@proton.me; installation=" .. host.installation_id .. ")"

local function get(url)
    if type(url) ~= "string" or not url:match("^https://lrc%.red/") then
        error("lrc.red invalid file URL")
    end
    local status, body = host.request("GET", url, nil, {["X-Client-ID"] = client_id})
    if status == 404 then return nil end
    if status ~= 200 then error("lrc.red HTTP " .. status) end
    return body
end

local function json(url)
    local body = get(url)
    if not body then return nil end
    local value = host.json_decode(body)
    if type(value) ~= "table" then error("lrc.red invalid JSON object: " .. url) end
    return value
end

local specials = {["<!--"] = "-->", ["<![CDATA["] = "]]>", ["<?"] = "?>"}

local function markup_end(content, first)
    for opener, closer in pairs(specials) do
        if content:sub(first, first + #opener - 1) == opener then
            local _, last = content:find(closer, first + #opener, true)
            return last
        end
    end

    local cursor = first + 1
    while true do
        local delimiter = content:find("[>'\"]", cursor)
        if not delimiter then return nil end
        local char = content:sub(delimiter, delimiter)
        if char == ">" then return delimiter end
        local quote_end = content:find(char, delimiter + 1, true)
        if not quote_end then return nil end
        cursor = quote_end + 1
    end
end

local function xml_tags(content)
    local cursor = 1
    return function()
        local start = content:find("<", cursor, true)
        if not start then return end
        local stop = markup_end(content, start)
        if not stop then error("lrc.red incomplete TTML markup") end
        cursor = stop + 1
        local closing, name, attrs = content:match("^<(/?)([%w_:.-]+)()", start)
        return start, stop, name and name:match("[^:]+$"), closing == "/", attrs
    end
end

local function attributes(content, first, last)
    return content:sub(first, last - 1):gmatch("()([%w_:.-]+)%s*=%s*(['\"])()(.-)%3")
end

local function add_line_keys(content)
    local used = {}
    -- Reserve keys and sidecar references already present in the source.
    for number in content:gmatch("lrc%-red%-line%-(%d+)") do used[number] = true end
    local parts, first, number = {}, 1, 0
    local in_body = false
    for _, stop, name, closing, attrs in xml_tags(content) do
        if name == "body" then
            in_body = not closing
        elseif in_body and name == "p" and not closing then
            local key, empty_at
            for attribute_start, attribute, _, value_start, value in attributes(content, attrs, stop) do
                if attribute == "lrc:key" or attribute == "itunes:key" then
                    if attribute == "lrc:key" then
                        local at = attrs + attribute_start - 1
                        parts[#parts + 1] = content:sub(first, at - 1)
                        parts[#parts + 1] = "itunes:key"
                        first = at + #attribute
                    end
                    key, empty_at = value, attrs + value_start - 1
                    break
                end
            end
            if not key or key == "" then
                repeat number = number + 1 until not used[tostring(number)]
                local id = "lrc-red-line-" .. number
                local at = empty_at or attrs
                parts[#parts + 1] = content:sub(first, at - 1)
                parts[#parts + 1] = empty_at and id or (' itunes:key="' .. id .. '"')
                first = at
            end
        end
    end
    parts[#parts + 1] = content:sub(first)
    return table.concat(parts)
end

local function to_apple_ttml(content)
    content = content:gsub("http://lrc%.red/lyric%-ttml%-internal", "http://music.apple.com/lyric-ttml-internal")
    content = content:gsub("xmlns:lrc=", "xmlns:itunes=")
    content = content:gsub("<sourceMetadata", "<iTunesMetadata")
    content = content:gsub("</sourceMetadata>", "</iTunesMetadata>")
    content = content:gsub(" lrc:songPart=", " itunes:songPart=")
    content = content:gsub(" lrc:timing=", " itunes:timing=")
    return add_line_keys(content)
end

local function body_text(content, tags)
    local lines, parts, cursor = {}, nil, 1
    local in_body, section_break = false, false
    for start, stop, name, closing in tags do
        if parts then
            parts[#parts + 1] = host.html_unescape(content:sub(cursor, start - 1))
            if name == "p" and closing then
                local line = table.concat(parts):match("^%s*(.-)%s*$")
                if line ~= "" then
                    if section_break and #lines > 0 then lines[#lines + 1] = "" end
                    lines[#lines + 1] = line
                    section_break = false
                end
                parts = nil
            elseif name == "br" and not closing then
                parts[#parts + 1] = "\n"
            elseif content:sub(start, start + 8) == "<![CDATA[" then
                parts[#parts + 1] = content:sub(start + 9, stop - 3)
            end
        elseif name == "body" then
            if closing then return table.concat(lines, "\n") end
            in_body = true
        elseif in_body and name == "p" and not closing and content:sub(stop - 1, stop - 1) ~= "/" then
            parts = {}
        elseif in_body and name == "div" and closing then
            section_break = true
        end
        cursor = stop + 1
    end
    error("lrc.red incomplete untimed TTML body")
end

local function convert_ttml(content)
    local tags = xml_tags(content)
    for _, stop, name, closing, attrs in tags do
        if name == "tt" and not closing then
            for _, attribute, _, _, value in attributes(content, attrs, stop) do
                if attribute == "lrc:timing" and value == "None" then
                    return body_text(content, tags), "PLAIN_TEXT"
                end
            end
            break
        end
    end
    return to_apple_ttml(content), "TTML"
end

local function lrc_format(content)
    -- Match the timestamp forms accepted by the native LRC parser.
    for minutes, seconds, fraction in content:gmatch("[%[<](%d+):(%d+)([^%]>]*)[%]>]") do
        if #minutes <= 3 and #seconds <= 2 and
            (fraction == "" or (#fraction <= 7 and fraction:match("^[.:]%d+$"))) then
            return "LRC"
        end
    end
    return "PLAIN_TEXT"
end

local function track(isrc)
    isrc = isrc:upper()
    if not isrc:match("^%u%u%w%w%w%d%d%d%d%d%d%d$") then error("lrc.red invalid ISRC") end
    local song = json(base .. "/s/" .. isrc .. ".json")
    local out = {}
    if not song then return out end
    if song.files ~= nil and type(song.files) ~= "table" then error("lrc.red invalid files") end
    for _, variant in ipairs({{"lrc", "LRC"}, {"ttml", "TTML"}}) do
        local url = (song.files or {})[variant[1]]
        if url then
            local content = get(url)
            local format = variant[2]
            if format == "LRC" and content then format = lrc_format(content) end
            if format == "TTML" and content and content:match("%S") then content, format = convert_ttml(content) end
            if content and content:match("%S") then
                out[#out + 1] = {
                    id = isrc, title = song.title or "", artist = song.artist or "",
                    duration_seconds = song.duration or 0, format = format, content = content, credit = "[lrc.red](https://lrc.red)"
                }
            end
        end
    end
    return out
end

local function candidates(q)
    local text = (q.title .. " " .. q.artist):match("^%s*(.-)%s*$")
    if text == "" then return {} end
    local found = json(base .. "/search.json?q=" .. host.urlencode(text))
    if not found then return {} end
    if type(found.hits) ~= "table" then error("lrc.red invalid search hits") end
    return found.hits
end

local function fetch(q)
    if q.isrc ~= "" then return track(q.isrc) end
    local best, best_score = nil, -1
    for _, hit in ipairs(candidates(q)) do
        local score = host.score(hit.title or "", hit.artist or "", hit.duration or 0,
            host.clean_title(q.title), host.normalize(q.artist), q.duration_seconds)
        if score > best_score then best, best_score = hit, score end
    end
    if not best then return {} end
    return track(best.isrc)
end

local function search(q)
    if q.isrc ~= "" then return track(q.isrc) end
    local out = {}
    -- shortcut: first three hits only, add lazy retrieval if the host gains candidate selection.
    for index, hit in ipairs(candidates(q)) do
        if index > 3 then break end
        for _, result in ipairs(track(hit.isrc)) do out[#out + 1] = result end
    end
    return out
end

return {fetch = fetch, search = search}
