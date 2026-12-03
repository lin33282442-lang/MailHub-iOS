import Foundation
import Compression

// MARK: - 轻量 ZIP 读取（xlsx 本质是 ZIP 容器）

private struct ZipEntry {
    let method: UInt16
    let compressedSize: UInt32
    let uncompressedSize: UInt32
    let localOffset: UInt32
}

private struct MiniZip {
    let data: Data
    let entries: [String: ZipEntry]

    init(_ data: Data) throws {
        self.data = data
        guard let eocd = Self.findEOCD(in: data) else { throw XLSXError.invalidArchive }
        let count = Int(data.readUInt16(at: eocd + 10))
        var pos = Int(data.readUInt32(at: eocd + 16))
        var found: [String: ZipEntry] = [:]
        for _ in 0..<count {
            guard pos + 46 <= data.count, data.readUInt32(at: pos) == 0x02014b50 else { break }
            let method = data.readUInt16(at: pos + 10)
            let csize = data.readUInt32(at: pos + 20)
            let usize = data.readUInt32(at: pos + 24)
            let fnLen = data.readUInt16(at: pos + 28)
            let extraLen = data.readUInt16(at: pos + 30)
            let commentLen = data.readUInt16(at: pos + 32)
            let localOff = data.readUInt32(at: pos + 42)
            guard pos + 46 + Int(fnLen) <= data.count else { break }
            let nameData = data.subdata(in: (pos + 46)..<(pos + 46 + Int(fnLen)))
            let name = String(data: nameData, encoding: .utf8) ?? ""
            found[name] = ZipEntry(method: method, compressedSize: csize,
                                   uncompressedSize: usize, localOffset: localOff)
            pos += 46 + Int(fnLen) + Int(extraLen) + Int(commentLen)
        }
        self.entries = found
    }

    func data(for name: String) throws -> Data {
        guard let e = entries[name] else { throw XLSXError.entryNotFound(name) }
        let off = Int(e.localOffset)
        guard off + 30 <= data.count, data.readUInt32(at: off) == 0x04034b50 else {
            throw XLSXError.invalidArchive
        }
        let fnLen = data.readUInt16(at: off + 26)
        let extraLen = data.readUInt16(at: off + 28)
        let start = off + 30 + Int(fnLen) + Int(extraLen)
        guard start + Int(e.compressedSize) <= data.count else { throw XLSXError.invalidArchive }
        let raw = data.subdata(in: start..<(start + Int(e.compressedSize)))
        if e.method == 0 { return raw }
        if e.method == 8 { return try Self.inflate(raw, expected: Int(e.uncompressedSize)) }
        throw XLSXError.invalidArchive
    }

    private static func findEOCD(in data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        let lower = max(0, data.count - 65557)
        var i = data.count - 22
        while i >= lower {
            if data.readUInt32(at: i) == 0x06054b50 { return i }
            i -= 1
        }
        return nil
    }

    /// 解压 raw deflate（ZIP 内的压缩格式）
    private static func inflate(_ raw: Data, expected: Int) throws -> Data {
        guard !raw.isEmpty else { return Data() }
        var output = Data()
        output.reserveCapacity(expected)
        // COMPRESSION_RAW_DEFLATE = COMPRESSION_ZLIB(0x200) | raw flag(0x1000)
        let algo = compression_algorithm(rawValue: 0x1200) ?? COMPRESSION_ZLIB
        let dummyDst = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        let dummySrc = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { dummyDst.deallocate(); dummySrc.deallocate() }
        var stream = compression_stream(
            dst_ptr: dummyDst, dst_size: 0,
            src_ptr: UnsafePointer(dummySrc), src_size: 0, state: nil
        )
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, algo) == COMPRESSION_STATUS_OK else {
            throw XLSXError.decompressionFailed
        }
        defer { compression_stream_destroy(&stream) }

        let chunk = 64 * 1024
        var outBuf = [UInt8](repeating: 0, count: chunk)
        try raw.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let base = bytes.baseAddress else { throw XLSXError.decompressionFailed }
            stream.src_ptr = base.assumingMemoryBound(to: UInt8.self)
            stream.src_size = raw.count
            var status = COMPRESSION_STATUS_OK
            while true {
                let produced = outBuf.withUnsafeMutableBufferPointer { buf -> Int in
                    stream.dst_ptr = buf.baseAddress!
                    stream.dst_size = buf.count
                    status = compression_stream_process(&stream, 0)
                    return buf.count - stream.dst_size
                }
                if produced > 0 { output.append(outBuf, count: produced) }
                if status == COMPRESSION_STATUS_END { break }
                if status == COMPRESSION_STATUS_ERROR { throw XLSXError.decompressionFailed }
                if produced == 0 && stream.src_size == 0 { break }
            }
        }
        return output
    }
}

private extension Data {
    func readUInt16(at offset: Int) -> UInt16 {
        withUnsafeBytes { $0.load(fromByteOffset: offset, as: UInt16.self).littleEndian }
    }
    func readUInt32(at offset: Int) -> UInt32 {
        withUnsafeBytes { $0.load(fromByteOffset: offset, as: UInt32.self).littleEndian }
    }
}

enum XLSXError: Error {
    case invalidArchive
    case entryNotFound(String)
    case decompressionFailed
}

// MARK: - XML 解析代理

private final class SharedStringsParser: NSObject, XMLParserDelegate {
    var strings: [String] = []
    private var current = ""
    private var collecting = false

    func parse(_ data: Data) {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        if elementName == "si" { current = "" }
        if elementName == "t" { collecting = true }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if collecting { current += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "t" { collecting = false }
        if elementName == "si" {
            strings.append(current)
            current = ""
        }
    }
}

private final class SheetParser: NSObject, XMLParserDelegate {
    private let shared: [String]
    var rows: [[String]] = []
    private var currentRow: [String] = []
    private var currentValue = ""
    private var cellType = ""
    private var collecting = false

    init(shared: [String]) { self.shared = shared }

    func parse(_ data: Data) {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        switch elementName {
        case "row":
            currentRow = []
        case "c":
            cellType = attributeDict["t"] ?? ""
            currentValue = ""
        case "v", "t":
            collecting = true
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if collecting { currentValue += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        switch elementName {
        case "v", "t":
            collecting = false
        case "c":
            var value = currentValue
            if cellType == "s", let idx = Int(value.trimmingCharacters(in: .whitespaces)),
               idx >= 0, idx < shared.count {
                value = shared[idx]
            }
            currentRow.append(value)
            currentValue = ""
        case "row":
            if !currentRow.isEmpty { rows.append(currentRow) }
        default:
            break
        }
    }
}

// MARK: - XLSX 导入入口

enum XLSXImporter {
    /// 把 xlsx 的每一行单元格拼成 `----` 分隔的文本，复用 AccountImporter 的识别逻辑
    static func parse(_ data: Data) -> ImportResult {
        do {
            let zip = try MiniZip(data)
            var shared: [String] = []
            if let ss = try? zip.data(for: "xl/sharedStrings.xml") {
                let p = SharedStringsParser()
                p.parse(ss)
                shared = p.strings
            }
            // 优先 sheet1（账号数据通常在第一个表），按名称排序取最小编号
            let sheetNames = zip.entries.keys
                .filter { $0.hasPrefix("xl/worksheets/sheet") && $0.hasSuffix(".xml") }
                .sorted()
            guard let sheetName = sheetNames.first,
                  let sheetData = try? zip.data(for: sheetName) else {
                return ImportResult()
            }
            let p = SheetParser(shared: shared)
            p.parse(sheetData)
            let text = p.rows.map { $0.joined(separator: "----") }
                            .joined(separator: "\n")
            return AccountImporter.parse(text)
        } catch {
            return ImportResult()
        }
    }
}
