# Tests CMakeLists.txt

# ---------------------------------------------------------
# GoogleTest
# ---------------------------------------------------------
include(FetchContent)

FetchContent_Declare(
    googletest
    GIT_REPOSITORY https://github.com/google/googletest.git
    GIT_TAG v1.14.0
)

# For Windows: Prevent overriding the parent project's compiler/linker settings
set(gtest_force_shared_crt ON CACHE BOOL "" FORCE)

FetchContent_MakeAvailable(googletest)

include(GoogleTest)

# ---------------------------------------------------------
# Unit Tests
# ---------------------------------------------------------
add_executable(unit_tests
    unit/kcp_wrapper_test.cpp
    unit/message_test.cpp
    unit/command_executor_test.cpp
    unit/kcp_server_test.cpp
    unit/net_utils_test.cpp
    unit/net_stats_collector_test.cpp
    unit/role_manager_test.cpp

    unit/fc_telemetry_collector_test.cpp
)
target_link_libraries(unit_tests PRIVATE
    sdr_kcp
    sdr_kcp_server
    sdr_common
    sdr_message
    sdr_command
    sdr_net_utils
    sdr_netstats

    sdr_fc
    GTest::gtest_main
)
gtest_discover_tests(unit_tests)

# ---------------------------------------------------------
# Integration Tests
# ---------------------------------------------------------
add_executable(integration_tests
    integration/echo_test.cpp
)
target_link_libraries(integration_tests PRIVATE
    sdr_kcp
    sdr_common
    GTest::gtest_main
)
gtest_discover_tests(integration_tests)
