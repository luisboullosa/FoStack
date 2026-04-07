cmake_minimum_required(VERSION 3.21)

project(FocusStackerNative LANGUAGES CXX)

# --- CUVI SDK ----------------------------------------------------------
set(CUVI_ROOT "D:/Development/Tools/cuvi/2.0.2.windows.x64" CACHE PATH "CUVILib install root")

if(NOT EXISTS "${CUVI_ROOT}/include/cuvi.h")
    message(FATAL_ERROR "CUVI SDK not found at ${CUVI_ROOT}.  Set CUVI_ROOT to the directory containing include/ and lib/.")
endif()

add_library(FocusStacker.Native SHARED
    FocusStackEngine.cpp
)

target_compile_features(FocusStacker.Native PRIVATE cxx_std_20)
target_include_directories(FocusStacker.Native PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
target_include_directories(FocusStacker.Native PRIVATE "${CUVI_ROOT}/include")

target_link_libraries(FocusStacker.Native PRIVATE "${CUVI_ROOT}/lib/cuvi64_202.lib")

target_compile_definitions(FocusStacker.Native PRIVATE UNICODE _UNICODE)

set_target_properties(FocusStacker.Native PROPERTIES
    OUTPUT_NAME "FocusStacker.Native"
    WINDOWS_EXPORT_ALL_SYMBOLS OFF
)