local headers = {["User-Agent"] = "Airmedy-Wikimedia/1.0 (https://github.com/misa198/airmedy)"}

local function get_json(url, missing_code)
    local status, body = host.request("GET", url, nil, headers)
    if status == 404 then return nil end
    if status ~= 200 then error("Wikimedia HTTP " .. status) end

    local response = host.json_decode(body)
    if type(response) ~= "table" then error("Invalid Wikimedia response") end
    if response.error then
        local code = response.error.code
        if code == missing_code then return nil end
        error("Wikimedia API: " .. tostring(code))
    end
    return response
end

local function commons_image(file)
    local result = get_json("https://commons.wikimedia.org/w/api.php?action=query&titles="
        .. host.urlencode("File:" .. file)
        .. "&redirects=1&prop=imageinfo&iiprop=url&iiurlwidth=500&format=json&formatversion=2", "missingtitle")
    if not result then return nil end
    local pages = result.query and result.query.pages
    if type(pages) ~= "table" then error("Invalid Commons pages") end
    local page = pages[1]
    local image = page and page.imageinfo and page.imageinfo[1]
    if image and type(image.thumburl) == "string" and image.thumburl ~= ""
        and type(image.descriptionurl) == "string" and image.descriptionurl ~= "" then
        return image
    end
end

local function search(query)
    local qid = query.wikidata_id
    if not qid then return {} end

    local result = get_json("https://www.wikidata.org/w/api.php?action=wbgetclaims&entity="
        .. host.urlencode(qid) .. "&property=P18&format=json", "no-such-entity")
    if not result then return {} end
    if type(result.claims) ~= "table" then error("Invalid Wikidata claims") end

    local tried = {}
    for _, rank in ipairs({"preferred", "normal"}) do
        for _, claim in ipairs(result.claims.P18 or {}) do
            local snak = claim.mainsnak
            local file = snak and snak.datavalue and snak.datavalue.value
            if claim.rank == rank and type(file) == "string" and file:find("%S") and not tried[file] then
                tried[file] = true
                local image = commons_image(file)
                if image then
                    return {{
                        artist_name = query.artist_name,
                        external_id = qid,
                        image_url = image.thumburl,
                        source_url = image.descriptionurl,
                        musicbrainz_artist_id = query.musicbrainz_artist_id,
                        disambiguation = query.disambiguation
                    }}
                end
            end
        end
    end
    return {}
end

return {search = search}
