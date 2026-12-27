import Compression
import Foundation
import zlib

/// Reads Zip files entry by entry, so that several can be unpacked at the same time.
/// It only takes the ordinary ones. For everything unusual it says so, and Apple's own tool does the work.
final class ZipFile: Sendable {
    struct Entry: Sendable {
        let name: String
        let isDeflated: Bool
        let packed: Int, size: Int, offset: Int
        let crc: UInt32
        /// Type and permissions, 0 if the archive doesn't say.
        let mode: mode_t
        let date: Date?
        var isFolder: Bool { name.utf8.last == 47 }
        var isLink: Bool { mode & S_IFMT == S_IFLNK }
    }

    struct Unusual: Error {}
    /// The content is not what was packed. Apple's tool would keep quiet about it.
    struct Damaged: Error {}

    let entries: [Entry]
    private let file: Int32
    private let length: Int

    init(_ url: URL) throws {
        file = open(url.path(percentEncoded: false), O_RDONLY | O_CLOEXEC)
        guard file >= 0 else { throw Unusual() }
        do {
            var info = stat()
            guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw Unusual() }
            length = Int(info.st_size)
            entries = try Self.directory(file, length)
        } catch { close(file); throw error }
    }

    deinit { close(file) }

    private static func read(_ file: Int32, _ offset: Int, _ count: Int) throws -> [UInt8] {
        guard offset >= 0, count >= 0 else { throw Unusual() }
        var done = 0
        let bytes = [UInt8](unsafeUninitializedCapacity: count) { buffer, filled in
            while done < count {
                let got = pread(file, buffer.baseAddress! + done, count - done, off_t(offset + done))
                if got <= 0 { break }
                done += got
            }
            filled = done
        }
        guard done == count else { throw Unusual() }
        return bytes
    }

    /// The list at the end of the file.
    private static func directory(_ file: Int32, _ length: Int) throws -> [Entry] {
        let tail = min(length, 65_557), end = try read(file, length - tail, tail)
        func number(_ bytes: [UInt8], _ at: Int, _ width: Int) throws -> Int {
            guard at >= 0, at + width <= bytes.count else { throw Unusual() }
            return (0..<width).reduce(0) { $0 | Int(truncatingIfNeeded: UInt64(bytes[at + $1]) << (8 * UInt64($1))) }
        }
        guard tail >= 22, let mark = stride(from: tail - 22, through: 0, by: -1).first(where: { end[$0] == 0x50 && end[$0 + 1] == 0x4b && end[$0 + 2] == 5 && end[$0 + 3] == 6 }) else { throw Unusual() }
        let count = try number(end, mark + 10, 2), size = try number(end, mark + 12, 4), start = try number(end, mark + 16, 4)
        // Very large ones keep these numbers elsewhere. Archives in several parts are not for here.
        guard try count != 0xffff && size != 0xffff_ffff && start != 0xffff_ffff && number(end, mark + 4, 4) == 0, count > 0, start + size <= length else { throw Unusual() }
        let list = try read(file, start, size)
        var entries: [Entry] = [], seen = Set<String>(), at = 0
        entries.reserveCapacity(count)
        for _ in 0..<count {
            guard try number(list, at, 4) == 0x0201_4b50 else { throw Unusual() }
            let maker = try number(list, at + 5, 1), flags = try number(list, at + 8, 2), method = try number(list, at + 10, 2)
            let nameLength = try number(list, at + 28, 2), extra = try number(list, at + 30, 2), comment = try number(list, at + 32, 2)
            let packed = try number(list, at + 20, 4), full = try number(list, at + 24, 4), offset = try number(list, at + 42, 4)
            guard flags & 0x41 == 0, method == 0 || method == 8, max(packed, full, offset) < 0xffff_ffff, at + 46 + nameLength + extra <= list.count,
                  method == 8 || packed == full,
                  let name = String(validating: list[(at + 46)..<(at + 46 + nameLength)], as: UTF8.self), isHarmless(name), seen.insert(name).inserted else { throw Unusual() }
            let isUnix = maker == 3 || maker == 19
            entries.append(Entry(
                name: name, isDeflated: method == 8, packed: packed, size: full, offset: offset, crc: UInt32(try number(list, at + 16, 4)),
                mode: isUnix ? mode_t(truncatingIfNeeded: try number(list, at + 40, 2)) : 0,
                date: try unixDate(list, at + 46 + nameLength, extra, number) ?? dosDate(number(list, at + 12, 4))
            ))
            at += 46 + nameLength + extra + comment
        }
        return entries
    }

    /// Names must stay inside the folder they are unpacked into. Looks at the bytes, as the system does:
    /// to Swift, a slash with an accent on it is another letter.
    static func isHarmless(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        guard let first = bytes.first, first != 47, !bytes.contains(92), !bytes.contains(0) else { return false }
        let parts = bytes.split(separator: 47, omittingEmptySubsequences: false)
        return parts.enumerated().allSatisfy { index, part in part.isEmpty ? index == parts.count - 1 && index > 0 : part != [46] && part != [46, 46] }
    }

    /// The names of the folders on the way, and the last one.
    static func parts(_ name: String) -> [String] { name.utf8.split(separator: 47).map { String(decoding: $0, as: UTF8.self) } }

    private static func unixDate(_ list: [UInt8], _ start: Int, _ length: Int, _ number: ([UInt8], Int, Int) throws -> Int) throws -> Date? {
        var at = start
        while at + 4 <= start + length {
            let kind = try number(list, at, 2), size = try number(list, at + 2, 2)
            if kind == 0x5455, size >= 5, try number(list, at + 4, 1) & 1 == 1 { return Date(timeIntervalSince1970: Double(Int32(truncatingIfNeeded: try number(list, at + 5, 4)))) }
            if kind == 0x5855, size >= 8 { return Date(timeIntervalSince1970: Double(Int32(truncatingIfNeeded: try number(list, at + 8, 4)))) }
            at += 4 + size
        }
        return nil
    }

    private static func dosDate(_ value: Int) -> Date? {
        var parts = tm()
        parts.tm_sec = Int32(value & 31) * 2; parts.tm_min = Int32(value >> 5 & 63); parts.tm_hour = Int32(value >> 11 & 31)
        parts.tm_mday = Int32(value >> 16 & 31); parts.tm_mon = Int32(value >> 21 & 15) - 1; parts.tm_year = Int32(value >> 25 & 127) + 80; parts.tm_isdst = -1
        let seconds = mktime(&parts)
        return seconds == -1 ? nil : Date(timeIntervalSince1970: Double(seconds))
    }

    /// Room for one entry after another, so it is made only once per thread.
    final class Buffers {
        static let size = 1 << 18
        let packed = UnsafeMutablePointer<UInt8>.allocate(capacity: size), full = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        deinit { packed.deallocate(); full.deallocate() }
    }

    /// Hands out the content piece by piece, and checks at the end that it is what was packed.
    func unpack(_ entry: Entry, _ buffers: Buffers, to write: (UnsafeRawBufferPointer) throws -> Void) throws {
        let header = try Self.read(file, entry.offset, 30)
        guard header[0] == 0x50, header[1] == 0x4b, header[2] == 3, header[3] == 4 else { throw Unusual() }
        var at = entry.offset + 30 + Int(header[26]) + Int(header[27]) << 8 + Int(header[28]) + Int(header[29]) << 8
        var left = entry.packed, done = 0, sum = zlib.crc32(0, nil, 0)
        guard at + left <= length else { throw Unusual() }
        func pass(_ bytes: UnsafeMutablePointer<UInt8>, _ count: Int) throws {
            guard count > 0 else { return }
            done += count
            guard done <= entry.size else { throw Unusual() }
            sum = zlib.crc32(sum, bytes, uInt(count))
            try write(UnsafeRawBufferPointer(start: bytes, count: count))
        }
        func fill() throws -> Int {
            let wanted = min(left, Buffers.size)
            guard wanted > 0 else { return 0 }
            let got = pread(file, buffers.packed, wanted, off_t(at))
            guard got > 0 else { throw Unusual() }
            at += got; left -= got
            return got
        }
        if entry.isDeflated {
            var stream = compression_stream(dst_ptr: buffers.full, dst_size: Buffers.size, src_ptr: UnsafePointer(buffers.packed), src_size: 0, state: nil)
            guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { throw Unusual() }
            defer { compression_stream_destroy(&stream) }
            stream.src_size = 0
            while true {
                if stream.src_size == 0 { stream.src_size = try fill(); stream.src_ptr = UnsafePointer(buffers.packed) }
                stream.dst_ptr = buffers.full; stream.dst_size = Buffers.size
                let before = stream.src_size, status = compression_stream_process(&stream, left == 0 ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
                guard status != COMPRESSION_STATUS_ERROR else { throw Unusual() }
                let made = Buffers.size - stream.dst_size
                try pass(buffers.full, made)
                if status == COMPRESSION_STATUS_END { break }
                // Neither read nor wrote anything: the data ends too early.
                guard made > 0 || stream.src_size < before || left > 0 else { throw Unusual() }
            }
        } else {
            while left > 0 { try pass(buffers.packed, try fill()) }
        }
        guard done == entry.size, UInt32(truncatingIfNeeded: sum) == entry.crc else { throw Damaged() }
    }
}
