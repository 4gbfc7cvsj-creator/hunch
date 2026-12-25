import Foundation
import llama

/// Context settings for speed experiments, read once per process from the environment. Unset means
/// today's behavior, so the app and tests are unchanged unless a variable is set.
/// - `HUNCH_UBATCH=N`: physical batch (`n_ubatch`) below `batchTokens`. A prompt is read in chunks of
///   N tokens, and a cancel (the abort callback) can only land between chunks.
/// - `HUNCH_FLASH_ATTN=on|off|auto`: flash attention (llama's default is auto).
/// - `HUNCH_KV_TYPE=f16|q8_0`: K and V cache type (q8_0 halves the cache; needs flash attention).
enum LlamaTuning {
    static let environment = ProcessInfo.processInfo.environment

    static let ubatch: Int? = environment["HUNCH_UBATCH"].flatMap(Int.init).map { max(8, $0) }

    static let flashAttention: llama_flash_attn_type? = switch environment["HUNCH_FLASH_ATTN"] {
    case "on": LLAMA_FLASH_ATTN_TYPE_ENABLED
    case "off": LLAMA_FLASH_ATTN_TYPE_DISABLED
    case "auto": LLAMA_FLASH_ATTN_TYPE_AUTO
    default: nil
    }

    static let kvType: ggml_type? = switch environment["HUNCH_KV_TYPE"] {
    case "f16": GGML_TYPE_F16
    case "q8_0": GGML_TYPE_Q8_0
    default: nil
    }

    /// Applies the switches that are set to `params`.
    static func apply(to params: inout llama_context_params) {
        if let ubatch { params.n_ubatch = min(params.n_batch, UInt32(ubatch)) }
        if let flashAttention { params.flash_attn_type = flashAttention }
        if let kvType {
            params.type_k = kvType
            params.type_v = kvType
        }
    }

    /// One line for perf.log and the eval reports: the settings this context runs with.
    static func describe(_ params: llama_context_params) -> String {
        "llama context: n_batch \(params.n_batch), n_ubatch \(params.n_ubatch), "
            + "flash_attn \(params.flash_attn_type.rawValue), type_k \(params.type_k.rawValue), "
            + "type_v \(params.type_v.rawValue)"
    }
}
