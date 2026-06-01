# CompilerOptions.cmake
# Common compiler and linker settings

# ---------------------------------------------------------
# Compiler Warnings
# ---------------------------------------------------------
if(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
    add_compile_options(
        -Wall
        -Wextra
        -Wpedantic
        -Wno-unused-parameter
    )

    # Additional warnings for Debug builds
    if(CMAKE_BUILD_TYPE STREQUAL "Debug")
        add_compile_options(
            -Wconversion
            -Wsign-conversion
        )
    endif()
endif()

# ---------------------------------------------------------
# Sanitizers (Debug only)
# ---------------------------------------------------------
if(ENABLE_SANITIZERS AND CMAKE_BUILD_TYPE STREQUAL "Debug")
    if(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
        add_compile_options(-fsanitize=address,undefined -fno-omit-frame-pointer)
        add_link_options(-fsanitize=address,undefined)
        message(STATUS "Sanitizers enabled: AddressSanitizer, UndefinedBehaviorSanitizer")
    endif()
endif()

# ---------------------------------------------------------
# Release optimizations
# ---------------------------------------------------------
if(CMAKE_BUILD_TYPE STREQUAL "Release")
    if(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
        add_compile_options(-O3 -DNDEBUG)
    endif()
endif()

# ---------------------------------------------------------
# Position Independent Code (for shared libraries)
# ---------------------------------------------------------
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
