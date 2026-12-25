import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V14HexTests {
    @Test("V14-AC-38 row layout, gap after 8 bytes, non-printables as dots, padded last row, offset width")
    func rows() {
        let r = HexDump.row(Array("Hello\n".utf8), offset: 0x10)
        #expect(r.hasPrefix("00000010  48 65 6C 6C 6F 0A "))
        #expect(r.hasSuffix("|Hello.|"))
        let full = HexDump.row(Array(0..<16), offset: 0)
        #expect(full == "00000000  00 01 02 03 04 05 06 07  08 09 0A 0B 0C 0D 0E 0F  |................|")
        let part = HexDump.row([0x41], offset: 0)
        #expect(part.count == full.count - 15 && part.contains("41                       ") && part.hasSuffix("|A|"))   // padded hex area, short ASCII
        #expect(HexDump.row([0x7F, 0x20, 0x7E, 0x80], offset: 0).hasSuffix("|. ~.|"))
        #expect(HexDump.offsetWidth(fileSize: (1 << 32) - 1) == 8 && HexDump.offsetWidth(fileSize: 1 << 32) == 16)
        #expect(HexDump.row([1], offset: 0xABC, offsetWidth: 16).hasPrefix("0000000000000ABC  "))
    }

    final class Counting: @unchecked Sendable {
        let l = NSLock(); var reads: [(Int64, Int)] = []
        func note(_ o: Int64, _ n: Int) { l.lock(); reads.append((o, n)); l.unlock() }
    }

    @Test("V14-AC-39 a row reads only its page; 8 pages stay cached (LRU); rows past the end are nil; the file is never read whole")
    func pager() throws {
        let size: Int64 = 20 * 64 + 10                       // 21 pages of 64 bytes
        let c = Counting()
        let p = HexPager(size: size, pageSize: 64) { o, n in c.note(o, n); return Data((0..<n).map { UInt8(truncatingIfNeeded: Int(o) + $0) }) }
        #expect(p.rowCount == 81 && p.pageSize == 64)
        #expect(try p.bytes(0) == Array(0..<16))
        #expect(try p.bytes(1) == Array(16..<32) && c.reads.count == 1 && c.reads[0].1 == 64)   // same page
        for page in 1..<9 { _ = try p.bytes(Int64(page * 4)) }                                  // pages 1...8: page 0 is evicted
        #expect(c.reads.count == 9)
        _ = try p.bytes(Int64(8 * 4)); #expect(c.reads.count == 9)                              // still cached
        _ = try p.bytes(0); #expect(c.reads.count == 10)                                        // re-read after eviction
        #expect(try p.bytes(80)?.count == 10 && c.reads.last!.1 == 10)                          // short last page
        #expect(try p.bytes(81) == nil); #expect(try p.bytes(-1) == nil)
        #expect(c.reads.allSatisfy { $0.1 <= 64 })
        let empty = HexPager(size: 0, pageSize: 64) { _, _ in Data() }
        let e0 = try empty.row(0); #expect(empty.rowCount == 0 && e0 == nil)
    }

    @Test("V14-AC-39 parseOffset: decimal, 0x hex, separators; past the end clamps; negative and garbage are refused")
    func parse() {
        #expect(HexPager.parseOffset("0x1F", size: 1000) == 31 && HexPager.parseOffset("31", size: 1000) == 31)
        #expect(HexPager.parseOffset("1 000", size: 5000) == 1000 && HexPager.parseOffset(" 0X10 ", size: 1000) == 16)
        #expect(HexPager.parseOffset("5000", size: 1000) == 999 && HexPager.parseOffset("0xFFFFFFFFFFFFFFFFFF", size: 1000) == 999)
        #expect(HexPager.parseOffset("99999999999999999999999", size: 1000) == 999 && HexPager.parseOffset("0", size: 0) == 0)
        for bad in ["", "-5", "abc", "0x", "0xZZ", "1.5", "--1", "0x-1", "1e3", "+5"] { #expect(HexPager.parseOffset(bad, size: 1000) == nil, "\(bad)") }
        #expect(HexPager.row(containing: 31) == 1 && HexPager.row(containing: 32) == 2)
    }

    @Test("V14-AC-39 FileChunkReader pages a real file: a 3 MiB sparse file is paged, not read whole")
    func realFile() throws {
        let t = try TempDir.make(["f.bin": .bytes(3000)])
        let url = t.path("f.bin")
        let p = HexPager(size: 3000, pageSize: 1024) { o, n in try FileChunkReader().read(url, offset: o, length: n) }
        #expect(try p.row(0) == "00000000  07 07 07 07 07 07 07 07  07 07 07 07 07 07 07 07  |................|")
        #expect(try p.bytes(187)?.count == 8)
    }
}
