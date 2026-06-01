#include <gtest/gtest.h>
#include "common/message.hpp"

using namespace sdr;

namespace {

TEST(MessageTest, SerializeDeserializeRoundTrip) {
    Message msg;
    msg.type = MessageType::CMD_REQUEST;
    msg.id = "test_123";
    msg.target = "10.0.0.101";
    msg.source = "gateway";
    msg.payload = {{"command", "echo hello"}, {"timeout_ms", 5000}};

    std::string serialized = msg.serialize();
    auto result = Message::deserialize(serialized);

    ASSERT_TRUE(result.has_value());
    EXPECT_EQ(result->type, MessageType::CMD_REQUEST);
    EXPECT_EQ(result->id, "test_123");
    EXPECT_EQ(result->target, "10.0.0.101");
    EXPECT_EQ(result->source, "gateway");
    EXPECT_EQ(result->payload["command"], "echo hello");
    EXPECT_EQ(result->payload["timeout_ms"], 5000);
}

TEST(MessageTest, AllMessageTypes) {
    for (auto type : {MessageType::TELEMETRY, MessageType::CMD_REQUEST,
                      MessageType::CMD_RESPONSE, MessageType::REGISTER,
                      MessageType::REGISTER_ACK}) {
        Message msg;
        msg.type = type;
        msg.id = "id_" + std::to_string(static_cast<int>(type));
        msg.payload = {{"key", "value"}};

        auto result = Message::deserialize(msg.serialize());
        ASSERT_TRUE(result.has_value());
        EXPECT_EQ(result->type, type);
        EXPECT_EQ(result->id, msg.id);
    }
}

TEST(MessageTest, DeserializeMalformedReturnsNullopt) {
    EXPECT_FALSE(Message::deserialize("not json").has_value());
    EXPECT_FALSE(Message::deserialize("").has_value());
    EXPECT_FALSE(Message::deserialize("{}").has_value());  // no type field
    EXPECT_FALSE(Message::deserialize("{\"broken").has_value());
}

TEST(MessageTest, RegisterPayload) {
    Message msg;
    msg.type = MessageType::REGISTER;
    msg.payload = {
        {"drone_id", "drone-01"},
        {"ip", "10.0.0.101"},
        {"hostname", "sdr-node-1"}
    };

    auto result = Message::deserialize(msg.serialize());
    ASSERT_TRUE(result.has_value());
    EXPECT_EQ(result->payload["drone_id"], "drone-01");
    EXPECT_EQ(result->payload["ip"], "10.0.0.101");
    EXPECT_EQ(result->payload["hostname"], "sdr-node-1");
}

TEST(MessageTest, EmptyFieldsHandledGracefully) {
    Message msg;
    msg.type = MessageType::TELEMETRY;
    // id, target, source left empty

    auto result = Message::deserialize(msg.serialize());
    ASSERT_TRUE(result.has_value());
    EXPECT_EQ(result->id, "");
    EXPECT_EQ(result->target, "");
    EXPECT_EQ(result->source, "");
}


// ----- MessagePack wire format -----

TEST(MessageTest, MsgpackRoundTrip) {
    Message msg;
    msg.type = MessageType::TELEMETRY;
    msg.id = "abc";
    msg.target = "10.0.0.101";
    msg.source = "drone-01";
    msg.payload = {
        {"originators", nlohmann::json::array({
            {{"mac", "aa:bb:cc:dd:ee:01"}, {"last_seen_ms", 120}, {"tq", 245}},
            {{"mac", "aa:bb:cc:dd:ee:02"}, {"last_seen_ms", 80},  {"tq", 200}}
        })},
        {"net_stats", nlohmann::json::array({
            {{"iface", "mesh0"}, {"tx_bytes", 1234567}, {"rx_bytes", 7654321}}
        })}
    };

    std::string wire = msg.serialize(WireFormat::MSGPACK);
    ASSERT_FALSE(wire.empty());
    EXPECT_EQ(static_cast<uint8_t>(wire[0]), MSGPACK_MAGIC);

    auto result = Message::deserialize(wire);
    ASSERT_TRUE(result.has_value());
    EXPECT_EQ(result->type, MessageType::TELEMETRY);
    EXPECT_EQ(result->id, "abc");
    EXPECT_EQ(result->target, "10.0.0.101");
    EXPECT_EQ(result->source, "drone-01");
    EXPECT_EQ(result->payload, msg.payload);
}

TEST(MessageTest, MsgpackIsDefaultFormat) {
    Message msg;
    msg.type = MessageType::CMD_REQUEST;
    msg.id = "x";
    auto wire = msg.serialize();  // default
    ASSERT_FALSE(wire.empty());
    EXPECT_EQ(static_cast<uint8_t>(wire[0]), MSGPACK_MAGIC);
}

TEST(MessageTest, JsonAndMsgpackBothDeserializable) {
    Message msg;
    msg.type = MessageType::REGISTER;
    msg.id = "r1";
    msg.target = "10.0.0.101";
    msg.source = "drone-01";
    msg.payload = {{"drone_id", "drone-01"}, {"ip", "10.0.0.101"}};

    auto j = msg.serialize(WireFormat::JSON);
    auto m = msg.serialize(WireFormat::MSGPACK);

    auto from_json = Message::deserialize(j);
    auto from_mp   = Message::deserialize(m);
    ASSERT_TRUE(from_json.has_value());
    ASSERT_TRUE(from_mp.has_value());

    EXPECT_EQ(from_json->payload, from_mp->payload);
    EXPECT_EQ(from_json->id,      from_mp->id);
    EXPECT_EQ(from_json->target,  from_mp->target);
}

TEST(MessageTest, MsgpackSmallerThanJsonForRealisticTelemetry) {
    Message msg;
    msg.type = MessageType::TELEMETRY;
    msg.id = "t-1234567890";
    msg.target = "10.0.0.101";
    msg.source = "drone-01";

    nlohmann::json originators = nlohmann::json::array();
    for (int i = 0; i < 12; ++i) {
        originators.push_back({
            {"mac", "aa:bb:cc:dd:ee:" + std::to_string(i)},
            {"last_seen_ms", 100 + i},
            {"tq", 200 + i},
            {"next_hop", "aa:bb:cc:dd:ee:01"},
            {"router_iface", "mesh0"}
        });
    }
    nlohmann::json neighbors = nlohmann::json::array();
    for (int i = 0; i < 8; ++i) {
        neighbors.push_back({
            {"mac", "aa:bb:cc:dd:ee:" + std::to_string(i)},
            {"last_seen_ms", 50 + i},
            {"iface", "mesh0"}
        });
    }
    msg.payload = {
        {"mesh_iface", "mesh0"},
        {"timestamp_ms", 1715000000000},
        {"drone_id", "drone-01"},
        {"role", "follower"},
        {"originators", originators},
        {"neighbors", neighbors},
        {"net_stats", {
            {{"iface", "mesh0"}, {"tx_bytes", 12345678}, {"rx_bytes", 87654321},
             {"tx_packets", 12345}, {"rx_packets", 67890},
             {"tx_dropped", 0},     {"rx_dropped", 1},
             {"tx_errors", 0},      {"rx_errors", 0}}
        }}
    };

    auto j = msg.serialize(WireFormat::JSON);
    auto m = msg.serialize(WireFormat::MSGPACK);

    // MessagePack savings come from the envelope (short keys) and from
    // binary number encoding. Payload keys are kept verbatim so downstream
    // ZMQ JSON consumers stay unchanged → realistic saving is ~15–25 %
    // for telemetry-shaped payloads dominated by repeated long keys.
    EXPECT_LT(m.size(), j.size());
    EXPECT_LT(static_cast<double>(m.size()), static_cast<double>(j.size()) * 0.85)
        << "json=" << j.size() << "B msgpack=" << m.size() << "B";
}

TEST(MessageTest, MsgpackDeserializeRejectsTruncated) {
    Message msg;
    msg.type = MessageType::TELEMETRY;
    msg.id = "x";
    msg.payload = {{"k", "v"}};

    auto wire = msg.serialize(WireFormat::MSGPACK);
    ASSERT_GT(wire.size(), 3u);
    wire.resize(wire.size() - 2);  // chop tail
    EXPECT_FALSE(Message::deserialize(wire).has_value());
}

TEST(MessageTest, DeserializeRejectsUnknownMagic) {
    std::string junk;
    junk.push_back(static_cast<char>(0xFE));  // not 0xC1, 0xC2, or '{'
    junk.append("garbage");
    EXPECT_FALSE(Message::deserialize(junk).has_value());
}

// ----- zstd(msgpack) wire format (V2) -----

namespace {
Message makeRealisticTelemetry() {
    Message msg;
    msg.type = MessageType::TELEMETRY;
    msg.id = "t-1234567890";
    msg.target = "10.0.0.101";
    msg.source = "drone-01";

    nlohmann::json originators = nlohmann::json::array();
    for (int i = 0; i < 12; ++i) {
        originators.push_back({
            {"mac", "aa:bb:cc:dd:ee:" + std::to_string(i)},
            {"last_seen_ms", 100 + i},
            {"tq", 200 + i},
            {"next_hop", "aa:bb:cc:dd:ee:01"},
            {"router_iface", "mesh0"}
        });
    }
    nlohmann::json neighbors = nlohmann::json::array();
    for (int i = 0; i < 8; ++i) {
        neighbors.push_back({
            {"mac", "aa:bb:cc:dd:ee:" + std::to_string(i)},
            {"last_seen_ms", 50 + i},
            {"iface", "mesh0"}
        });
    }
    msg.payload = {
        {"mesh_iface", "mesh0"},
        {"timestamp_ms", 1715000000000},
        {"drone_id", "drone-01"},
        {"role", "follower"},
        {"originators", originators},
        {"neighbors", neighbors},
        {"net_stats", {
            {{"iface", "mesh0"}, {"tx_bytes", 12345678}, {"rx_bytes", 87654321},
             {"tx_packets", 12345}, {"rx_packets", 67890},
             {"tx_dropped", 0},     {"rx_dropped", 1},
             {"tx_errors", 0},      {"rx_errors", 0}}
        }}
    };
    return msg;
}
}  // namespace

TEST(MessageTest, ZstdMsgpackRoundTrip) {
    auto msg = makeRealisticTelemetry();

    auto wire = msg.serialize(WireFormat::ZSTD_MSGPACK);
    ASSERT_GT(wire.size(), 1u);
    EXPECT_EQ(static_cast<uint8_t>(wire[0]), ZSTD_MSGPACK_MAGIC);

    auto result = Message::deserialize(wire);
    ASSERT_TRUE(result.has_value());
    EXPECT_EQ(result->type, msg.type);
    EXPECT_EQ(result->id, msg.id);
    EXPECT_EQ(result->target, msg.target);
    EXPECT_EQ(result->source, msg.source);
    EXPECT_EQ(result->payload, msg.payload);
}

TEST(MessageTest, ZstdMsgpackBeatsPlainMsgpackOnTelemetry) {
    auto msg = makeRealisticTelemetry();

    auto j  = msg.serialize(WireFormat::JSON);
    auto m  = msg.serialize(WireFormat::MSGPACK);
    auto z  = msg.serialize(WireFormat::ZSTD_MSGPACK);

    // zstd(msgpack) should be substantially smaller than both. For this
    // synthetic ~2 KB payload zstd typically gets ~5-7×; assert ≥ 2× over
    // plain msgpack as a robust regression guard.
    EXPECT_LT(z.size(), m.size());
    EXPECT_LT(z.size() * 2, m.size())
        << "json=" << j.size() << "B msgpack=" << m.size()
        << "B zstd_msgpack=" << z.size() << "B";
}

TEST(MessageTest, ZstdMsgpackRejectsCorruptedFrame) {
    auto msg = makeRealisticTelemetry();
    auto wire = msg.serialize(WireFormat::ZSTD_MSGPACK);
    ASSERT_GT(wire.size(), 6u);

    // Flip a byte deep inside the zstd frame.
    wire[wire.size() / 2] ^= 0xFF;
    wire[wire.size() / 2 + 1] ^= 0xAA;
    EXPECT_FALSE(Message::deserialize(wire).has_value());
}

TEST(MessageTest, ZstdMsgpackRejectsBareMagic) {
    std::string just_magic;
    just_magic.push_back(static_cast<char>(ZSTD_MSGPACK_MAGIC));
    EXPECT_FALSE(Message::deserialize(just_magic).has_value());
}

}  // namespace
