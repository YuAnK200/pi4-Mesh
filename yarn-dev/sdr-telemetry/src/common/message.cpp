#include "message.hpp"
#include <spdlog/spdlog.h>

#include <zstd.h>
#include <vector>

namespace sdr {

namespace {

// Short keys used inside the msgpack envelope to save bytes on the wire.
// Long keys (type/id/target/source/payload) remain in the JSON form for
// human readability and downstream compatibility.
constexpr const char* K_TYPE_SHORT    = "type";
constexpr const char* K_ID_SHORT      = "id";
constexpr const char* K_TARGET_SHORT  = "target";
constexpr const char* K_SOURCE_SHORT  = "source";
constexpr const char* K_PAYLOAD_SHORT = "payload";

std::string serializeJson(const Message& m) {
    nlohmann::json j;
    j["type"]    = static_cast<uint8_t>(m.type);
    j["id"]      = m.id;
    j["target"]  = m.target;
    j["source"]  = m.source;
    j["payload"] = m.payload;
    return j.dump();
}

// Build the raw msgpack envelope (no magic prefix).
std::vector<uint8_t> buildMsgpackEnvelope(const Message& m) {
    nlohmann::json j;
    j[K_TYPE_SHORT]    = static_cast<uint8_t>(m.type);
    j[K_ID_SHORT]      = m.id;
    j[K_TARGET_SHORT]  = m.target;
    j[K_SOURCE_SHORT]  = m.source;
    j[K_PAYLOAD_SHORT] = m.payload;
    return nlohmann::json::to_msgpack(j);
}

std::string serializeMsgpack(const Message& m) {
    auto bytes = buildMsgpackEnvelope(m);
    std::string out;
    out.reserve(bytes.size() + 1);
    out.push_back(static_cast<char>(MSGPACK_MAGIC));
    out.append(reinterpret_cast<const char*>(bytes.data()), bytes.size());
    return out;
}

std::string serializeZstdMsgpack(const Message& m) {
    auto src = buildMsgpackEnvelope(m);
    const size_t bound = ZSTD_compressBound(src.size());

    std::string out;
    out.resize(bound + 1);
    out[0] = static_cast<char>(ZSTD_MSGPACK_MAGIC);

    const size_t n = ZSTD_compress(
        out.data() + 1, bound,
        src.data(), src.size(),
        ZSTD_LEVEL);

    if (ZSTD_isError(n)) {
        spdlog::error("[Message] zstd compress failed: {}", ZSTD_getErrorName(n));
        // Fall back to plain msgpack so the message still gets through.
        return serializeMsgpack(m);
    }
    out.resize(n + 1);
    return out;
}

std::optional<Message> deserializeJson(const std::string& data) {
    auto j = nlohmann::json::parse(data, nullptr, false);
    if (j.is_discarded()) return std::nullopt;
    if (!j.contains("type")) return std::nullopt;
    if (!j["type"].is_number_integer()) return std::nullopt;

    Message msg;
    msg.type    = static_cast<MessageType>(j["type"].get<uint8_t>());
    msg.id      = j.value("id", "");
    msg.target  = j.value("target", "");
    msg.source  = j.value("source", "");
    msg.payload = j.value("payload", nlohmann::json::object());
    return msg;
}

std::optional<Message> decodeMsgpackBytes(const uint8_t* ptr, size_t len) {
    nlohmann::json j;
    try {
        j = nlohmann::json::from_msgpack(ptr, ptr + len);
    } catch (const std::exception& e) {
        spdlog::error("[Message] msgpack decode error: {}", e.what());
        return std::nullopt;
    }

    if (!j.is_object())                       return std::nullopt;
    if (!j.contains(K_TYPE_SHORT))            return std::nullopt;
    if (!j[K_TYPE_SHORT].is_number_integer()) return std::nullopt;

    Message msg;
    msg.type    = static_cast<MessageType>(j[K_TYPE_SHORT].get<uint8_t>());
    msg.id      = j.value(K_ID_SHORT,      "");
    msg.target  = j.value(K_TARGET_SHORT,  "");
    msg.source  = j.value(K_SOURCE_SHORT,  "");
    msg.payload = j.value(K_PAYLOAD_SHORT, nlohmann::json::object());
    return msg;
}

// Sanity cap on decompressed envelope size. Real telemetry envelopes are
// ~1–3 KB; 64 KiB is well above that and protects against malformed frames
// that report an unknown / oversized content size.
constexpr size_t MAX_DECOMPRESSED_BYTES = 64u * 1024u;

std::optional<Message> deserializeMsgpack(const std::string& data) {
    // Defensive: callers normally go through Message::deserialize which
    // guards data.empty(), but this private helper must be safe on its own —
    // a 0/1-byte input would underflow data.size() - 1 below.
    if (data.size() < 2) return std::nullopt;

    // Skip the 1-byte magic.
    return decodeMsgpackBytes(
        reinterpret_cast<const uint8_t*>(data.data()) + 1,
        data.size() - 1);
}

std::optional<Message> deserializeZstdMsgpack(const std::string& data) {
    if (data.size() < 2) return std::nullopt;

    // Skip the 1-byte magic.
    const char* src = data.data() + 1;
    const size_t src_size = data.size() - 1;

    // Learn the decompressed size from the frame header. We refuse anything
    // that doesn't carry an explicit, sane size — the serializer always
    // produces a single ZSTD frame whose header includes the content size.
    unsigned long long dst_size = ZSTD_getFrameContentSize(src, src_size);
    if (dst_size == ZSTD_CONTENTSIZE_ERROR) {
        spdlog::error("[Message] zstd: not a valid zstd frame");
        return std::nullopt;
    }
    if (dst_size == ZSTD_CONTENTSIZE_UNKNOWN) {
        spdlog::error("[Message] zstd: streaming frame (unknown content size) not supported");
        return std::nullopt;
    }
    if (dst_size > MAX_DECOMPRESSED_BYTES) {
        spdlog::error("[Message] zstd: declared content size {} exceeds cap {}",
                      dst_size, MAX_DECOMPRESSED_BYTES);
        return std::nullopt;
    }

    std::vector<uint8_t> dst(static_cast<size_t>(dst_size));
    const size_t n = ZSTD_decompress(dst.data(), dst.size(), src, src_size);
    if (ZSTD_isError(n)) {
        spdlog::error("[Message] zstd decompress failed: {}", ZSTD_getErrorName(n));
        return std::nullopt;
    }

    return decodeMsgpackBytes(dst.data(), n);
}

}  // namespace

std::string Message::serialize(WireFormat fmt) const {
    switch (fmt) {
        case WireFormat::JSON:         return serializeJson(*this);
        case WireFormat::MSGPACK:      return serializeMsgpack(*this);
        case WireFormat::ZSTD_MSGPACK: return serializeZstdMsgpack(*this);
    }
    // Unreachable; fall back to JSON for safety.
    return serializeJson(*this);
}

std::optional<Message> Message::deserialize(const std::string& data) {
    if (data.empty()) return std::nullopt;

    const auto first = static_cast<uint8_t>(data[0]);
    try {
        if (first == MSGPACK_MAGIC) {
            return deserializeMsgpack(data);
        }
        if (first == ZSTD_MSGPACK_MAGIC) {
            return deserializeZstdMsgpack(data);
        }
        if (first == '{') {
            return deserializeJson(data);
        }
        return std::nullopt;
    } catch (const std::exception& e) {
        spdlog::error("[Message] Deserialize error: {}", e.what());
        return std::nullopt;
    }
}

}  // namespace sdr
