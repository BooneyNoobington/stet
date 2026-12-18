import Foundation
import zlib

/// Writes and reads ZIP files where there's no `zip` and `unzip` program: the iPad's backups.
/// Plain ZIP as every system unpacks it: stored or deflated entries, names in UTF-8, Unix file
/// modes, and ZIP64 only for the number of entries (a long history has more than 65,535 files).
public enum ZipArchive {
    public enum Problem: Error, LocalizedError, Equatable {
        case tooLarge
        case damaged(String)

        public var errorDescription: String? {
            switch self {
            case .tooLarge: "Das Buch ist für eine ZIP-Datei zu groß (mehr als 4 GB)."
            case .damaged(let entry): "Die ZIP-Datei ist beschädigt („\(entry)“)."
            }
        }
    }

    // MARK: Writing

    /// Puts `folder` with everything in it into a new ZIP, under its own name. `leaveOut` gets
    /// each path inside the folder; leaving out a folder leaves out what's in it. Git's objects
    /// are compressed already and go in as they are.
    public static func write(_ folder: URL, to zip: URL, leaveOut: (String) -> Bool = { _ in false }) throws {
        let writer = try ZipWriter(creating: zip)
        let name = folder.lastPathComponent
        try writer.addFolder(name)
        // As a string enumerator: with URLs, /var and /private/var get mixed up.
        guard let paths = FileManager.default.enumerator(atPath: folder.path) else { throw CocoaError(.fileReadNoSuchFile) }
        while let path = paths.nextObject() as? String {
            if leaveOut(path) {
                paths.skipDescendants()
                continue
            }
            try autoreleasepool {
                let file = folder.appendingPathComponent(path)
                var info = stat()
                guard lstat(file.path, &info) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
                let date = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
                switch info.st_mode & S_IFMT {
                case S_IFDIR:
                    try writer.addFolder("\(name)/\(path)", date: date)
                case S_IFREG:
                    // A large file is mapped, not read into memory at once.
                    let data = try Data(contentsOf: file, options: info.st_size > 4 << 20 ? .mappedIfSafe : [])
                    try writer.add("\(name)/\(path)", data, date: date, mode: UInt32(info.st_mode & 0o777),
                                   compress: !path.hasPrefix(".git/objects/") && data.count < 32 << 20)
                default:
                    break  // a link or a socket: no part of a book, and no ZIP with one is unpacked
                }
            }
        }
        try writer.close()
    }

    // MARK: Reading

    /// Reads every entry and checks its name and checksum, without unpacking anything.
    public static func verify(_ zip: URL) throws {
        let reader = try Reader(zip)
        for entry in reader.entries { try reader.read(entry) { _ in } }
    }

    /// Unpacks `zip` into `folder`, after `ZipCheck` (nothing lands outside, no links).
    public static func extract(_ zip: URL, into folder: URL) throws {
        try ZipCheck.check(zip)
        let reader = try Reader(zip)
        let fm = FileManager.default
        for entry in reader.entries {
            let target = folder.appendingPathComponent(entry.name)
            if entry.name.hasSuffix("/") {
                try reader.read(entry) { _ in }  // is it really called that?
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard !fm.fileExists(atPath: target.path), fm.createFile(atPath: target.path, contents: nil) else {
                throw Problem.damaged(entry.name)  // the same name twice
            }
            let file = try FileHandle(forWritingTo: target)
            defer { try? file.close() }
            try reader.read(entry) { try file.write(contentsOf: $0) }
            // Never wider than a book needs, whatever the ZIP says: yours to read, and git's
            // objects not to write.
            let mode = entry.mode.map { $0 & 0o755 | 0o400 } ?? 0o644
            try fm.setAttributes([.posixPermissions: Int(mode)], ofItemAtPath: target.path)
        }
    }

    final class Reader {
        let entries: [ZipCheck.Entry]
        private let handle: FileHandle
        private let size: UInt64
        private static let chunk = 1 << 18

        init(_ zip: URL) throws {
            entries = try ZipCheck.entries(of: zip)
            handle = try FileHandle(forReadingFrom: zip)
            size = try handle.seekToEnd()
            // Entries that share their data would unpack to far more than the file holds.
            var total: UInt64 = 0
            for entry in entries {
                guard entry.compressedSize <= size, total + entry.compressedSize <= size else { throw ZipCheck.Problem.notAZip(zip) }
                total += entry.compressedSize
            }
        }

        deinit { try? handle.close() }

        /// A file's contents, its name compared without regard to case (as in a Word document);
        /// nil if there's no such file. Throws if it's larger than `limit`.
        func contents(of name: String, atMost limit: UInt64) throws -> Data? {
            guard let entry = entries.first(where: { $0.name.lowercased() == name.lowercased() }) else { return nil }
            guard entry.size <= limit, !entry.encrypted else { throw Problem.damaged(name) }
            var data = Data()
            try read(entry) { data.append($0) }
            return data
        }

        /// Hands over an entry's contents piece by piece; throws if they aren't what the ZIP promises.
        func read(_ entry: ZipCheck.Entry, _ body: (Data) throws -> Void) throws {
            let damaged = Problem.damaged(entry.name)
            guard entry.offset + 30 <= size else { throw damaged }
            try handle.seek(toOffset: entry.offset)
            let header = [UInt8](try handle.read(upToCount: 30) ?? Data())
            guard header.count == 30, header.u32(0) == 0x0403_4b50 else { throw damaged }
            // A ZIP has no checksum for its names, but it has each of them twice: a damaged one
            // would otherwise quietly unpack as another file. (As `unzip` does.)
            let name = [UInt8](try handle.read(upToCount: Int(header.u16(26))) ?? Data())
            guard name == entry.nameBytes, header.u16(8) == entry.method else { throw damaged }
            let start = entry.offset + 30 + UInt64(header.u16(26)) + UInt64(header.u16(28))
            guard start <= size, entry.compressedSize <= size - start else { throw damaged }
            try handle.seek(toOffset: start)

            var checksum = crc32(0, nil, 0), count: UInt64 = 0
            func handOver(_ data: Data) throws {
                count += UInt64(data.count)
                guard count <= entry.size else { throw damaged }  // more than it said
                checksum = data.withUnsafeBytes { crc32(checksum, $0.bindMemory(to: UInt8.self).baseAddress, uInt($0.count)) }
                try body(data)
            }
            var left = entry.compressedSize
            func next() throws -> Data? {
                guard left > 0 else { return nil }
                guard let data = try handle.read(upToCount: Int(min(left, UInt64(Self.chunk)))), !data.isEmpty else { throw damaged }
                left -= UInt64(data.count)
                return data
            }
            switch entry.method {
            case 0:
                while try autoreleasepool(invoking: { try next().map(handOver) }) != nil {}
            case 8:
                try Inflater().run(next: next, output: handOver, damaged: damaged)
            default:
                throw damaged
            }
            guard count == entry.size, UInt32(truncatingIfNeeded: checksum) == entry.checksum else { throw damaged }
        }
    }

    private final class Inflater {
        private var stream = z_stream()

        func run(next: () throws -> Data?, output: (Data) throws -> Void, damaged: Problem) throws {
            guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw damaged }
            defer { inflateEnd(&stream) }
            var buffer = [UInt8](repeating: 0, count: 1 << 18)
            var status = Z_OK
            while status != Z_STREAM_END {
                guard var input = try next() else { throw damaged }  // it ends too early
                try autoreleasepool {
                    try input.withUnsafeMutableBytes { bytes in
                        stream.next_in = bytes.bindMemory(to: UInt8.self).baseAddress
                        stream.avail_in = uInt(bytes.count)
                        repeat {
                            let written = buffer.withUnsafeMutableBufferPointer { out in
                                stream.next_out = out.baseAddress
                                stream.avail_out = uInt(out.count)
                                status = inflate(&stream, Z_NO_FLUSH)
                                return out.count - Int(stream.avail_out)
                            }
                            guard status == Z_OK || status == Z_STREAM_END || status == Z_BUF_ERROR else { throw damaged }
                            if written > 0 { try output(Data(buffer[0..<written])) }
                        } while status != Z_STREAM_END && (stream.avail_in > 0 || stream.avail_out == 0)
                    }
                }
            }
        }
    }
}

/// Writes one ZIP, entry by entry.
final class ZipWriter {
    private struct Written {
        let name: [UInt8]
        let method: UInt16
        let time: UInt16, day: UInt16
        let checksum: UInt32
        let compressedSize: UInt32, size: UInt32
        let mode: UInt32
        let offset: UInt32
    }

    private let handle: FileHandle
    private var entries: [Written] = []
    /// Collected before it's written: a book is thousands of small files.
    private var buffer = Data()
    private var flushed: UInt64 = 0
    private var calendar = Calendar(identifier: .gregorian)

    init(creating file: URL) throws {
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        handle = try FileHandle(forWritingTo: file)
    }

    func addFolder(_ name: String, date: Date = Date()) throws {
        try append(name + "/", Data(), size: 0, checksum: 0, method: 0, date: date, mode: 0o040755)
    }

    func add(_ name: String, _ data: Data, date: Date = Date(), mode: UInt32 = 0o644, compress: Bool = true) throws {
        guard data.count < Int(UInt32.max) else { throw ZipArchive.Problem.tooLarge }
        let checksum = UInt32(truncatingIfNeeded: data.withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt($0.count)) })
        let packed = compress ? Self.deflated(data) : nil
        try append(name, packed ?? data, size: UInt32(data.count), checksum: data.isEmpty ? 0 : checksum, method: packed == nil ? 0 : 8,
                   date: date, mode: 0o100000 | mode)
    }

    private func append(_ name: String, _ contents: Data, size: UInt32, checksum: UInt32, method: UInt16, date: Date, mode: UInt32) throws {
        let offset = flushed + UInt64(buffer.count)
        guard offset + UInt64(contents.count) < UInt64(UInt32.max) else { throw ZipArchive.Problem.tooLarge }
        let (time, day) = dosTime(date)
        let entry = Written(name: Array(name.utf8), method: method, time: time, day: day, checksum: checksum,
                            compressedSize: UInt32(contents.count), size: size, mode: mode, offset: UInt32(offset))
        guard entry.name.count <= Int(UInt16.max) else { throw ZipArchive.Problem.tooLarge }
        buffer.add(0x0403_4b50 as UInt32)
        addCommon(entry)
        buffer.add(0 as UInt16)  // no extra field
        buffer.append(contentsOf: entry.name)
        entries.append(entry)
        if contents.count > 1 << 20 {
            try flush()
            try handle.write(contentsOf: contents)
            flushed += UInt64(contents.count)
        } else {
            buffer.append(contents)
            if buffer.count > 1 << 20 { try flush() }
        }
    }

    /// What an entry's own header and the directory have in common, up to the name's length.
    private func addCommon(_ entry: Written) {
        buffer.add(20 as UInt16)      // needs version 2.0 to unpack
        buffer.add(0x0800 as UInt16)  // the name is UTF-8
        buffer.add(entry.method)
        buffer.add(entry.time)
        buffer.add(entry.day)
        buffer.add(entry.checksum)
        buffer.add(entry.compressedSize)
        buffer.add(entry.size)
        buffer.add(UInt16(entry.name.count))
    }

    /// The directory at the end; only then is it a ZIP.
    func close() throws {
        let start = flushed + UInt64(buffer.count)
        for entry in entries {
            buffer.add(0x0201_4b50 as UInt32)
            buffer.add(3 << 8 | 30 as UInt16)  // made on Unix: the mode below counts
            addCommon(entry)
            buffer.add(0 as UInt16)  // extra field
            buffer.add(0 as UInt16)  // comment
            buffer.add(0 as UInt16)  // disk
            buffer.add(0 as UInt16)
            buffer.add(entry.mode << 16 | (entry.mode & 0o040000 != 0 ? 0x10 : 0))
            buffer.add(entry.offset)
            buffer.append(contentsOf: entry.name)
            if buffer.count > 1 << 20 { try flush() }
        }
        let end = flushed + UInt64(buffer.count), count = UInt64(entries.count)
        guard end < UInt64(UInt32.max) else { throw ZipArchive.Problem.tooLarge }
        if count >= 0xFFFF {
            // ZIP64: the directory's numbers once more, with room for them.
            buffer.add(0x0606_4b50 as UInt32)
            buffer.add(44 as UInt64)
            buffer.add(3 << 8 | 45 as UInt16)
            buffer.add(45 as UInt16)
            buffer.add(0 as UInt32)
            buffer.add(0 as UInt32)
            buffer.add(count)
            buffer.add(count)
            buffer.add(end - start)
            buffer.add(start)
            buffer.add(0x0706_4b50 as UInt32)
            buffer.add(0 as UInt32)
            buffer.add(end)
            buffer.add(1 as UInt32)
        }
        buffer.add(0x0605_4b50 as UInt32)
        buffer.add(0 as UInt16)
        buffer.add(0 as UInt16)
        buffer.add(UInt16(min(count, 0xFFFF)))
        buffer.add(UInt16(min(count, 0xFFFF)))
        buffer.add(UInt32(end - start))
        buffer.add(UInt32(start))
        buffer.add(0 as UInt16)
        try flush()
        try handle.synchronize()
        try handle.close()
    }

    private func flush() throws {
        try handle.write(contentsOf: buffer)
        flushed += UInt64(buffer.count)
        buffer.removeAll(keepingCapacity: true)
    }

    /// Nil if it wouldn't get smaller.
    private static func deflated(_ data: Data) -> Data? {
        guard data.count > 32 else { return nil }
        var stream = z_stream()
        guard deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY,
                            ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { deflateEnd(&stream) }
        var result = Data(count: data.count)  // room for less than it was, or it isn't worth it
        let done = data.withUnsafeBytes { input in
            result.withUnsafeMutableBytes { output in
                stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
                stream.avail_in = uInt(input.count)
                stream.next_out = output.bindMemory(to: UInt8.self).baseAddress
                stream.avail_out = uInt(output.count)
                return deflate(&stream, Z_FINISH) == Z_STREAM_END
            }
        }
        guard done, stream.total_out < data.count else { return nil }
        result.count = Int(stream.total_out)
        return result
    }

    /// ZIP's dates are in local time, from 1980 on, in steps of two seconds.
    private func dosTime(_ date: Date) -> (time: UInt16, day: UInt16) {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        guard let year = parts.year, year >= 1980, year < 2108 else { return (0, 1 << 5 | 1) }
        return (UInt16(parts.hour! << 11 | parts.minute! << 5 | parts.second! / 2),
                UInt16((year - 1980) << 9 | parts.month! << 5 | parts.day!))
    }
}

private extension Data {
    mutating func add<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
