import Foundation

/// 生成与「导入窗口模版.xlsx」一致格式的 xlsx（前三行是模板说明，第 4 行起是店铺数据）。
/// 不依赖第三方库：自己写一个 store 模式的 zip，再拼 SpreadsheetML。
enum XLSXExporter {

    /// 账号平台
    static let accountPlatform = "https://www.vinted.com/member/login/email"
    /// 打开指定网址里的注册跳转
    static let signupURL = "https://www.vinted.com/member/login/email?ref_url=%2Fusers%2Fverification%2Fphone%2Fnew%3Fref_url%3D%252Fsettings%252Faccount"

    static func make(profiles: [RegistrationProfile],
                     proxy: String,
                     refreshURL: String,
                     password: String) -> Data {
        var rows: [(Int, [String: String], Set<Int>)] = []

        // 第 1~3 行：原样抄模板
        var headerCells: [String: String] = [:]
        var noteCells: [String: String] = [:]
        for (i, col) in columnLetters.enumerated() {
            headerCells[col] = ImportTemplate.headers[i]
            noteCells[col] = ImportTemplate.notes[i]
        }
        rows.append((1, headerCells, []))
        rows.append((2, noteCells, [0, 7, 9, 15]))   // 说明文字换行显示
        rows.append((3, ["A": ImportTemplate.thirdRowNote], [0]))

        // 第 4 行起：店铺数据
        for (offset, p) in profiles.enumerated() {
            var cells: [String: String] = [:]
            cells["C"] = accountPlatform
            cells["D"] = p.storeName
            cells["E"] = password
            cells["H"] = p.smsURL.isEmpty ? signupURL : "\(signupURL),\(p.smsURL)"
            cells["I"] = "socks5"
            cells["J"] = proxy
            cells["L"] = refreshURL

            var remark = [p.storeName, p.email, p.phone]
            if !p.smsURL.isEmpty { remark.append(p.smsURL) }
            cells["P"] = remark.filter { !$0.isEmpty }.joined(separator: "\n")

            rows.append((4 + offset, cells, [7, 15]))
        }

        let sheet = worksheetXML(rows: rows)

        var zip = MiniZipWriter()
        zip.add("[Content_Types].xml", contentTypesXML)
        zip.add("_rels/.rels", rootRelsXML)
        zip.add("xl/workbook.xml", workbookXML)
        zip.add("xl/_rels/workbook.xml.rels", workbookRelsXML)
        zip.add("xl/styles.xml", stylesXML)
        zip.add("xl/worksheets/sheet1.xml", sheet)
        return zip.build()
    }

    // MARK: - 列

    private static let columnLetters = ["A", "B", "C", "D", "E", "F", "G", "H", "I",
                                        "J", "K", "L", "M", "N", "O", "P", "Q", "R"]
    private static let columnWidths = [16, 14, 40, 18, 14, 12, 12, 60, 10,
                                       42, 12, 44, 14, 14, 14, 52, 18, 12]

    // MARK: - Sheet

    private static func worksheetXML(rows: [(Int, [String: String], Set<Int>)]) -> String {
        var xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><cols>
        """
        for (i, w) in columnWidths.enumerated() {
            xml += "<col min=\"\(i + 1)\" max=\"\(i + 1)\" width=\"\(w)\" customWidth=\"1\"/>"
        }
        xml += "</cols><sheetData>"

        for (rowIndex, cells, wrapped) in rows {
            xml += "<row r=\"\(rowIndex)\">"
            for col in columnLetters {
                guard let value = cells[col], !value.isEmpty else { continue }
                let style = wrapped.contains(columnLetters.firstIndex(of: col) ?? -1) ? " s=\"1\"" : ""
                xml += "<c r=\"\(col)\(rowIndex)\" t=\"inlineStr\"\(style)><is><t xml:space=\"preserve\">\(escape(value))</t></is></c>"
            }
            xml += "</row>"
        }
        xml += "</sheetData></worksheet>"
        return xml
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

    // MARK: - 固定部件

    private static let contentTypesXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/></Types>
    """

    private static let rootRelsXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>
    """

    private static let workbookXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="导入窗口模版" sheetId="1" r:id="rId1"/></sheets></workbook>
    """

    private static let workbookRelsXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>
    """

    private static let stylesXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border/></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0" applyAlignment="1"><alignment vertical="top" wrapText="1"/></xf></cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>
    """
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
