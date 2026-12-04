import Foundation

/// 生成与「导入窗口模版.xlsx」完全一致的 xlsx。
///
/// 做法：把模板本身拆成部件放进 App 包里（TemplateParts），导出时
/// 原样搬用模板的 styles / sharedStrings / theme / 列宽 / 冻结窗格 /
/// 合并单元格 / 第二个「国家代码表」，只把 sheet1 里第 4 行往后的数据行换掉。
/// 因此导出文件的表头说明（第 1~3 行）与模板逐字节一致，不会被改写。
enum XLSXExporter {

    /// 账号平台
    static let accountPlatform = "https://www.vinted.com/member/login/email"

    /// 数据行里每个单元格沿用模板里的样式编号（4=正文，12=超链接式，13=备注换行）
    private static let dataCellStyles: [(String, Int)] = [
        ("C", 4), ("D", 4), ("E", 4), ("H", 12),
        ("I", 4), ("J", 4), ("L", 4), ("P", 13),
    ]

    static func make(profiles: [RegistrationProfile],
                     proxy: String,
                     refreshURL: String,
                     password: String) -> Data {

        var rowsXML = ""
        for (offset, p) in profiles.enumerated() {
            let r = 4 + offset
            var cells: [String: String] = [:]
            cells["C"] = accountPlatform
            cells["D"] = p.storeName
            cells["E"] = password
            cells["H"] = p.smsURL          // 打开指定网址：只放接码链接，不再拼 vinted 跳转
            cells["I"] = "socks5"
            cells["J"] = proxy
            cells["L"] = refreshURL

            var remark = [p.storeName, p.email, p.phone]
            if !p.zip.isEmpty { remark.append("邮编 " + p.zip) }
            if !p.smsURL.isEmpty { remark.append(p.smsURL) }
            cells["P"] = remark.filter { !$0.isEmpty }.joined(separator: "\n")

            rowsXML += "<row r=\"\(r)\" s=\"4\" customFormat=\"1\" ht=\"30\" customHeight=\"1\" spans=\"1:18\">"
            for (col, style) in dataCellStyles {
                guard let value = cells[col], !value.isEmpty else { continue }
                rowsXML += "<c r=\"\(col)\(r)\" s=\"\(style)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(escape(value))</t></is></c>"
            }
            rowsXML += "</row>"
        }

        guard let sheet = TemplateParts.shared.sheet1(rowsXML: rowsXML, profileCount: profiles.count) else {
            return legacyMake(profiles: profiles, proxy: proxy, refreshURL: refreshURL, password: password)
        }

        var zip = MiniZipWriter()
        for (name, body) in TemplateParts.shared.parts(sheet1: sheet) {
            zip.add(name, body)
        }
        return zip.build()
    }

    private static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count + 8)
        for ch in s {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&apos;"
            default:
                if let a = ch.asciiValue, a < 0x20, ch != "\n", ch != "\t" {
                    out.append(" ")
                } else {
                    out.append(ch)
                }
            }
        }
        return out
    }

    // MARK: - 兜底（模板资源缺失时才走）

    private static func legacyMake(profiles: [RegistrationProfile],
                                   proxy: String,
                                   refreshURL: String,
                                   password: String) -> Data {
        var rows: [(Int, [String: String], Set<Int>)] = []
        var headerCells: [String: String] = [:]
        var noteCells: [String: String] = [:]
        let cols = ["A", "B", "C", "D", "E", "F", "G", "H", "I",
                    "J", "K", "L", "M", "N", "O", "P", "Q", "R"]
        for (i, col) in cols.enumerated() {
            headerCells[col] = ImportTemplate.headers[i]
            noteCells[col] = ImportTemplate.notes[i]
        }
        rows.append((1, headerCells, []))
        rows.append((2, noteCells, [0, 7, 9, 15]))
        rows.append((3, ["A": ImportTemplate.thirdRowNote], [0]))

        for (offset, p) in profiles.enumerated() {
            var cells: [String: String] = [:]
            cells["C"] = accountPlatform
            cells["D"] = p.storeName
            cells["E"] = password
            cells["H"] = p.smsURL          // 打开指定网址：只放接码链接，不再拼 vinted 跳转
            cells["I"] = "socks5"
            cells["J"] = proxy
            cells["L"] = refreshURL
            var remark = [p.storeName, p.email, p.phone]
            if !p.zip.isEmpty { remark.append("邮编 " + p.zip) }
            if !p.smsURL.isEmpty { remark.append(p.smsURL) }
            cells["P"] = remark.filter { !$0.isEmpty }.joined(separator: "\n")
            rows.append((4 + offset, cells, [7, 15]))
        }

        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><cols>"
        let widths = [16, 14, 40, 18, 14, 12, 12, 60, 10, 42, 12, 44, 14, 14, 14, 52, 18, 12]
        for (i, w) in widths.enumerated() {
            xml += "<col min=\"\(i + 1)\" max=\"\(i + 1)\" width=\"\(w)\" customWidth=\"1\"/>"
        }
        xml += "</cols><sheetData>"
        for (rowIndex, cells, wrapped) in rows {
            xml += "<row r=\"\(rowIndex)\">"
            for col in cols {
                guard let value = cells[col], !value.isEmpty else { continue }
                let style = wrapped.contains(cols.firstIndex(of: col) ?? -1) ? " s=\"1\"" : ""
                xml += "<c r=\"\(col)\(rowIndex)\" t=\"inlineStr\"\(style)><is><t xml:space=\"preserve\">\(escape(value))</t></is></c>"
            }
            xml += "</row>"
        }
        xml += "</sheetData></worksheet>"

        var zip = MiniZipWriter()
        zip.add("[Content_Types].xml", legacyContentTypes)
        zip.add("_rels/.rels", legacyRootRels)
        zip.add("xl/workbook.xml", legacyWorkbook)
        zip.add("xl/_rels/workbook.xml.rels", legacyWorkbookRels)
        zip.add("xl/styles.xml", legacyStyles)
        zip.add("xl/worksheets/sheet1.xml", xml)
        return zip.build()
    }

    private static let legacyContentTypes = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/></Types>
    """

    private static let legacyRootRels = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>
    """

    private static let legacyWorkbook = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="导入窗口模版" sheetId="1" r:id="rId1"/></sheets></workbook>
    """

    private static let legacyWorkbookRels = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>
    """

    private static let legacyStyles = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border/></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0" applyAlignment="1"><alignment vertical="top" wrapText="1"/></xf></cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>
    """
}

// MARK: - 模板部件

/// App 包里携带的模板各部件（原 xlsx 的每个 entry 一一对应）。
final class TemplateParts {
    static let shared = TemplateParts()

    /// (xlsx 内的路径, 文件名, 顺序)
    private static let manifest: [(String, String)] = [
        ("[Content_Types].xml", "tpl_content_types"),
        ("_rels/.rels", "tpl_root_rels"),
        ("docProps/app.xml", "tpl_app"),
        ("docProps/core.xml", "tpl_core"),
        ("docProps/custom.xml", "tpl_custom"),
        ("xl/workbook.xml", "tpl_workbook"),
        ("xl/_rels/workbook.xml.rels", "tpl_workbook_rels"),
        ("xl/sharedStrings.xml", "tpl_sharedStrings"),
        ("xl/styles.xml", "tpl_styles"),
        ("xl/theme/theme1.xml", "tpl_theme1"),
        ("xl/worksheets/sheet1.xml", "tpl_sheet1"),
        ("xl/worksheets/sheet2.xml", "tpl_sheet2"),
    ]

    private var cache: [String: String] = [:]

    private init() {
        for (_, file) in TemplateParts.manifest {
            if let text = TemplateParts.load(file) { cache[file] = text }
        }
    }

    private static func load(_ name: String) -> String? {
        let bundle = Bundle.main
        var url = bundle.url(forResource: name, withExtension: "xml")
        if url == nil { url = bundle.url(forResource: name, withExtension: nil) }
        guard let u = url else { return nil }
        return try? String(contentsOf: u, encoding: .utf8)
    }

    /// 模板是否完整（缺一个就走兜底）
    var isComplete: Bool {
        TemplateParts.manifest.allSatisfy { cache[$0.1] != nil }
    }

    /// 用生成的数据行替换 sheet1 第 4 行之后的内容，前三行原样保留
    func sheet1(rowsXML: String, profileCount: Int) -> String? {
        guard isComplete, let raw = cache["tpl_sheet1"] else { return nil }
        guard let cut = raw.range(of: "<row r=\"4\""),
              let end = raw.range(of: "</sheetData>"),
              cut.lowerBound < end.lowerBound else { return nil }

        var head = String(raw[raw.startIndex..<cut.lowerBound])
        let tail = String(raw[end.lowerBound...])

        // 更新 <dimension ref="A1:R15"/>，只改这个属性值
        let lastRow = 3 + max(0, profileCount)
        if let dr = head.range(of: "<dimension ref=\"") {
            let valueStart = dr.upperBound
            if let closing = head[valueStart...].firstIndex(of: "\"") {
                head.replaceSubrange(valueStart..<closing, with: "A1:R\(lastRow)")
            }
        }
        return head + rowsXML + tail
    }

    /// 保序返回所有部件（sheet1 用传入的新内容）
    func parts(sheet1: String) -> [(String, String)] {
        TemplateParts.manifest.compactMap { (path, file) in
            if path == "xl/worksheets/sheet1.xml" { return (path, sheet1) }
            guard let body = cache[file] else { return nil }
            return (path, body)
        }
    }
}

// MARK: - 极简 zip（store 模式，不压缩）

struct MiniZipWriter {
    private struct Entry {
        let name: [UInt8]
        let size: UInt32
        let crc: UInt32
        let offset: UInt32
    }

    private var bytes: [UInt8] = []
    private var entries: [Entry] = []

    mutating func add(_ name: String, _ string: String) {
        add(name, Data(string.utf8))
    }

    mutating func add(_ name: String, _ data: Data) {
        let payload = [UInt8](data)
        let nameBytes = [UInt8](name.utf8)
        let crc = MiniZipWriter.crc32(payload)
        let offset = UInt32(bytes.count)

        bytes += MiniZipWriter.u32(0x0403_4b50)
        bytes += MiniZipWriter.u16(20)
        bytes += MiniZipWriter.u16(0x0800)      // 文件名 UTF-8
        bytes += MiniZipWriter.u16(0)           // 存储，不压缩
        bytes += MiniZipWriter.u16(0)           // 时间
        bytes += MiniZipWriter.u16(0x0021)      // 日期 1980-01-01
        bytes += MiniZipWriter.u32(crc)
        bytes += MiniZipWriter.u32(UInt32(payload.count))
        bytes += MiniZipWriter.u32(UInt32(payload.count))
        bytes += MiniZipWriter.u16(UInt16(nameBytes.count))
        bytes += MiniZipWriter.u16(0)
        bytes += nameBytes
        bytes += payload

        entries.append(Entry(name: nameBytes, size: UInt32(payload.count),
                             crc: crc, offset: offset))
    }

    func build() -> Data {
        let cdOffset = UInt32(bytes.count)
        var cd: [UInt8] = []
        for e in entries {
            cd += MiniZipWriter.u32(0x0201_4b50)
            cd += MiniZipWriter.u16(20)
            cd += MiniZipWriter.u16(20)
            cd += MiniZipWriter.u16(0x0800)
            cd += MiniZipWriter.u16(0)
            cd += MiniZipWriter.u16(0)
            cd += MiniZipWriter.u16(0x0021)
            cd += MiniZipWriter.u32(e.crc)
            cd += MiniZipWriter.u32(e.size)
            cd += MiniZipWriter.u32(e.size)
            cd += MiniZipWriter.u16(UInt16(e.name.count))
            cd += MiniZipWriter.u16(0)
            cd += MiniZipWriter.u16(0)
            cd += MiniZipWriter.u16(0)
            cd += MiniZipWriter.u16(0)
            cd += MiniZipWriter.u32(0)
            cd += MiniZipWriter.u32(e.offset)
            cd += e.name
        }
        var out = bytes
        out += cd
        out += MiniZipWriter.u32(0x0605_4b50)
        out += MiniZipWriter.u16(0)
        out += MiniZipWriter.u16(0)
        out += MiniZipWriter.u16(UInt16(entries.count))
        out += MiniZipWriter.u16(UInt16(entries.count))
        out += MiniZipWriter.u32(UInt32(cd.count))
        out += MiniZipWriter.u32(cdOffset)
        out += MiniZipWriter.u16(0)
        return Data(out)
    }

    private static func u16(_ v: UInt16) -> [UInt8] {
        [UInt8(v & 0xff), UInt8((v >> 8) & 0xff)]
    }

    private static func u32(_ v: UInt32) -> [UInt8] {
        [UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff)]
    }

    private static let crcTable: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) == 1 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    private static func crc32(_ data: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in data {
            c = crcTable[Int((c ^ UInt32(b)) & 0xff)] ^ (c >> 8)
        }
        return c ^ 0xFFFF_FFFF
    }
}
