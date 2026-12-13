// ScValDecoding.swift
// SmartAccountDemo
//
// Copyright (c) 2026 Soneso. All rights reserved.

import Foundation
import stellarsdk

// ============================================================================
// MARK: - ScValDecoding
// ============================================================================

/// Reads the `XdrSCVal` arguments of a coordination request for the approval
/// consent view.
enum ScValDecoding {

    /// Decodes the base64-encoded `XdrSCVal` argument list verbatim.
    static func decodeArgs(_ encoded: [String]) throws -> [SCValXDR] {
        try encoded.map { try SCValXDR.fromXdr(base64: $0) }
    }

    /// Decodes an address `XdrSCVal` to its StrKey form, or `nil` when `val` is
    /// not an address or cannot be decoded.
    static func decodeAddress(_ val: SCValXDR) -> String? {
        guard let address = val.address else { return nil }
        if let accountId = address.accountId { return accountId }
        if let contractIdHex = address.contractId {
            return try? contractIdHex.encodeContractIdHex()
        }
        return nil
    }

    /// Decodes a signed-integer `XdrSCVal` (i128/u128/i64/u64/i32/u32) into an
    /// `Int128`, preserving the full range. Returns `nil` for non-integer types.
    static func decodeInt128(_ val: SCValXDR) -> Int128? {
        switch val {
        case .i128(let parts):
            return (Int128(parts.hi) << 64) + Int128(parts.lo)
        case .u128:
            return val.u128String.flatMap { Int128($0) }
        case .i64(let value):
            return Int128(value)
        case .u64(let value):
            return Int128(value)
        case .i32(let value):
            return Int128(value)
        case .u32(let value):
            return Int128(value)
        default:
            return nil
        }
    }
}
