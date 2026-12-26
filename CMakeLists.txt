cmake_minimum_required(VERSION 3.24)
project(zsd_lf_service C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_C_STANDARD 11)

# Backend variant to build:
#   cpu -> CPU-only runtime folder (no ggml-cuda.dll / CUDA runtime DLLs staged)
#   gpu -> CUDA runtime folder (ggml-cuda.dll + CUDA runtime DLLs staged; auto-falls back to CPU)
set(ZSDCPP_BACKEND "cpu" CACHE STRING "Backend variant to build: cpu or gpu")
set_property(CACHE ZSDCPP_BACKEND PROPERTY STRINGS cpu gpu)
string(TOLOWER "${ZSDCPP_BACKEND}" ZSDCPP_BACKEND)

# Prebuilt stable-diffusion.cpp runtime (commit 9496c7b) used for linking + staging.
# Layout expected in SD_RUNTIME_DIR:
#   stable-diffusion.dll, ggml.dll, ggml-base.dll, ggml-cpu-*.dll, ggml-cuda.dll (gpu),
#   libwebp*.dll, libsharpyuv.dll, webm.dll
set(SD_RUNTIME_DIR "$ENV{ZSDCPP_SD_RUNTIME}" CACHE PATH "Directory holding stable-diffusion.dll and its ggml/WebP runtime DLLs (or set ZSDCPP_SD_RUNTIME)")
set(SD_LIB "${CMAKE_CURRENT_SOURCE_DIR}/third_party/sd/stable-diffusion.lib"
    CACHE FILEPATH "Import library generated from stable-diffusion.def (scripts/gen_import_lib.ps1)")
set(LINGOFUSE_BIN_DIR "$ENV{ZSDCPP_LINGOFUSE_BIN}" CACHE PATH "Directory containing LingoFuse64.dll, z_ipc_64.dll, mimalloc64.dll, mimalloc-redirect.dll (or set ZSDCPP_LINGOFUSE_BIN)")
set(CUDA_BIN_DIR "$ENV{ZSDCPP_CUDA_BIN}" CACHE PATH "CUDA runtime DLL directory (gpu variant staging; or set ZSDCPP_CUDA_BIN)")

if(NOT EXISTS "${SD_LIB}")
  message(FATAL_ERROR "stable-diffusion import library not found: ${SD_LIB}. Run scripts/gen_import_lib.ps1 first.")
endif()

add_executable(zsd_lf_service
  src/zsd_lf_service.cpp
  LF/LingoFuse.c)

target_include_directories(zsd_lf_service PRIVATE
  ${CMAKE_CURRENT_SOURCE_DIR}/LF
  ${CMAKE_CURRENT_SOURCE_DIR}/third_party/stable-diffusion.cpp/include
  ${CMAKE_CURRENT_SOURCE_DIR}/third_party/stb)

target_compile_definitions(zsd_lf_service PRIVATE
  _CRT_SECURE_NO_WARNINGS
  NOMINMAX
  WIN32_LEAN_AND_MEAN
  SD_BUILD_SHARED_LIB)

if(ZSDCPP_BACKEND STREQUAL "gpu")
  target_compile_definitions(zsd_lf_service PRIVATE
    ZSDCPP_GPU_BUILD=1
    ZSDCPP_BACKEND_NAME="gpu")
else()
  target_compile_definitions(zsd_lf_service PRIVATE
    ZSDCPP_BACKEND_NAME="cpu")
endif()

if(MSVC)
  target_compile_options(zsd_lf_service PRIVATE
    $<$<COMPILE_LANGUAGE:CXX>:/utf-8 /EHsc /W3 /O2 /MP>
    $<$<COMPILE_LANGUAGE:C>:/W3 /O2 /MP>)
endif()

target_link_libraries(zsd_lf_service PRIVATE "${SD_LIB}")

# ---- runtime staging -------------------------------------------------------
set(SD_COMMON_DLLS
  stable-diffusion.dll ggml.dll ggml-base.dll
  ggml-cpu-x64.dll ggml-cpu-sse42.dll ggml-cpu-sandybridge.dll ggml-cpu-haswell.dll
  ggml-cpu-cannonlake.dll ggml-cpu-skylakex.dll ggml-cpu-icelake.dll ggml-cpu-alderlake.dll
  ggml-cpu-cascadelake.dll
  libwebp.dll libwebpdemux.dll libwebpmux.dll libsharpyuv.dll webm.dll)

foreach(dll ${SD_COMMON_DLLS})
  if(EXISTS "${SD_RUNTIME_DIR}/${dll}")
    add_custom_command(TARGET zsd_lf_service POST_BUILD
      COMMAND ${CMAKE_COMMAND} -E copy_if_different "${SD_RUNTIME_DIR}/${dll}" "$<TARGET_FILE_DIR:zsd_lf_service>"
      COMMENT "Staging ${dll}")
  else()
    message(WARNING "stable-diffusion runtime DLL not found: ${SD_RUNTIME_DIR}/${dll}")
  endif()
endforeach()

if(ZSDCPP_BACKEND STREQUAL "gpu")
  if(EXISTS "${SD_RUNTIME_DIR}/ggml-cuda.dll")
    add_custom_command(TARGET zsd_lf_service POST_BUILD
      COMMAND ${CMAKE_COMMAND} -E copy_if_different "${SD_RUNTIME_DIR}/ggml-cuda.dll" "$<TARGET_FILE_DIR:zsd_lf_service>"
      COMMENT "Staging ggml-cuda.dll")
  else()
    message(WARNING "gpu variant selected but ${SD_RUNTIME_DIR}/ggml-cuda.dll is missing")
  endif()
  foreach(cuda_dll cudart64_12.dll cublas64_12.dll cublasLt64_12.dll)
    if(EXISTS "${CUDA_BIN_DIR}/${cuda_dll}")
      add_custom_command(TARGET zsd_lf_service POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E copy_if_different "${CUDA_BIN_DIR}/${cuda_dll}" "$<TARGET_FILE_DIR:zsd_lf_service>"
        COMMENT "Staging ${cuda_dll}")
    else()
      message(WARNING "CUDA runtime DLL not found (copy it manually for the gpu variant): ${CUDA_BIN_DIR}/${cuda_dll}")
    endif()
  endforeach()
endif()

foreach(lf_dll LingoFuse64.dll z_ipc_64.dll mimalloc64.dll mimalloc-redirect.dll)
  if(EXISTS "${LINGOFUSE_BIN_DIR}/${lf_dll}")
    add_custom_command(TARGET zsd_lf_service POST_BUILD
      COMMAND ${CMAKE_COMMAND} -E copy_if_different "${LINGOFUSE_BIN_DIR}/${lf_dll}" "$<TARGET_FILE_DIR:zsd_lf_service>"
      COMMENT "Staging LingoFuse runtime ${lf_dll}")
  else()
    message(WARNING "LingoFuse runtime DLL not found (copy it manually to the output directory): ${LINGOFUSE_BIN_DIR}/${lf_dll}")
  endif()
endforeach()