#include <gtest/gtest.h>
#include "command/role_manager.hpp"

#include <filesystem>
#include <fstream>

using namespace sdr;

namespace {

TEST(RoleManagerTest, IsValidRole) {
    EXPECT_TRUE(RoleManager::isValidRole("leader"));
    EXPECT_TRUE(RoleManager::isValidRole("follower"));

    EXPECT_FALSE(RoleManager::isValidRole(""));
    EXPECT_FALSE(RoleManager::isValidRole("boss"));
    EXPECT_FALSE(RoleManager::isValidRole("Leader"));
}

TEST(RoleManagerTest, RoleToBatctlMode) {
    EXPECT_EQ(RoleManager::roleToBatctlMode("leader"), "server");
    EXPECT_EQ(RoleManager::roleToBatctlMode("follower"), "client");
    EXPECT_EQ(RoleManager::roleToBatctlMode(""), "");
    EXPECT_EQ(RoleManager::roleToBatctlMode("invalid"), "");
}

TEST(RoleManagerTest, ApplyInvalidRoleReturnsError) {
    RoleManager mgr;
    auto result = mgr.applyRole("boss");

    EXPECT_FALSE(result.success);
    EXPECT_FALSE(result.error.empty());
}

TEST(RoleManagerTest, PersistAndLoadRole) {
    auto tmp = std::filesystem::temp_directory_path() / "role_manager_test.json";

    // Write initial config without role
    {
        std::ofstream out(tmp);
        out << R"({"client":{"drone_id":"test-01"}})";
    }

    RoleManager mgr("/usr/sbin/batctl", "bat0", tmp.string());

    // No role in config yet
    EXPECT_EQ(mgr.loadPersistedRole(), "");

    // Manually write role into JSON
    {
        std::ofstream out(tmp);
        out << R"({"client":{"drone_id":"test-01","role":"leader"}})";
    }

    EXPECT_EQ(mgr.loadPersistedRole(), "leader");
    EXPECT_EQ(mgr.currentRole(), "leader");

    std::filesystem::remove(tmp);
}

TEST(RoleManagerTest, LoadFromEmptyConfigReturnsEmpty) {
    auto tmp = std::filesystem::temp_directory_path() / "role_manager_empty.json";

    {
        std::ofstream out(tmp);
        out << "{}";
    }

    RoleManager mgr("/usr/sbin/batctl", "bat0", tmp.string());
    EXPECT_EQ(mgr.loadPersistedRole(), "");

    std::filesystem::remove(tmp);
}

TEST(RoleManagerTest, LoadFromMissingFileReturnsEmpty) {
    RoleManager mgr("/usr/sbin/batctl", "bat0", "/tmp/nonexistent_role_config_xyz.json");
    EXPECT_EQ(mgr.loadPersistedRole(), "");
}

}  // namespace
