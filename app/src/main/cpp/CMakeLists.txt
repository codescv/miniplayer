cmake_minimum_required(VERSION 3.22.1)

project(miniplayer_amp LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

add_library(miniplayer_amp SHARED
    NamModelEngine.cc
    AmpSignalChain.cc
    AndroidAudioEngine.cc
    DirectUsbAudioEngine.cc
    JniAmpBridge.cc
)

target_include_directories(miniplayer_amp PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})

# Full -O3 DSP even in Debug APKs (__OPTIMIZE__ -> dspOptimized = true).
# NO -ffast-math: -ffinite-math-only would fold std::isfinite() in
# sanitizeSample() to `true` and defeat NaN/Inf audio protection.
# __ANDROID_UNAVAILABLE_SYMBOLS_ARE_WEAK__ + -Werror=unguarded-availability
# lets minSdk 26 builds call API 28/29 AAudio symbols only behind
# __builtin_available() guards.
target_compile_options(miniplayer_amp PRIVATE
    -O3
    -fno-math-errno
    -fno-trapping-math
    -fvisibility=hidden
    -fvisibility-inlines-hidden
    -D__ANDROID_UNAVAILABLE_SYMBOLS_ARE_WEAK__
    -Werror=unguarded-availability
    -Wall
    -Wextra
)

find_library(aaudio-lib aaudio)
find_library(log-lib log)
find_library(android-lib android)

target_link_libraries(miniplayer_amp PRIVATE ${aaudio-lib} ${log-lib} ${android-lib} dl)

# Only JNI entry points are exported; strip unused sections.
target_link_options(miniplayer_amp PRIVATE
    -Wl,--gc-sections
    -Wl,--exclude-libs,ALL
    -Wl,-z,max-page-size=16384
)
