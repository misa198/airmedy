#include "NativeLua.h"

#include <limits.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "lua/lauxlib.h"
#include "lua/lua.h"
#include "lua/lualib.h"

// Desktop parity: gopher-lua drops JSON values nested deeper than this to nil.
#define AM_JSON_MAX_DEPTH 16
#define AM_JSON_MAX_NESTING 512
#define AM_MAX_HEADERS 8
#define AM_HOOK_INSTRUCTIONS 1000

typedef enum { AM_PHASE_NONE, AM_PHASE_LOAD, AM_PHASE_CALL } am_phase;

struct am_lua {
    lua_State *L;
    am_lua_host host;
    size_t used;
    size_t limit;
    bool validation;
    bool artist;
    bool interrupted;
    bool has_result;
    am_phase phase;
    const char *method;
};

static am_lua *am_state(lua_State *L) { return *(am_lua **)lua_getextraspace(L); }

// Limits plugin memory; the allocator returning NULL makes Lua raise a memory error.
static void *am_alloc(void *ud, void *ptr, size_t osize, size_t nsize) {
    am_lua *s = ud;
    if (ptr == NULL) osize = 0;
    if (nsize == 0) {
        free(ptr);
        s->used -= osize;
        return NULL;
    }
    if (nsize > osize && nsize - osize > s->limit - s->used) return NULL;
    void *resized = realloc(ptr, nsize);
    if (resized == NULL) return NULL;
    s->used = s->used - osize + nsize;
    return resized;
}

static void am_hook(lua_State *L, lua_Debug *ar) {
    (void)ar;
    am_lua *s = am_state(L);
    if (s->host.should_stop != NULL && s->host.should_stop(s->host.context)) {
        s->interrupted = true;
        // A protected script call may catch this error. Stop again at its next instruction.
        lua_sethook(L, am_hook, LUA_MASKCOUNT, 1);
        luaL_error(L, "plugin interrupted");
    }
}

// Copies callback-owned bytes into a Lua string without leaking them if allocation fails.
static int am_push_owned_protected(lua_State *L) {
    am_lua_owned *owned = lua_touserdata(L, 1);
    lua_pushlstring(L, owned->data != NULL ? owned->data : "", owned->data != NULL ? owned->length : 0);
    return 1;
}

static void am_push_owned(lua_State *L, am_lua_owned *owned) {
    lua_pushcfunction(L, am_push_owned_protected);
    lua_pushlightuserdata(L, owned);
    int status = lua_pcall(L, 1, 1, 0);
    free(owned->data);
    owned->data = NULL;
    if (status != LUA_OK) lua_error(L);
}

static int am_raise_owned(lua_State *L, am_lua_owned *owned) {
    am_push_owned(L, owned);
    return lua_error(L);
}

static int am_noop(lua_State *L) {
    (void)L;
    return 0;
}

static int am_call_base(lua_State *L) {
    int arguments = lua_gettop(L);
    lua_pushvalue(L, lua_upvalueindex(1));
    lua_insert(L, 1);
    lua_call(L, arguments, LUA_MULTRET);
    return lua_gettop(L);
}

static int am_setmetatable(lua_State *L) {
    if (lua_istable(L, 2)) {
        // Lua disables instruction hooks while running garbage-collection finalizers.
        lua_pushliteral(L, "__gc");
        if (lua_rawget(L, 2) != LUA_TNIL) return luaL_error(L, "plugin finalizers are unavailable");
        lua_pop(L, 1);
    }
    return am_call_base(L);
}

static int am_xpcall_handler(lua_State *L) {
    // A Lua error handler runs before the hook's protected frame has unwound.
    if (am_state(L)->interrupted) return 1;
    lua_pushvalue(L, lua_upvalueindex(1));
    lua_insert(L, 1);
    lua_call(L, 1, 1);
    return 1;
}

static int am_xpcall(lua_State *L) {
    luaL_checktype(L, 2, LUA_TFUNCTION);
    lua_pushvalue(L, 2);
    lua_pushcclosure(L, am_xpcall_handler, 1);
    lua_replace(L, 2);
    return am_call_base(L);
}

static int am_host_request(lua_State *L) {
    am_lua *s = am_state(L);
    if (s->validation) return luaL_error(L, "network unavailable during validation");
    if (s->artist && s->phase == AM_PHASE_LOAD) return luaL_error(L, "network unavailable during plugin load");
    am_lua_bytes method, url, body = {NULL, 0};
    luaL_checktype(L, 1, LUA_TSTRING);
    method.data = lua_tolstring(L, 1, &method.length);
    url.data = luaL_checklstring(L, 2, &url.length);
    if (!lua_isnoneornil(L, 3)) {
        luaL_checktype(L, 3, LUA_TSTRING);
        body.data = lua_tolstring(L, 3, &body.length);
    }
    am_lua_bytes names[AM_MAX_HEADERS];
    am_lua_bytes values[AM_MAX_HEADERS];
    int count = 0;
    if (!lua_isnoneornil(L, 4)) {
        luaL_checktype(L, 4, LUA_TTABLE);
        lua_pushnil(L);
        while (lua_next(L, 4) != 0) {
            if (lua_type(L, -2) != LUA_TSTRING || lua_type(L, -1) != LUA_TSTRING || count == AM_MAX_HEADERS) {
                return luaL_error(L, "invalid plugin HTTP header");
            }
            names[count].data = lua_tolstring(L, -2, &names[count].length);
            values[count].data = lua_tolstring(L, -1, &values[count].length);
            count++;
            lua_pop(L, 1);
        }
    }
    long status = 0;
    am_lua_owned output = {NULL, 0};
    bool ok = s->host.request(s->host.context, method, url, body, names, values, count, &status, &output);
    if (!ok) return am_raise_owned(L, &output);
    lua_pushinteger(L, (lua_Integer)status);
    am_push_owned(L, &output);
    return 2;
}

static int am_host_transform(lua_State *L) {
    am_lua *s = am_state(L);
    int kind = (int)lua_tointeger(L, lua_upvalueindex(1));
    size_t length = 0;
    const char *input = luaL_checklstring(L, 1, &length);
    am_lua_owned output = {NULL, 0};
    if (!s->host.transform(s->host.context, kind, (am_lua_bytes){input, length}, &output)) {
        return am_raise_owned(L, &output);
    }
    am_push_owned(L, &output);
    return 1;
}

static int am_host_score(lua_State *L) {
    am_lua *s = am_state(L);
    am_lua_bytes title, artist, want_title, want_artist;
    title.data = luaL_checklstring(L, 1, &title.length);
    artist.data = luaL_checklstring(L, 2, &artist.length);
    double duration = (double)luaL_checknumber(L, 3);
    want_title.data = luaL_checklstring(L, 4, &want_title.length);
    want_artist.data = luaL_checklstring(L, 5, &want_artist.length);
    // Desktop CheckInt truncates; Lua 5.4 checkinteger would reject fractional seconds.
    lua_Number want = luaL_checknumber(L, 6);
    long long want_duration = want >= (lua_Number)LLONG_MAX ? LLONG_MAX
        : want <= (lua_Number)LLONG_MIN ? LLONG_MIN : (long long)want;
    double score = s->host.score(s->host.context, title, artist, duration, want_title, want_artist, want_duration);
    // Integral scores (the -1 rejection) convert to strings as in Lua 5.1 ("-1", not "-1.0").
    if (score == floor(score) && fabs(score) < 9007199254740992.0) lua_pushinteger(L, (lua_Integer)score);
    else lua_pushnumber(L, (lua_Number)score);
    return 1;
}

// MARK: JSON

typedef struct {
    const char *cursor;
    const char *end;
} am_json;

static void am_json_value(lua_State *L, am_json *j, int depth, bool push);

static void am_json_space(am_json *j) {
    while (j->cursor < j->end && (*j->cursor == ' ' || *j->cursor == '\t' || *j->cursor == '\n' || *j->cursor == '\r')) {
        j->cursor++;
    }
}

static int am_json_fail(lua_State *L, const char *message) { return luaL_error(L, "JSON: %s", message); }

static bool am_json_literal(am_json *j, const char *word) {
    size_t length = strlen(word);
    if ((size_t)(j->end - j->cursor) < length || memcmp(j->cursor, word, length) != 0) return false;
    j->cursor += length;
    return true;
}

static int am_json_hex(lua_State *L, am_json *j) {
    if (j->end - j->cursor < 4) am_json_fail(L, "invalid unicode escape");
    int value = 0;
    for (int i = 0; i < 4; i++) {
        char c = *j->cursor++;
        value <<= 4;
        if (c >= '0' && c <= '9') value |= c - '0';
        else if (c >= 'a' && c <= 'f') value |= c - 'a' + 10;
        else if (c >= 'A' && c <= 'F') value |= c - 'A' + 10;
        else am_json_fail(L, "invalid unicode escape");
    }
    return value;
}

static void am_json_utf8(luaL_Buffer *buffer, unsigned long code, bool push) {
    if (!push) return;
    char bytes[4];
    int count;
    if (code < 0x80) { bytes[0] = (char)code; count = 1; }
    else if (code < 0x800) { bytes[0] = (char)(0xC0 | (code >> 6)); bytes[1] = (char)(0x80 | (code & 0x3F)); count = 2; }
    else if (code < 0x10000) {
        bytes[0] = (char)(0xE0 | (code >> 12)); bytes[1] = (char)(0x80 | ((code >> 6) & 0x3F));
        bytes[2] = (char)(0x80 | (code & 0x3F)); count = 3;
    } else {
        bytes[0] = (char)(0xF0 | (code >> 18)); bytes[1] = (char)(0x80 | ((code >> 12) & 0x3F));
        bytes[2] = (char)(0x80 | ((code >> 6) & 0x3F)); bytes[3] = (char)(0x80 | (code & 0x3F)); count = 4;
    }
    luaL_addlstring(buffer, bytes, (size_t)count);
}

static void am_json_string(lua_State *L, am_json *j, bool push) {
    luaL_Buffer buffer;
    if (push) luaL_buffinit(L, &buffer);
    j->cursor++;  // opening quote
    for (;;) {
        if (j->cursor >= j->end) am_json_fail(L, "unexpected end of string");
        unsigned char c = (unsigned char)*j->cursor++;
        if (c == '"') break;
        if (c < 0x20) am_json_fail(L, "invalid character in string");
        if (c != '\\') {
            if (push) luaL_addchar(&buffer, (char)c);
            continue;
        }
        if (j->cursor >= j->end) am_json_fail(L, "unexpected end of string");
        char escape = *j->cursor++;
        switch (escape) {
        case '"': case '\\': case '/': if (push) luaL_addchar(&buffer, escape); break;
        case 'b': if (push) luaL_addchar(&buffer, '\b'); break;
        case 'f': if (push) luaL_addchar(&buffer, '\f'); break;
        case 'n': if (push) luaL_addchar(&buffer, '\n'); break;
        case 'r': if (push) luaL_addchar(&buffer, '\r'); break;
        case 't': if (push) luaL_addchar(&buffer, '\t'); break;
        case 'u': {
            unsigned long code = (unsigned long)am_json_hex(L, j);
            if (code >= 0xD800 && code < 0xDC00) {
                // Pair a high surrogate with a following low one; lone halves become U+FFFD like Go.
                if (j->end - j->cursor >= 6 && j->cursor[0] == '\\' && j->cursor[1] == 'u') {
                    const char *saved = j->cursor;
                    j->cursor += 2;
                    unsigned long low = (unsigned long)am_json_hex(L, j);
                    if (low >= 0xDC00 && low < 0xE000) code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00);
                    else { code = 0xFFFD; j->cursor = saved; }
                } else {
                    code = 0xFFFD;
                }
            } else if (code >= 0xDC00 && code < 0xE000) {
                code = 0xFFFD;
            }
            am_json_utf8(&buffer, code, push);
            break;
        }
        default: am_json_fail(L, "invalid escape");
        }
    }
    if (push) luaL_pushresult(&buffer);
}

static bool am_json_digit(am_json *j) { return j->cursor < j->end && *j->cursor >= '0' && *j->cursor <= '9'; }

static void am_json_number(lua_State *L, am_json *j, bool push) {
    const char *start = j->cursor;
    bool integral = true;
    if (*j->cursor == '-') j->cursor++;
    if (!am_json_digit(j)) am_json_fail(L, "invalid number");
    if (*j->cursor == '0') j->cursor++;
    else while (am_json_digit(j)) j->cursor++;
    if (j->cursor < j->end && *j->cursor == '.') {
        integral = false;
        j->cursor++;
        if (!am_json_digit(j)) am_json_fail(L, "invalid number");
        while (am_json_digit(j)) j->cursor++;
    }
    if (j->cursor < j->end && (*j->cursor == 'e' || *j->cursor == 'E')) {
        integral = false;
        j->cursor++;
        if (j->cursor < j->end && (*j->cursor == '+' || *j->cursor == '-')) j->cursor++;
        if (!am_json_digit(j)) am_json_fail(L, "invalid number");
        while (am_json_digit(j)) j->cursor++;
    }
    if (!push) return;
    lua_pushlstring(L, start, (size_t)(j->cursor - start));
    const char *text = lua_tostring(L, -1);
    // Integers keep Lua 5.1-style string conversion ("239", not "239.0") in plugin URLs.
    if (integral && lua_stringtonumber(L, text) != 0) {
        if (lua_isinteger(L, -1)) {
            lua_remove(L, -2);
            return;
        }
        lua_pop(L, 1);
    }
    lua_Number value = (lua_Number)strtod(text, NULL);
    lua_pop(L, 1);
    lua_pushnumber(L, value);
}

static void am_json_value(lua_State *L, am_json *j, int depth, bool push) {
    // Bounds C recursion on small thread stacks; values past AM_JSON_MAX_DEPTH are only skipped.
    if (depth > AM_JSON_MAX_NESTING) am_json_fail(L, "nesting too deep");
    luaL_checkstack(L, 4, "JSON nesting");
    am_json_space(j);
    if (j->cursor >= j->end) am_json_fail(L, "unexpected end of input");
    bool keep = push && depth <= AM_JSON_MAX_DEPTH;
    char c = *j->cursor;
    if (c == '{') {
        j->cursor++;
        if (keep) lua_newtable(L);
        am_json_space(j);
        if (j->cursor < j->end && *j->cursor == '}') { j->cursor++; goto container_done; }
        for (;;) {
            am_json_space(j);
            if (j->cursor >= j->end || *j->cursor != '"') am_json_fail(L, "expected object key");
            am_json_string(L, j, keep);
            am_json_space(j);
            if (j->cursor >= j->end || *j->cursor != ':') am_json_fail(L, "expected ':'");
            j->cursor++;
            am_json_value(L, j, depth + 1, keep);
            if (keep) lua_rawset(L, -3);
            am_json_space(j);
            if (j->cursor < j->end && *j->cursor == ',') { j->cursor++; continue; }
            if (j->cursor < j->end && *j->cursor == '}') { j->cursor++; break; }
            am_json_fail(L, "expected ',' or '}'");
        }
    } else if (c == '[') {
        j->cursor++;
        if (keep) lua_newtable(L);
        lua_Integer index = 0;
        am_json_space(j);
        if (j->cursor < j->end && *j->cursor == ']') { j->cursor++; goto container_done; }
        for (;;) {
            am_json_value(L, j, depth + 1, keep);
            if (keep) {
                // gopher-lua Append ignores nil, so null array members are skipped.
                if (lua_isnil(L, -1)) lua_pop(L, 1);
                else lua_rawseti(L, -2, ++index);
            }
            am_json_space(j);
            if (j->cursor < j->end && *j->cursor == ',') { j->cursor++; continue; }
            if (j->cursor < j->end && *j->cursor == ']') { j->cursor++; break; }
            am_json_fail(L, "expected ',' or ']'");
        }
    } else if (c == '"') {
        am_json_string(L, j, keep);
        return;
    } else if (c == '-' || (c >= '0' && c <= '9')) {
        am_json_number(L, j, keep);
        return;
    } else if (am_json_literal(j, "true")) {
        if (keep) lua_pushboolean(L, 1);
        return;
    } else if (am_json_literal(j, "false")) {
        if (keep) lua_pushboolean(L, 0);
        return;
    } else if (am_json_literal(j, "null")) {
        if (keep) lua_pushnil(L);
        return;
    } else {
        am_json_fail(L, "invalid character");
    }
container_done:
    if (push && !keep) lua_pushnil(L);
}

static int am_host_json_decode(lua_State *L) {
    size_t length = 0;
    const char *text = luaL_checklstring(L, 1, &length);
    am_json j = {text, text + length};
    am_json_value(L, &j, 0, true);
    am_json_space(&j);
    if (j.cursor != j.end) am_json_fail(L, "invalid character after top-level value");
    return 1;
}

// MARK: State

typedef struct {
    am_lua_bytes installation_id;
} am_setup_args;

static void am_open(lua_State *L, const char *name, lua_CFunction open) {
    luaL_requiref(L, name, open, 1);
    lua_pop(L, 1);
}

static int am_setup(lua_State *L) {
    am_setup_args *args = lua_touserdata(L, 1);
    am_open(L, LUA_GNAME, luaopen_base);
    am_open(L, LUA_TABLIBNAME, luaopen_table);
    am_open(L, LUA_STRLIBNAME, luaopen_string);
    am_open(L, LUA_MATHLIBNAME, luaopen_math);
    static const char *const removed[] = {"dofile", "loadfile", "load", "loadstring", "require", "module", "collectgarbage", NULL};
    for (int i = 0; removed[i] != NULL; i++) {
        lua_pushnil(L);
        lua_setglobal(L, removed[i]);
    }
    lua_getglobal(L, "setmetatable");
    lua_pushcclosure(L, am_setmetatable, 1);
    lua_setglobal(L, "setmetatable");
    lua_getglobal(L, "xpcall");
    lua_pushcclosure(L, am_xpcall, 1);
    lua_setglobal(L, "xpcall");
    lua_getglobal(L, LUA_STRLIBNAME);
    lua_pushnil(L);
    lua_setfield(L, -2, "dump");
    lua_pop(L, 1);
    // Plugins have no console; desktop's print output was never shown.
    lua_pushcfunction(L, am_noop);
    lua_setglobal(L, "print");
    // Desktop runs Lua 5.1 (gopher-lua), where unpack is global.
    lua_getglobal(L, LUA_TABLIBNAME);
    lua_getfield(L, -1, "unpack");
    lua_setglobal(L, "unpack");
    lua_pop(L, 1);

    lua_createtable(L, 0, 9);
    lua_pushlstring(L, args->installation_id.data, args->installation_id.length);
    lua_setfield(L, -2, "installation_id");
    lua_pushcfunction(L, am_host_request);
    lua_setfield(L, -2, "request");
    lua_pushcfunction(L, am_host_json_decode);
    lua_setfield(L, -2, "json_decode");
    lua_pushcfunction(L, am_host_score);
    lua_setfield(L, -2, "score");
    static const struct { const char *name; int kind; } transforms[] = {
        {"urlencode", AM_LUA_URLENCODE}, {"base64_decode", AM_LUA_BASE64_DECODE},
        {"html_unescape", AM_LUA_HTML_UNESCAPE}, {"normalize", AM_LUA_NORMALIZE},
        {"clean_title", AM_LUA_CLEAN_TITLE},
    };
    for (size_t i = 0; i < sizeof transforms / sizeof transforms[0]; i++) {
        lua_pushinteger(L, transforms[i].kind);
        lua_pushcclosure(L, am_host_transform, 1);
        lua_setfield(L, -2, transforms[i].name);
    }
    lua_setglobal(L, "host");
    return 0;
}

am_lua *am_lua_open(const am_lua_host *host, am_lua_bytes installation_id, bool validation, size_t memory_limit) {
    am_lua *s = calloc(1, sizeof *s);
    if (s == NULL) return NULL;
    s->host = *host;
    s->limit = memory_limit;
    s->validation = validation;
    s->L = lua_newstate(am_alloc, s);
    if (s->L == NULL) {
        free(s);
        return NULL;
    }
    *(am_lua **)lua_getextraspace(s->L) = s;
    lua_sethook(s->L, am_hook, LUA_MASKCOUNT, AM_HOOK_INSTRUCTIONS);
    am_setup_args args = {installation_id};
    lua_pushcfunction(s->L, am_setup);
    lua_pushlightuserdata(s->L, &args);
    if (lua_pcall(s->L, 1, 0, 0) != LUA_OK) {
        am_lua_close(s);
        return NULL;
    }
    return s;
}

void am_lua_close(am_lua *s) {
    if (s == NULL) return;
    lua_close(s->L);
    free(s);
}

static void am_copy_error(lua_State *L, const char *prefix, char *error, size_t capacity) {
    if (error == NULL || capacity == 0) return;
    const char *message = lua_type(L, -1) == LUA_TSTRING ? lua_tostring(L, -1) : "plugin error";
    snprintf(error, capacity, "%s%s", prefix, message);
}

typedef struct {
    am_lua_bytes script;
    const char *method;
    const am_lua_input *input;
    bool artist;
    const am_lua_artist_query *query;
} am_run_args;

static void am_set_field(lua_State *L, const char *name, am_lua_bytes value) {
    lua_pushlstring(L, value.data != NULL ? value.data : "", value.data != NULL ? value.length : 0);
    lua_setfield(L, -2, name);
}

static int am_run_protected(lua_State *L) {
    am_lua *s = am_state(L);
    am_run_args *args = lua_touserdata(L, 1);
    lua_settop(L, 0);
    s->phase = AM_PHASE_LOAD;
    if (luaL_loadbufferx(L, args->script.data, args->script.length, "=main.lua", "t") != LUA_OK) return lua_error(L);
    lua_call(L, 0, 1);
    s->phase = AM_PHASE_NONE;
    if (!lua_istable(L, 1)) return luaL_error(L, "plugin must return a table");
    lua_settop(L, 1);
    static const char *const required[] = {"fetch", "search"};
    for (int i = args->artist ? 1 : 0; i < 2; i++) {
        lua_pushstring(L, required[i]);
        if (lua_rawget(L, 1) != LUA_TFUNCTION) return luaL_error(L, "plugin missing %s", required[i]);
        lua_pop(L, 1);
    }
    if (args->method == NULL) return 0;
    lua_pushstring(L, args->method);
    if (lua_rawget(L, 1) != LUA_TFUNCTION) return luaL_error(L, "plugin missing %s", args->method);
    if (args->artist) {
        lua_createtable(L, 0, 4);
        if (args->query->artist_name.length != 0) am_set_field(L, "artist_name", args->query->artist_name);
        if (args->query->musicbrainz_artist_id.length != 0) {
            am_set_field(L, "musicbrainz_artist_id", args->query->musicbrainz_artist_id);
        }
        if (args->query->disambiguation.length != 0) am_set_field(L, "disambiguation", args->query->disambiguation);
        if (args->query->wikidata_id.length != 0) am_set_field(L, "wikidata_id", args->query->wikidata_id);
    } else {
        const am_lua_input *input = args->input;
        lua_createtable(L, 0, 5);
        am_set_field(L, "title", input->title);
        am_set_field(L, "artist", input->artist);
        if (input->has_album) am_set_field(L, "album", input->album);
        am_set_field(L, "isrc", input->isrc);
        lua_pushinteger(L, (lua_Integer)input->duration_seconds);
        lua_setfield(L, -2, "duration_seconds");
    }
    s->phase = AM_PHASE_CALL;
    lua_call(L, 1, 1);
    s->phase = AM_PHASE_NONE;
    return 1;
}

static bool am_run(am_lua *s, am_run_args args, char *error, size_t error_capacity) {
    lua_State *L = s->L;
    const char *method = args.method;
    lua_settop(L, 0);
    s->has_result = false;
    s->phase = AM_PHASE_NONE;
    s->method = method;
    s->artist = args.artist;
    lua_pushcfunction(L, am_run_protected);
    lua_pushlightuserdata(L, &args);
    if (lua_pcall(L, 1, method != NULL ? 1 : 0, 0) != LUA_OK) {
        char prefix[64] = "";
        if (s->phase == AM_PHASE_LOAD) snprintf(prefix, sizeof prefix, "plugin load: ");
        else if (s->phase == AM_PHASE_CALL) snprintf(prefix, sizeof prefix, "plugin %s: ", method);
        am_copy_error(L, prefix, error, error_capacity);
        lua_settop(L, 0);
        return false;
    }
    s->has_result = method != NULL;
    return true;
}

bool am_lua_run(am_lua *s, am_lua_bytes script, const char *method, const am_lua_input *input,
                char *error, size_t error_capacity) {
    return am_run(s, (am_run_args){.script = script, .method = method, .input = input}, error, error_capacity);
}

bool am_lua_run_artist(am_lua *s, am_lua_bytes script, const am_lua_artist_query *query,
                       char *error, size_t error_capacity) {
    return am_run(s, (am_run_args){.script = script, .method = query != NULL ? "search" : NULL,
                                   .artist = true, .query = query}, error, error_capacity);
}

typedef struct {
    void *output;
    bool artist;
    int capacity;
    int count;
    am_lua_results_status status;
} am_results_args;

static int am_results_field_error(lua_State *L, am_results_args *args, const char *message) {
    args->status = AM_LUA_RESULTS_FIELD;
    return luaL_error(L, "%s", message);
}

static bool am_results_string(lua_State *L, int table, const char *name, am_lua_bytes *value, bool optional, bool *present) {
    lua_pushstring(L, name);
    int type = lua_rawget(L, table);
    if (optional && type == LUA_TNIL) {
        if (present != NULL) *present = false;
        lua_pop(L, 1);
        return true;
    }
    if (type != LUA_TSTRING) {
        lua_pop(L, 1);
        return false;
    }
    value->data = lua_tolstring(L, -1, &value->length);
    if (present != NULL) *present = true;
    lua_pop(L, 1);  // still referenced by the stopped-GC result table
    return true;
}

static void am_artist_result(lua_State *L, am_results_args *args, am_lua_artist_image *image) {
    memset(image, 0, sizeof *image);
    if (!am_results_string(L, 3, "artist_name", &image->artist_name, false, NULL) ||
        !am_results_string(L, 3, "external_id", &image->external_id, false, NULL) ||
        !am_results_string(L, 3, "image_url", &image->image_url, false, NULL) ||
        !am_results_string(L, 3, "source_url", &image->source_url, false, NULL) ||
        !am_results_string(L, 3, "musicbrainz_artist_id", &image->musicbrainz_artist_id, true, NULL) ||
        !am_results_string(L, 3, "disambiguation", &image->disambiguation, true, NULL)) {
        am_results_field_error(L, args, "invalid artist image fields");
    }
}

static int am_results_protected(lua_State *L) {
    am_results_args *args = lua_touserdata(L, 2);
    args->status = AM_LUA_RESULTS_SHAPE;
    if (!lua_istable(L, 1)) return luaL_error(L, "results must be an array");
    lua_Unsigned length = lua_rawlen(L, 1);
    if (length > (lua_Unsigned)args->capacity) return luaL_error(L, "results must be an array");
    lua_Unsigned entries = 0;
    lua_pushnil(L);
    while (lua_next(L, 1) != 0) {
        lua_pop(L, 1);
        if (!lua_isinteger(L, -1)) return luaL_error(L, "results must be an array");
        lua_Integer key = lua_tointeger(L, -1);
        if (key < 1 || (lua_Unsigned)key > length) return luaL_error(L, "results must be an array");
        entries++;
        if (entries > length) return luaL_error(L, "results must be an array");
    }
    if (entries != length) return luaL_error(L, "results must be an array");
    for (lua_Integer i = 1; i <= (lua_Integer)length; i++) {
        lua_settop(L, 2);
        if (lua_rawgeti(L, 1, i) != LUA_TTABLE) {
            return am_results_field_error(L, args, args->artist ? "artist image must be a table" : "lyric must be a table");
        }
        if (args->artist) {
            am_artist_result(L, args, &((am_lua_artist_image *)args->output)[i - 1]);
            continue;
        }
        am_lua_lyric *lyric = &((am_lua_lyric *)args->output)[i - 1];
        memset(lyric, 0, sizeof *lyric);
        if (!am_results_string(L, 3, "format", &lyric->format, false, NULL)) return am_results_field_error(L, args, "lyric format must be string");
        if (!am_results_string(L, 3, "content", &lyric->content, false, NULL)) return am_results_field_error(L, args, "lyric content must be string");
        if (!am_results_string(L, 3, "title", &lyric->title, false, NULL)) return am_results_field_error(L, args, "lyric title must be string");
        if (!am_results_string(L, 3, "artist", &lyric->artist, false, NULL)) return am_results_field_error(L, args, "lyric artist must be string");
        lua_pushstring(L, "duration_seconds");
        if (lua_rawget(L, 3) != LUA_TNUMBER || lua_tonumber(L, -1) < 0) return am_results_field_error(L, args, "invalid lyric duration");
        lyric->duration_seconds = (double)lua_tonumber(L, -1);
        lua_pop(L, 1);
        if (!am_results_string(L, 3, "id", &lyric->id, true, &lyric->has_id)) return am_results_field_error(L, args, "invalid lyric id");
        if (!am_results_string(L, 3, "credit", &lyric->credit, true, &lyric->has_credit)) return am_results_field_error(L, args, "invalid lyric credit");
    }
    args->count = (int)length;
    args->status = AM_LUA_RESULTS_OK;
    return 0;
}

static am_lua_results_status am_results(am_lua *s, void *output, bool artist, int capacity, int *count,
                                        char *error, size_t error_capacity) {
    lua_State *L = s->L;
    *count = 0;
    if (!s->has_result) {
        if (error != NULL && error_capacity > 0) snprintf(error, error_capacity, "no plugin result");
        return AM_LUA_RESULTS_SHAPE;
    }
    // Returned pointers must outlive this call; collection (including weak tables) stops for good.
    lua_gc(L, LUA_GCSTOP);
    am_results_args args = {output, artist, capacity, 0, AM_LUA_RESULTS_SHAPE};
    lua_pushcfunction(L, am_results_protected);
    lua_pushvalue(L, 1);
    lua_pushlightuserdata(L, &args);
    if (lua_pcall(L, 2, 0, 0) != LUA_OK) {
        am_copy_error(L, "", error, error_capacity);
        lua_pop(L, 1);
        return args.status == AM_LUA_RESULTS_OK ? AM_LUA_RESULTS_SHAPE : args.status;
    }
    *count = args.count;
    return AM_LUA_RESULTS_OK;
}

am_lua_results_status am_lua_results(am_lua *s, am_lua_lyric *output, int capacity, int *count,
                                     char *error, size_t error_capacity) {
    return am_results(s, output, false, capacity, count, error, error_capacity);
}

am_lua_results_status am_lua_artist_results(am_lua *s, am_lua_artist_image *output, int capacity, int *count,
                                            char *error, size_t error_capacity) {
    return am_results(s, output, true, capacity, count, error, error_capacity);
}
