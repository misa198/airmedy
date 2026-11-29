#include <jni.h>

#include <array>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>

#include "NativeLua.h"

namespace {

struct Host {
    JNIEnv *env;
    jobject instance;
    jclass byteArrayClass;
    jmethodID shouldStop;
    jmethodID transform;
    jmethodID request;
    jmethodID score;
};

jbyteArray toArray(JNIEnv *env, am_lua_bytes value) {
    auto result = env->NewByteArray(static_cast<jsize>(value.length));
    if (result && value.length) {
        env->SetByteArrayRegion(result, 0, static_cast<jsize>(value.length),
                               reinterpret_cast<const jbyte *>(value.data));
    }
    return result;
}

bool copyResponse(Host &host, jbyteArray result, bool http, long *status, am_lua_owned *output) {
    auto *env = host.env;
    if (env->ExceptionCheck()) {
        env->ExceptionClear();
        return false;
    }
    if (!result) return false;
    const auto size = env->GetArrayLength(result);
    if (!size) return false;
    std::array<jbyte, 3> prefix{};
    env->GetByteArrayRegion(result, 0, 1, prefix.data());
    const bool success = prefix[0] == 1;
    int offset = 1;
    if (success && http) {
        if (size < 3) return false;
        env->GetByteArrayRegion(result, 1, 2, prefix.data() + 1);
        *status = (static_cast<unsigned char>(prefix[1]) << 8) | static_cast<unsigned char>(prefix[2]);
        offset = 3;
    }
    const jsize length = size - offset;
    auto *bytes = static_cast<char *>(std::malloc(length > 0 ? length : 1));
    if (!bytes) return false;
    if (length) env->GetByteArrayRegion(result, offset, length, reinterpret_cast<jbyte *>(bytes));
    output->data = bytes;
    output->length = length;
    return success;
}

bool stop(void *context) {
    auto &host = *static_cast<Host *>(context);
    const auto result = host.env->CallBooleanMethod(host.instance, host.shouldStop);
    if (host.env->ExceptionCheck()) {
        host.env->ExceptionClear();
        return true;
    }
    return result;
}

bool transform(void *context, int kind, am_lua_bytes input, am_lua_owned *output) {
    if (input.length > (1u << 20)) return false;
    auto &host = *static_cast<Host *>(context);
    auto *env = host.env;
    if (env->PushLocalFrame(4) < 0) {
        env->ExceptionClear();
        return false;
    }
    auto bytes = toArray(env, input);
    auto result = bytes ? static_cast<jbyteArray>(env->CallObjectMethod(host.instance, host.transform, kind, bytes)) : nullptr;
    const bool success = copyResponse(host, result, false, nullptr, output);
    env->PopLocalFrame(nullptr);
    return success;
}

bool request(void *context, am_lua_bytes method, am_lua_bytes url, am_lua_bytes body,
             const am_lua_bytes *names, const am_lua_bytes *values, int count,
             long *status, am_lua_owned *output) {
    if (method.length > 6 || url.length > (1u << 20) || body.length > (1u << 20)) return false;
    for (int index = 0; index < count; ++index) {
        if (names[index].length > 16 || values[index].length > 1024) return false;
    }
    auto &host = *static_cast<Host *>(context);
    auto *env = host.env;
    if (env->PushLocalFrame(2 * count + 6) < 0) {
        env->ExceptionClear();
        return false;
    }
    auto result = [&]() -> jbyteArray {
        auto verb = toArray(env, method);
        if (!verb) return nullptr;
        auto target = toArray(env, url);
        if (!target) return nullptr;
        auto payload = body.data ? toArray(env, body) : nullptr;
        if (body.data && !payload) return nullptr;
        auto pairs = env->NewObjectArray(count * 2, host.byteArrayClass, nullptr);
        if (!pairs) return nullptr;
        for (int index = 0; index < count; ++index) {
            auto name = toArray(env, names[index]);
            if (!name) return nullptr;
            auto value = toArray(env, values[index]);
            if (!value) return nullptr;
            env->SetObjectArrayElement(pairs, index * 2, name);
            env->SetObjectArrayElement(pairs, index * 2 + 1, value);
        }
        return static_cast<jbyteArray>(env->CallObjectMethod(host.instance, host.request, verb, target, payload, pairs));
    }();
    const bool success = copyResponse(host, result, true, status, output);
    env->PopLocalFrame(nullptr);
    return success;
}

double score(void *context, am_lua_bytes title, am_lua_bytes artist, double duration,
             am_lua_bytes wantedTitle, am_lua_bytes wantedArtist, long long wantedDuration) {
    if (title.length > 512 || artist.length > 512 || wantedTitle.length > 512 || wantedArtist.length > 512) return -1;
    auto &host = *static_cast<Host *>(context);
    auto *env = host.env;
    if (env->PushLocalFrame(4) < 0) {
        env->ExceptionClear();
        return -1;
    }
    const auto result = [&] {
        auto t = toArray(env, title);
        auto a = t ? toArray(env, artist) : nullptr;
        auto wt = a ? toArray(env, wantedTitle) : nullptr;
        auto wa = wt ? toArray(env, wantedArtist) : nullptr;
        if (!wa) return -1.0;
        return env->CallDoubleMethod(host.instance, host.score, t, a, duration, wt, wa, static_cast<jlong>(wantedDuration));
    }();
    const bool failed = env->ExceptionCheck();
    if (failed) env->ExceptionClear();
    env->PopLocalFrame(nullptr);
    return failed ? -1 : result;
}

class Bytes {
public:
    explicit Bytes(JNIEnv *env) : env_(env) {}
    ~Bytes() {
        if (data_) env_->ReleaseByteArrayElements(array_, data_, JNI_ABORT);
    }

    bool read(jbyteArray array) {
        if (!array) return false;
        array_ = array;
        length_ = env_->GetArrayLength(array);
        data_ = length_ ? env_->GetByteArrayElements(array, nullptr) : nullptr;
        return !length_ || data_;
    }

    am_lua_bytes value() const {
        return {data_ ? reinterpret_cast<const char *>(data_) : "", static_cast<size_t>(length_)};
    }

private:
    JNIEnv *env_;
    jbyteArray array_ = nullptr;
    jbyte *data_ = nullptr;
    jsize length_ = 0;
};

void raise(JNIEnv *env, const char *message) {
    if (env->ExceptionCheck()) return;
    auto stringClass = env->FindClass("java/lang/String");
    if (!stringClass) return;
    auto stringConstructor = env->GetMethodID(stringClass, "<init>", "([BLjava/lang/String;)V");
    if (!stringConstructor) return;
    auto utf8 = env->NewStringUTF("UTF-8");
    auto bytes = utf8 ? toArray(env, {message, std::strlen(message)}) : nullptr;
    if (!bytes) return;
    auto text = env->NewObject(stringClass, stringConstructor, bytes, utf8);
    if (!text) return;
    auto errorClass = env->FindClass("java/lang/IllegalArgumentException");
    if (!errorClass) return;
    auto constructor = env->GetMethodID(errorClass, "<init>", "(Ljava/lang/String;)V");
    if (!constructor) return;
    auto error = static_cast<jthrowable>(env->NewObject(errorClass, constructor, text));
    if (error) env->Throw(error);
}

jobjectArray readLyrics(JNIEnv *env, const Host &host, am_lua *state, int capacity, bool validation) {
    std::array<am_lua_lyric, 50> lyrics{};
    std::array<char, 1024> error{};
    int count = 0;
    if (!validation && am_lua_results(state, lyrics.data(), capacity, &count, error.data(), error.size()) != AM_LUA_RESULTS_OK) {
        raise(env, error.data());
        return nullptr;
    }
    auto rowClass = env->FindClass("[[B");
    auto output = rowClass ? env->NewObjectArray(count, rowClass, nullptr) : nullptr;
    if (!output) return nullptr;
    for (int index = 0; index < count; ++index) {
        const auto &lyric = lyrics[index];
        if (lyric.title.length + lyric.artist.length > 8192 || lyric.content.length > (1u << 20) ||
            lyric.id.length > 1024 || lyric.credit.length > 1024 || lyric.format.length > 10 ||
            !std::isfinite(lyric.duration_seconds)) {
            raise(env, "Invalid or oversized lyric result");
            return nullptr;
        }
        auto row = env->NewObjectArray(7, host.byteArrayClass, nullptr);
        if (!row) return nullptr;
        std::array<char, 32> duration{};
        // The public duration is an integer number of seconds.
        const auto wholeSeconds = static_cast<int>(std::fmin(lyric.duration_seconds, 2147483647.0));
        auto length = std::snprintf(duration.data(), duration.size(), "%d", wholeSeconds);
        const std::array<am_lua_bytes, 7> fields{
            lyric.title, lyric.artist, lyric.format, lyric.content, lyric.id, lyric.credit,
            am_lua_bytes{duration.data(), static_cast<size_t>(length)},
        };
        for (jsize field = 0; field < static_cast<jsize>(fields.size()); ++field) {
            auto bytes = toArray(env, fields[field]);
            if (!bytes) return nullptr;
            env->SetObjectArrayElement(row, field, bytes);
            env->DeleteLocalRef(bytes);
        }
        env->SetObjectArrayElement(output, index, row);
        env->DeleteLocalRef(row);
    }
    return output;
}

}  // namespace

extern "C" JNIEXPORT jobjectArray JNICALL
Java_me_misa198_airmedy_lyrics_LuaPluginNative_run(JNIEnv *env, jobject, jobject callback,
                                                  jbyteArray script, jbyteArray installationId,
                                                  jobjectArray fields, jint durationSeconds) {
    const auto hostClass = env->GetObjectClass(callback);
    const auto byteArrayClass = env->FindClass("[B");
    if (!hostClass || !byteArrayClass) return nullptr;
    const auto shouldStop = env->GetMethodID(hostClass, "shouldStop", "()Z");
    if (!shouldStop) return nullptr;
    const auto transformMethod = env->GetMethodID(hostClass, "transform", "(I[B)[B");
    if (!transformMethod) return nullptr;
    const auto requestMethod = env->GetMethodID(hostClass, "request", "([B[B[B[[B)[B");
    if (!requestMethod) return nullptr;
    const auto scoreMethod = env->GetMethodID(hostClass, "score", "([B[BD[B[BJ)D");
    if (!scoreMethod) return nullptr;
    Host host{env, callback, byteArrayClass, shouldStop, transformMethod, requestMethod, scoreMethod};
    Bytes source(env), identity(env), title(env), artist(env), isrc(env), album(env);
    if (!source.read(script) || !identity.read(installationId)) return nullptr;
    const bool validation = !fields;
    const bool fetch = fields && env->GetArrayLength(fields) == 4;
    if (fields && (!title.read(static_cast<jbyteArray>(env->GetObjectArrayElement(fields, 0))) ||
                   !artist.read(static_cast<jbyteArray>(env->GetObjectArrayElement(fields, 1))) ||
                   !isrc.read(static_cast<jbyteArray>(env->GetObjectArrayElement(fields, 2))) ||
                   (fetch && !album.read(static_cast<jbyteArray>(env->GetObjectArrayElement(fields, 3)))))) {
        return nullptr;
    }

    am_lua_host callbacks{&host, stop, transform, request, score};
    std::unique_ptr<am_lua, decltype(&am_lua_close)> state(
        am_lua_open(&callbacks, identity.value(), validation, 64u << 20), am_lua_close);
    if (!state) {
        raise(env, "Could not create sandboxed Lua state");
        return nullptr;
    }
    am_lua_input input{title.value(), artist.value(), album.value(), isrc.value(), fetch, durationSeconds};
    std::array<char, 1024> error{};
    if (!am_lua_run(state.get(), source.value(), validation ? nullptr : fetch ? "fetch" : "search",
                    &input, error.data(), error.size())) {
        raise(env, error.data());
        return nullptr;
    }
    return readLyrics(env, host, state.get(), fetch ? 9 : 50, validation);
}
