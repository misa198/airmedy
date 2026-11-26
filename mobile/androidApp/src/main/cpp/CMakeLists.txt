cmake_minimum_required(VERSION 3.22.1)
project(airmedy_player LANGUAGES C CXX)

get_filename_component(REPO_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../../../../.." ABSOLUTE)
set(NATIVE_LUA "${REPO_ROOT}/Packages/NativeLua/Sources/NativeLua")
set(LUA_ROOT "${NATIVE_LUA}")
if(NOT EXISTS "${LUA_ROOT}/lua/lapi.c")
    set(LUA_ROOT "${CMAKE_CURRENT_BINARY_DIR}")
    if(NOT EXISTS "${LUA_ROOT}/lua/lapi.c")
        execute_process(
            COMMAND bash "${REPO_ROOT}/scripts/fetch-lua.sh" "${LUA_ROOT}/lua"
            COMMAND_ERROR_IS_FATAL ANY
        )
    endif()
endif()
file(GLOB LUA_SOURCES CONFIGURE_DEPENDS "${LUA_ROOT}/lua/*.c")
add_library(airmedy_lyrics SHARED lyrics_plugin_jni.cpp "${NATIVE_LUA}/NativeLua.c" ${LUA_SOURCES})
target_include_directories(airmedy_lyrics PRIVATE "${NATIVE_LUA}/include" "${LUA_ROOT}")
if(NOT ANDROID)
    find_package(JNI REQUIRED)
    target_include_directories(airmedy_lyrics PRIVATE ${JNI_INCLUDE_DIRS})
    return()
endif()
target_compile_options(airmedy_lyrics PRIVATE -Oz -ffunction-sections -fdata-sections -fvisibility=hidden)
target_link_options(airmedy_lyrics PRIVATE -Wl,--gc-sections -Wl,-z,max-page-size=16384)
target_link_libraries(airmedy_lyrics m)

set(FFMPEG_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../jniLibs/${ANDROID_ABI}")
set(FFMPEG_INCLUDE "${CMAKE_CURRENT_SOURCE_DIR}/../../../build/ffmpeg/include")

if(NOT EXISTS "${FFMPEG_INCLUDE}/libavcodec/avcodec.h")
    message(FATAL_ERROR "FFmpeg artifacts are missing. Run: bash scripts/build-ffmpeg-android.sh ${ANDROID_ABI}")
endif()

foreach(library avutil swresample avcodec avformat)
    add_library(${library} SHARED IMPORTED)
    set_target_properties(${library} PROPERTIES IMPORTED_LOCATION "${FFMPEG_ROOT}/lib${library}.so")
endforeach()

add_library(airmedy_player SHARED ffmpeg_player.cpp)
target_include_directories(airmedy_player PRIVATE "${FFMPEG_INCLUDE}")
target_compile_options(airmedy_player PRIVATE -Oz -ffunction-sections -fdata-sections)
target_link_options(airmedy_player PRIVATE -Wl,--gc-sections -Wl,-z,max-page-size=16384)
target_link_libraries(airmedy_player avformat avcodec swresample avutil aaudio android log)
