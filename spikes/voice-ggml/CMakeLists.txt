# Voice core step 1 spike (docs/design/m14-voice-core.md): build libwhisper against the ggml that
# our pinned llama.cpp release already ships, so the app carries one ggml, not two.
#
#   SEVO_GGML_INCLUDE  folder with ggml.h, ggml-backend.h, ggml-alloc.h, ggml-cpp.h
#   SEVO_GGML_LIBS     the libraries that provide ggml: on Mac the llama.framework binary from the
#                      llama.xcframework (it exports ggml), on Windows ggml.lib and ggml-base.lib
#                      made by scripts/fetch_llama_windows.py, on Linux libggml and libggml-base
#   SEVO_LLAMA_LIB     libllama (or the framework) so the spike also loads llama in the same process
#   WHISPER_SRC        whisper.cpp checkout at the commit pinned in fetch.py
cmake_minimum_required(VERSION 3.21)
project(sevo_voice_spike C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(SEVO_GGML_INCLUDE "" CACHE PATH "ggml headers")
set(SEVO_GGML_LIBS "" CACHE STRING "libraries providing ggml")
set(SEVO_LLAMA_LIB "" CACHE STRING "libllama")
set(SEVO_LLAMA_INCLUDE "" CACHE PATH "llama.h folder")
set(WHISPER_SRC "" CACHE PATH "whisper.cpp source")

# whisper.cpp builds its own ggml unless a target named ggml already exists.
add_library(ggml INTERFACE IMPORTED GLOBAL)
target_include_directories(ggml INTERFACE ${SEVO_GGML_INCLUDE})
target_link_libraries(ggml INTERFACE ${SEVO_GGML_LIBS})
# The prebuilt libraries are DLLs or shared libraries: import their symbols as such.
target_compile_definitions(ggml INTERFACE GGML_SHARED)

set(BUILD_SHARED_LIBS ON CACHE BOOL "" FORCE)
set(WHISPER_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_SERVER OFF CACHE BOOL "" FORCE)
set(WHISPER_SDL2 OFF CACHE BOOL "" FORCE)
set(WHISPER_CURL OFF CACHE BOOL "" FORCE)
add_subdirectory(${WHISPER_SRC} whisper)

add_executable(voice-spike voice_spike.cpp)
target_include_directories(voice-spike PRIVATE ${SEVO_LLAMA_INCLUDE})
target_compile_definitions(voice-spike PRIVATE LLAMA_SHARED)
target_link_libraries(voice-spike PRIVATE whisper ${SEVO_LLAMA_LIB})
set_target_properties(voice-spike whisper PROPERTIES
    # $<0:> stops multi-config generators (Visual Studio) adding a Release subfolder.
    RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/out$<0:>
    LIBRARY_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/out$<0:>
    ARCHIVE_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/out$<0:>)
