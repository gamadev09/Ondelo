# Desktop (Linux/macOS/Windows JVM) build of libbitchord_analysis, the same
# analyzer + JNI sources the Android app builds in app/src/main/cpp, minus the
# Android-only log library and 16KB page alignment.
cmake_minimum_required(VERSION 3.18)
project(bitchord_analysis LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

get_filename_component(SONORA_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../.." ABSOLUTE)
set(NATIVE_DIR "${SONORA_ROOT}/native")
set(JNI_SRC_DIR "${SONORA_ROOT}/app/src/main/cpp")

find_package(JNI REQUIRED)

add_library(bitchord_analysis SHARED
    ${NATIVE_DIR}/analyzer/audio_analysis.cpp
    ${NATIVE_DIR}/analyzer/tempo_analysis.cpp
    ${NATIVE_DIR}/analyzer/resampler.cpp
    ${NATIVE_DIR}/analyzer/mel_spectrogram.cpp
    ${NATIVE_DIR}/analyzer/vocal_spectrogram.cpp
    ${JNI_SRC_DIR}/jni/analysis_jni.cpp
    ${JNI_SRC_DIR}/jni/mel_jni.cpp
    ${JNI_SRC_DIR}/jni/vocal_jni.cpp
)

target_include_directories(bitchord_analysis PRIVATE
    ${JNI_SRC_DIR}
    ${NATIVE_DIR}
    ${JNI_INCLUDE_DIRS}
)

# Same as Android: no -ffast-math, the analyzer is tuned against exact IEEE behaviour.
target_compile_options(bitchord_analysis PRIVATE -O3 -fvisibility=hidden)
