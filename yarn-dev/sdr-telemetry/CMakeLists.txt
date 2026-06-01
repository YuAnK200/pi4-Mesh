cmake_minimum_required(VERSION 3.14)
project(sdr-telemetry VERSION 1.0.0 LANGUAGES C CXX)

# ---------------------------------------------------------
# Options
# ---------------------------------------------------------
option(BUILD_TESTING "Build tests" ON)
option(BUILD_SERVER "Build SDR Server" ON)
option(BUILD_CLIENT "Build SDR Client" ON)
option(ENABLE_SANITIZERS "Enable AddressSanitizer and UBSan" OFF)

# ---------------------------------------------------------
# C++ Standard
# ---------------------------------------------------------
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

# ---------------------------------------------------------
# Output directories
# ---------------------------------------------------------
set(CMAKE_RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/bin)
set(CMAKE_LIBRARY_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/lib)
set(CMAKE_ARCHIVE_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/lib)

# ---------------------------------------------------------
# Compiler Options
# ---------------------------------------------------------
include(cmake/CompilerOptions.cmake)

# ---------------------------------------------------------
# Third-party: KCP
# ---------------------------------------------------------
add_library(kcp STATIC
    third_party/kcp/ikcp.c
)
target_include_directories(kcp PUBLIC
    ${CMAKE_SOURCE_DIR}/third_party/kcp
)

# ---------------------------------------------------------
# Third-party: nlohmann/json (header-only)
# ---------------------------------------------------------
add_library(nlohmann_json INTERFACE)
target_include_directories(nlohmann_json INTERFACE
    ${CMAKE_SOURCE_DIR}/third_party
)

# ---------------------------------------------------------

# Third-party: libzstd (compression for KCP wire payloads)
#   apt: libzstd-dev   (Dockerfile.cross-arm64 must also install it)
# ---------------------------------------------------------
find_package(PkgConfig REQUIRED)
pkg_check_modules(ZSTD REQUIRED libzstd)
add_library(zstd_iface INTERFACE)
target_include_directories(zstd_iface INTERFACE ${ZSTD_INCLUDE_DIRS})
target_link_libraries(zstd_iface INTERFACE ${ZSTD_LIBRARIES})
target_link_directories(zstd_iface INTERFACE ${ZSTD_LIBRARY_DIRS})

# ---------------------------------------------------------
# Common Library
# ---------------------------------------------------------
add_library(sdr_common STATIC
    src/common/config.cpp
)
target_include_directories(sdr_common PUBLIC
    ${CMAKE_SOURCE_DIR}/src
)
target_link_libraries(sdr_common PUBLIC nlohmann_json spdlog::spdlog)

# ---------------------------------------------------------
# Net Utils Library
# ---------------------------------------------------------
add_library(sdr_net_utils STATIC
    src/common/net_utils.cpp
)
target_include_directories(sdr_net_utils PUBLIC
    ${CMAKE_SOURCE_DIR}/src
)

# ---------------------------------------------------------
# Message Protocol Library
# ---------------------------------------------------------
add_library(sdr_message STATIC
    src/common/message.cpp
)
target_include_directories(sdr_message PUBLIC
    ${CMAKE_SOURCE_DIR}/src
)

target_link_libraries(sdr_message PUBLIC nlohmann_json spdlog::spdlog zstd_iface)

# ---------------------------------------------------------
# KCP Wrapper Library
# ---------------------------------------------------------
add_library(sdr_kcp STATIC
    src/kcp/kcp_wrapper.cpp
)
target_include_directories(sdr_kcp PUBLIC
    ${CMAKE_SOURCE_DIR}/src
    ${CMAKE_SOURCE_DIR}/third_party/kcp
)
target_link_libraries(sdr_kcp PUBLIC kcp sdr_common)

# ---------------------------------------------------------
# KCP Server Library
# ---------------------------------------------------------
add_library(sdr_kcp_server STATIC
    src/kcp/kcp_server.cpp
)
target_include_directories(sdr_kcp_server PUBLIC
    ${CMAKE_SOURCE_DIR}/src
    ${CMAKE_SOURCE_DIR}/third_party/kcp
)
target_link_libraries(sdr_kcp_server PUBLIC kcp sdr_common)

# ---------------------------------------------------------
# Command Executor Library
# ---------------------------------------------------------
add_library(sdr_command STATIC
    src/command/command_executor.cpp
    src/command/role_manager.cpp
)
target_include_directories(sdr_command PUBLIC
    ${CMAKE_SOURCE_DIR}/src
)
target_link_libraries(sdr_command PUBLIC nlohmann_json spdlog::spdlog)

# ---------------------------------------------------------
# Batman Collector Library
# ---------------------------------------------------------
add_library(sdr_batman STATIC
    src/batman/batman_collector.cpp
)
target_include_directories(sdr_batman PUBLIC
    ${CMAKE_SOURCE_DIR}/src
)
target_link_libraries(sdr_batman PUBLIC nlohmann_json spdlog::spdlog)

# ---------------------------------------------------------
# Net Stats Collector Library
# ---------------------------------------------------------
add_library(sdr_netstats STATIC
    src/netstats/net_stats_collector.cpp
)
target_include_directories(sdr_netstats PUBLIC
    ${CMAKE_SOURCE_DIR}/src
)
target_link_libraries(sdr_netstats PUBLIC nlohmann_json)

# ---------------------------------------------------------
# WiFi Stats Collector Library (RSSI via iw)
# ---------------------------------------------------------
add_library(sdr_wifi STATIC
    src/wifi/wifi_stats_collector.cpp
)
target_include_directories(sdr_wifi PUBLIC
    ${CMAKE_SOURCE_DIR}/src
)
target_link_libraries(sdr_wifi PUBLIC nlohmann_json spdlog::spdlog sdr_batman)

# ---------------------------------------------------------

# FC Telemetry Collector Library (GPS / battery via JSON over UDP)
# ---------------------------------------------------------
add_library(sdr_fc STATIC
    src/fc/fc_telemetry_collector.cpp
)
target_include_directories(sdr_fc PUBLIC
    ${CMAKE_SOURCE_DIR}/src
)
target_link_libraries(sdr_fc PUBLIC nlohmann_json spdlog::spdlog)

# ---------------------------------------------------------
# Third-party: spdlog (system or FetchContent fallback)
# ---------------------------------------------------------
find_package(spdlog QUIET)
if(NOT spdlog_FOUND)
    message(STATUS "spdlog not found on system, fetching via FetchContent...")
    include(FetchContent)
    FetchContent_Declare(
        spdlog
        GIT_REPOSITORY https://github.com/gabime/spdlog.git
        GIT_TAG v1.12.0
    )
    FetchContent_MakeAvailable(spdlog)
endif()

# ---------------------------------------------------------
# ZMQ dependency (for server/gateway)
# ---------------------------------------------------------
if(BUILD_SERVER)
    find_package(PkgConfig REQUIRED)
    pkg_check_modules(ZMQ REQUIRED libzmq)
endif()

# ---------------------------------------------------------
# Server (Gateway) Executable
# ---------------------------------------------------------
if(BUILD_SERVER)
    add_executable(sdr_server
        src/server/main.cpp
    )
    target_link_libraries(sdr_server PRIVATE
        sdr_kcp_server sdr_common sdr_message sdr_net_utils
        ${ZMQ_LIBRARIES}
    )
    target_include_directories(sdr_server PRIVATE
        ${ZMQ_INCLUDE_DIRS}
        ${CMAKE_SOURCE_DIR}/third_party
    )
endif()

# ---------------------------------------------------------
# Client Executable
# ---------------------------------------------------------
if(BUILD_CLIENT)
    add_executable(sdr_client
        src/client/main.cpp
    )
    target_link_libraries(sdr_client PRIVATE

        sdr_kcp sdr_common sdr_batman sdr_netstats sdr_wifi sdr_fc sdr_command sdr_message sdr_net_utils
    )
endif()

# ---------------------------------------------------------
# Mock Client (for testing without real drones)
# ---------------------------------------------------------
add_executable(mock_client
    src/mock_client/main.cpp
)
target_link_libraries(mock_client PRIVATE
    sdr_kcp sdr_common sdr_message spdlog::spdlog
)

# ---------------------------------------------------------

# Fake FC Sender (C++ port of scripts/fake_fc_sender.py)
#   Standalone tool — sends synthetic GPS/Battery JSON over UDP at the
#   sdr-client FC telemetry port (default 127.0.0.1:20000). Deployed to
#   drones via scripts/deploy_all.sh for on-target e2e validation.
# ---------------------------------------------------------
add_executable(fake_fc_sender
    src/fc/fake_fc_sender_main.cpp
)
target_link_libraries(fake_fc_sender PRIVATE
    nlohmann_json
)

# ---------------------------------------------------------
# Testing
# ---------------------------------------------------------
if(BUILD_TESTING)
    enable_testing()
    add_subdirectory(tests)
endif()

# ---------------------------------------------------------
# Install
# ---------------------------------------------------------
if(BUILD_SERVER)
    install(TARGETS sdr_server RUNTIME DESTINATION bin)
endif()

if(BUILD_CLIENT)
    install(TARGETS sdr_client RUNTIME DESTINATION bin)
endif()


install(TARGETS fake_fc_sender RUNTIME DESTINATION bin)

install(DIRECTORY configs/
    DESTINATION etc/sdr-telemetry
    FILES_MATCHING PATTERN "*.json"
)

# ---------------------------------------------------------
# Summary
# ---------------------------------------------------------
message(STATUS "")
message(STATUS "=== SDR Telemetry Build Configuration ===")
message(STATUS "  Version:        ${PROJECT_VERSION}")
message(STATUS "  C++ Standard:   ${CMAKE_CXX_STANDARD}")
message(STATUS "  Build Type:     ${CMAKE_BUILD_TYPE}")
message(STATUS "  Build Server:   ${BUILD_SERVER}")
message(STATUS "  Build Client:   ${BUILD_CLIENT}")
message(STATUS "  Build Tests:    ${BUILD_TESTING}")
message(STATUS "  Sanitizers:     ${ENABLE_SANITIZERS}")
message(STATUS "==========================================")
message(STATUS "")
