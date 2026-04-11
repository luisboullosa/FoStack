cmake_minimum_required(VERSION 3.21)

set(FS_BACKEND "CUSTOM" CACHE STRING "Backend engine: CUVI or CUSTOM")
set_property(CACHE FS_BACKEND PROPERTY STRINGS CUVI CUSTOM)

# -----------------------------------------------------------------------
if(FS_BACKEND STREQUAL "CUVI")
# --- CUVI backend ------------------------------------------------------
    project(FocusStackerNative LANGUAGES CXX)

    if(NOT DEFINED CUVI_ROOT OR "${CUVI_ROOT}" STREQUAL "")
        if(DEFINED ENV{CUVI_ROOT} AND NOT "$ENV{CUVI_ROOT}" STREQUAL "")
            set(CUVI_ROOT "$ENV{CUVI_ROOT}" CACHE PATH "CUVILib install root" FORCE)
        else()
            set(CUVI_ROOT "" CACHE PATH "CUVILib install root")
        endif()
    endif()

    if(NOT EXISTS "${CUVI_ROOT}/include/cuvi.h")
        message(FATAL_ERROR "CUVI SDK not found. Set CUVI_ROOT to the CUVI SDK install root.")
    endif()

    add_library(FocusStacker.Native SHARED
        FocusStackEngine.cpp
    )

    target_compile_features(FocusStacker.Native PRIVATE cxx_std_20)
    target_include_directories(FocusStacker.Native PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
    target_include_directories(FocusStacker.Native PRIVATE "${CUVI_ROOT}/include")
    target_link_libraries(FocusStacker.Native PRIVATE "${CUVI_ROOT}/lib/cuvi64_202.lib")

else()
# --- CUSTOM backend (NPP + CUDA + WIC) --------------------------------
    project(FocusStackerNative LANGUAGES CXX CUDA)

    find_package(CUDAToolkit REQUIRED)

    add_library(FocusStacker.Native SHARED
        FocusStackEngine_Custom.cpp
        ImageIO.cpp
        GpuPipeline.cu
    )

    target_compile_features(FocusStacker.Native PRIVATE cxx_std_20)
    set_target_properties(FocusStacker.Native PROPERTIES CUDA_STANDARD 20)
    target_include_directories(FocusStacker.Native PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})

    target_link_libraries(FocusStacker.Native PRIVATE
        CUDA::cudart
        CUDA::nppc
        CUDA::nppial         # arithmetic and logical (Add, Sub)
        CUDA::nppif          # filtering (Gaussian)
        CUDA::nppig          # geometry transforms (resize, warpAffine)
        CUDA::nppicc         # color conversion (RGBToGray)
        CUDA::nppidei        # data exchange and initialization
        CUDA::nppist         # statistical operations
        windowscodecs.lib    # WIC for image I/O
        ole32.lib            # COM
    )
endif()

target_compile_definitions(FocusStacker.Native PRIVATE UNICODE _UNICODE)

set_target_properties(FocusStacker.Native PROPERTIES
    OUTPUT_NAME "FocusStacker.Native"
    WINDOWS_EXPORT_ALL_SYMBOLS OFF
)