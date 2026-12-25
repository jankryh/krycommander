import Foundation
import CryptoKit
import KryCommanderCore

/// The only file that imports CryptoKit (ADR 0010): SHA-256, SHA-1 and MD5 behind Core's `DigestProvider`.
struct CryptoKitDigestProvider: DigestProvider {
    private struct Box<H: HashFunction>: DigestHasher {
        var h = H()
        mutating func update(_ bytes: UnsafeRawBufferPointer) { h.update(bufferPointer: bytes) }
        mutating func finalize() -> [UInt8] { Array(h.finalize()) }
    }
    func hasher(_ a: ChecksumAlgorithm) throws(CoreError) -> any DigestHasher {
        switch a {
        case .sha256: Box<SHA256>()
        case .sha1: Box<Insecure.SHA1>()
        case .md5: Box<Insecure.MD5>()
        }
    }
}
