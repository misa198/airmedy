#ifndef NATIVE_LUA_H
#define NATIVE_LUA_H

#include <stdbool.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Sandboxed Lua 5.4 state for provider plugins. All Lua API calls that can raise
/// errors run inside protected calls in C; Swift only sees plain values and callbacks.
typedef struct am_lua am_lua;

/// Borrowed bytes. Never retained by the callee after the call returns.
typedef struct {
    const char *data;
    size_t length;
} am_lua_bytes;

/// Bytes allocated with malloc by a host callback and released by the bridge with free.
typedef struct {
    char *data;
    size_t length;
} am_lua_owned;

typedef enum {
    AM_LUA_URLENCODE = 1,
    AM_LUA_BASE64_DECODE = 2,
    AM_LUA_HTML_UNESCAPE = 3,
    AM_LUA_NORMALIZE = 4,
    AM_LUA_CLEAN_TITLE = 5,
} am_lua_transform;

/// Host callbacks. They run synchronously on the thread executing Lua and must not unwind.
/// A callback returning false stores a UTF-8 error message in `output`; the bridge raises it.
typedef struct {
    void *context;
    /// Polled from an instruction hook; true interrupts the script.
    bool (*should_stop)(void *context);
    bool (*transform)(void *context, int kind, am_lua_bytes input, am_lua_owned *output);
    bool (*request)(void *context, am_lua_bytes method, am_lua_bytes url, am_lua_bytes body,
                    const am_lua_bytes *names, const am_lua_bytes *values, int count,
                    long *status, am_lua_owned *output);
    double (*score)(void *context, am_lua_bytes title, am_lua_bytes artist, double duration,
                    am_lua_bytes want_title, am_lua_bytes want_artist, long long want_duration);
} am_lua_host;

typedef struct {
    am_lua_bytes title;
    am_lua_bytes artist;
    am_lua_bytes album;
    am_lua_bytes isrc;
    bool has_album;
    long long duration_seconds;
} am_lua_input;

typedef struct {
    am_lua_bytes title;
    am_lua_bytes artist;
    am_lua_bytes format;
    am_lua_bytes content;
    am_lua_bytes id;
    am_lua_bytes credit;
    bool has_id;
    bool has_credit;
    double duration_seconds;
} am_lua_lyric;

typedef enum {
    AM_LUA_RESULTS_OK = 0,
    /// Not a dense array, or more entries than `capacity`.
    AM_LUA_RESULTS_SHAPE = 1,
    /// An entry has a missing or mistyped field; the error buffer names it.
    AM_LUA_RESULTS_FIELD = 2,
} am_lua_results_status;

/// Opens base, table, string and math only, removes code loading and adds the `host` table.
/// `validation` replaces the installation ID with a placeholder and disables host HTTP calls.
/// Returns NULL when the state cannot be allocated.
am_lua *am_lua_open(const am_lua_host *host, am_lua_bytes installation_id, bool validation, size_t memory_limit);
void am_lua_close(am_lua *state);

/// Loads `script` as text (bytecode is rejected), requires a module table with `fetch` and
/// `search` functions and, when `method` is non-NULL, calls it with `input`.
bool am_lua_run(am_lua *state, am_lua_bytes script, const char *method, const am_lua_input *input,
                char *error, size_t error_capacity);

typedef struct {
    am_lua_bytes artist_name;
    am_lua_bytes musicbrainz_artist_id;
    am_lua_bytes disambiguation;
    am_lua_bytes wikidata_id;
} am_lua_artist_query;

typedef struct {
    am_lua_bytes artist_name;
    am_lua_bytes external_id;
    am_lua_bytes image_url;
    am_lua_bytes source_url;
    am_lua_bytes musicbrainz_artist_id;
    am_lua_bytes disambiguation;
} am_lua_artist_image;

/// Requires `search`; a NULL query validates the interface without invoking it.
bool am_lua_run_artist(am_lua *state, am_lua_bytes script, const am_lua_artist_query *query,
                       char *error, size_t error_capacity);

/// Reads the array returned by the last successful `am_lua_run`. Returned byte pointers stay
/// valid until `am_lua_close`.
am_lua_results_status am_lua_results(am_lua *state, am_lua_lyric *output, int capacity, int *count,
                                     char *error, size_t error_capacity);
am_lua_results_status am_lua_artist_results(am_lua *state, am_lua_artist_image *output, int capacity, int *count,
                                            char *error, size_t error_capacity);

#ifdef __cplusplus
}
#endif

#endif
