local base = "https://lrclib.net/api/"

local function chosen(c)
    local out = {}
    if type(c) ~= "table" then return out end
    for _, variant in ipairs({{c.syncedLyrics, "LRC"}, {c.plainLyrics, "PLAIN_TEXT"}}) do
        if type(variant[1]) == "string" and variant[1]:match("%S") then
            out[#out + 1] = {
                title = c.trackName or "", artist = c.artistName or "",
                duration_seconds = c.duration or 0, format = variant[2],
                content = host.html_unescape(variant[1])
            }
        end
    end
    return out
end

local function get(path, params)
    local status, body = host.request("GET", base .. path .. "?" .. params)
    if status == 404 then
        return nil
    end
    if status ~= 200 then
        error("lrclib HTTP " .. status)
    end
    return host.json_decode(body)
end

local function query(title, artist)
    return "track_name=" .. host.urlencode(title) .. "&artist_name=" .. host.urlencode(artist)
end

local function search(q)
    local candidates = get("search", query(q.title, q.artist)) or {}
    local out = {}
    for _, c in ipairs(candidates) do
        for _, result in ipairs(chosen(c)) do
            if #out < 50 then out[#out + 1] = result end
        end
    end
    return out
end

local function fetch(track)
    local title, artist = host.clean_title(track.title), host.normalize(track.artist)
    local params = query(title, artist)
    if track.duration_seconds > 0 then
        params = params .. "&duration=" .. track.duration_seconds
    end
    local exact = params
    if track.album ~= "" then
        exact = exact .. "&album_name=" .. host.urlencode(track.album)
    end
    local result = chosen(get("get", exact))
    if #result > 0 then
        return result
    end
    if exact ~= params then
        result = chosen(get("get", params))
        if #result > 0 then
            return result
        end
    end
    local candidates = get("search", query(title, artist)) or {}
    local best, bestScore = nil, -1
    for _, c in ipairs(candidates) do
        local score = host.score(c.trackName or "", c.artistName or "", c.duration or 0, title, artist,
            track.duration_seconds)
        if score > bestScore then
            best, bestScore = c, score
        end
    end
    return chosen(best)
end

return {
    fetch = fetch,
    search = search
}
