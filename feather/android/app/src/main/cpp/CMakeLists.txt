cmake_minimum_required(VERSION 3.22.1)
project(feather_extract LANGUAGES C)

add_library(feather_extract SHARED
    zstddeclib.c
    feather_extract.c
    feather_extract_jni.c
    feather_crypto.c
)

target_compile_features(feather_extract PRIVATE c_std_11)

target_compile_definitions(feather_extract PRIVATE
    _GNU_SOURCE
    _FILE_OFFSET_BITS=64
    ZSTD_DISABLE_ASM=1
    ZSTDLIB_VISIBLE=
    ZSTDERRORLIB_VISIBLE=
)

target_compile_options(feather_extract PRIVATE
    -O3
    -flto
    -fvisibility=hidden
    -ffunction-sections
    -fdata-sections
    -fno-asynchronous-unwind-tables
    -fno-unwind-tables
)

set_source_files_properties(
    zstddeclib.c
    PROPERTIES COMPILE_DEFINITIONS "HUF_FORCE_DECOMPRESS_X1=1"
)

set_source_files_properties(
    feather_extract.c
    feather_crypto.c
    PROPERTIES COMPILE_OPTIONS "-Wall;-Wextra;-Werror"
)

set_source_files_properties(
    feather_extract_jni.c
    PROPERTIES COMPILE_OPTIONS "-Wall;-Wextra;-Werror;-Oz"
)

target_link_options(feather_extract PRIVATE
    -flto
    -Wl,--gc-sections
    -Wl,--as-needed
    -Wl,--strip-all
    -Wl,--hash-style=gnu
    -Wl,-z,max-page-size=16384
    -Wl,-z,common-page-size=16384
)

if(ANDROID)
    target_link_options(feather_extract PRIVATE -Wl,--icf=all)
    target_link_libraries(feather_extract PRIVATE c)
else()
    find_package(Threads REQUIRED)
    target_link_libraries(feather_extract PRIVATE Threads::Threads c)
endif()
