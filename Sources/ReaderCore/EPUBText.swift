import Foundation

extension EPUB {
    public static let textVersion = 2

    private static let blockElements: Set<String> = [
        "p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "li", "blockquote",
        "section", "article", "header", "footer", "ul", "ol", "table", "tr", "pre"
    ]
    private static let xmlEncodingDeclarationRegex = try! NSRegularExpression(
        pattern: #"^<\?xml\s[^?]*\bencoding\s*=\s*(['"])([^'"]+)\1"#,
        options: .caseInsensitive
    )
    /// Standard HTML 4.01 / XHTML 1.0 named character entities (excluding the 5 XML
    /// predefined entities amp, lt, gt, quot, apos so escaped XML remains intact).
    private static let htmlEntities: [String: Int] = [
        // ISO 8859-1 / Latin-1 (160...255)
        "nbsp": 160, "iexcl": 161, "cent": 162, "pound": 163, "curren": 164,
        "yen": 165, "brvbar": 166, "sect": 167, "uml": 168, "copy": 169,
        "ordf": 170, "laquo": 171, "not": 172, "shy": 173, "reg": 174,
        "macr": 175, "deg": 176, "plusmn": 177, "sup2": 178, "sup3": 179,
        "acute": 180, "micro": 181, "para": 182, "middot": 183, "cedil": 184,
        "sup1": 185, "ordm": 186, "raquo": 187, "frac14": 188, "frac12": 189,
        "frac34": 190, "iquest": 191, "Agrave": 192, "Aacute": 193, "Acirc": 194,
        "Atilde": 195, "Auml": 196, "Aring": 197, "AElig": 198, "Ccedil": 199,
        "Egrave": 200, "Eacute": 201, "Ecirc": 202, "Euml": 203, "Igrave": 204,
        "Iacute": 205, "Icirc": 206, "Iuml": 207, "ETH": 208, "Ntilde": 209,
        "Ograve": 210, "Oacute": 211, "Ocirc": 212, "Otilde": 213, "Ouml": 214,
        "times": 215, "Oslash": 216, "Ugrave": 217, "Uacute": 218, "Ucirc": 219,
        "Uuml": 220, "Yacute": 221, "THORN": 222, "szlig": 223, "agrave": 224,
        "aacute": 225, "acirc": 226, "atilde": 227, "auml": 228, "aring": 229,
        "aelig": 230, "ccedil": 231, "egrave": 232, "eacute": 233, "ecirc": 234,
        "euml": 235, "igrave": 236, "iacute": 237, "icirc": 238, "iuml": 239,
        "eth": 240, "ntilde": 241, "ograve": 242, "oacute": 243, "ocirc": 244,
        "otilde": 245, "ouml": 246, "divide": 247, "oslash": 248, "ugrave": 249,
        "uacute": 250, "ucirc": 251, "uuml": 252, "yacute": 253, "thorn": 254,
        "yuml": 255,
        // Latin Extended-A, Spacing Modifier Letters, General Punctuation
        "OElig": 338, "oelig": 339, "Scaron": 352, "scaron": 353, "Yuml": 376,
        "fnof": 402, "circ": 710, "tilde": 732,
        "ensp": 8194, "emsp": 8195, "thinsp": 8201, "zwnj": 8204, "zwj": 8205,
        "lrm": 8206, "rlm": 8207, "ndash": 8211, "mdash": 8212, "lsquo": 8216,
        "rsquo": 8217, "sbquo": 8218, "ldquo": 8220, "rdquo": 8221, "bdquo": 8222,
        "dagger": 8224, "Dagger": 8225, "bull": 8226, "hellip": 8230, "permil": 8240,
        "prime": 8242, "Prime": 8243, "lsaquo": 8249, "rsaquo": 8250, "oline": 8254,
        "frasl": 8260, "euro": 8364,
        // Greek
        "Alpha": 913, "Beta": 914, "Gamma": 915, "Delta": 916, "Epsilon": 917,
        "Zeta": 918, "Eta": 919, "Theta": 920, "Iota": 921, "Kappa": 922,
        "Lambda": 923, "Mu": 924, "Nu": 925, "Xi": 926, "Omicron": 927,
        "Pi": 928, "Rho": 929, "Sigma": 931, "Tau": 932, "Upsilon": 933,
        "Phi": 934, "Chi": 935, "Psi": 936, "Omega": 937,
        "alpha": 945, "beta": 946, "gamma": 947, "delta": 948, "epsilon": 949,
        "zeta": 950, "eta": 951, "theta": 952, "iota": 953, "kappa": 954,
        "lambda": 955, "mu": 956, "nu": 957, "xi": 958, "omicron": 959,
        "pi": 960, "rho": 961, "sigmaf": 962, "sigma": 963, "tau": 964,
        "upsilon": 965, "phi": 966, "chi": 967, "psi": 968, "omega": 969,
        "thetasym": 977, "upsih": 978, "piv": 982,
        // Letterlike, Arrows, Math, Technical, Geometric, Misc Symbols
        "image": 8465, "weierp": 8472, "real": 8476, "trade": 8482, "alefsym": 8501,
        "larr": 8592, "uarr": 8593, "rarr": 8594, "darr": 8595, "harr": 8596,
        "crarr": 8629, "lArr": 8656, "uArr": 8657, "rArr": 8658, "dArr": 8659,
        "hArr": 8660,
        "forall": 8704, "part": 8706, "exist": 8707, "empty": 8709, "nabla": 8711,
        "isin": 8712, "notin": 8713, "ni": 8715, "prod": 8719, "sum": 8721,
        "minus": 8722, "lowast": 8727, "radic": 8730, "prop": 8733, "infin": 8734,
        "ang": 8736, "and": 8743, "or": 8744, "cap": 8745, "cup": 8746,
        "int": 8747, "there4": 8756, "sim": 8764, "cong": 8773, "asymp": 8776,
        "ne": 8800, "equiv": 8801, "le": 8804, "ge": 8805, "sub": 8834,
        "sup": 8835, "nsub": 8836, "sube": 8838, "supe": 8839, "oplus": 8853,
        "otimes": 8855, "perp": 8869, "sdot": 8901,
        "lceil": 8968, "rceil": 8969, "lfloor": 8970, "rfloor": 8971,
        "lang": 9001, "rang": 9002, "loz": 9674,
        "spades": 9824, "clubs": 9827, "hearts": 9829, "diams": 9830
    ]

    public static func plainText(_ data: Data) throws -> String {
        let source = try normalizedXML(data)
        let output = PlainTextOutput()
        var depth = 0, bodyDepth = 0, ignoredDepth = 0, preDepth = 0
        let blocks = Self.blockElements
        let parser = XML()
        parser.start = { name, attributes in
            depth += 1
            if name == "body" { bodyDepth = depth }
            if ignoredDepth == 0, name == "script" || name == "style" || attributes["hidden"] != nil || (attributes["style"] ?? "").replacingOccurrences(of: " ", with: "").contains("display:none") { ignoredDepth = depth }
            guard bodyDepth > 0, ignoredDepth == 0 else { return }
            if name == "br" { output.boundary(1) }
            else if blocks.contains(name) { output.boundary(2) }
            if name == "pre", preDepth == 0 { preDepth = depth }
        }
        parser.text = { text in
            if bodyDepth > 0, ignoredDepth == 0 { output.append(text, preformatted: preDepth > 0) }
        }
        parser.end = { name in
            if bodyDepth > 0, ignoredDepth == 0 {
                if blocks.contains(name) { output.boundary(2) }
                else if name == "td" || name == "th" { output.cellBoundary() }
            }
            if depth == preDepth { preDepth = 0 }
            if depth == ignoredDepth { ignoredDepth = 0 }
            if depth == bodyDepth { bodyDepth = 0 }
            depth -= 1
        }
        try parser.parse(Data(source.utf8))
        return output.text
    }

    /// EPUB XML resources support UTF-8/UTF-16. Decode strictly once and keep the
    /// declaration consistent with the UTF-8 bytes supplied to XMLParser.
    static func normalizedXML(_ data: Data) throws -> String {
        try Task.checkCancellation()
        let bytes = Array(data.prefix(4))
        var start = 0
        let encoding: String.Encoding
        let kind: String
        if bytes.starts(with: [0, 0, 0xFE, 0xFF]) || bytes.starts(with: [0xFF, 0xFE, 0, 0]) {
            throw ReaderError.invalid("EPUB 文字编码不受支持")
        } else if bytes.starts(with: [0xFF, 0xFE]) {
            encoding = .utf16LittleEndian; kind = "UTF-16LE"; start = 2
        } else if bytes.starts(with: [0xFE, 0xFF]) {
            encoding = .utf16BigEndian; kind = "UTF-16BE"; start = 2
        } else if bytes.count >= 4, bytes[0] == 0x3C, bytes[1] == 0, bytes[3] == 0 {
            encoding = .utf16LittleEndian; kind = "UTF-16LE"
        } else if bytes.count >= 4, bytes[0] == 0, bytes[1] == 0x3C, bytes[2] == 0 {
            encoding = .utf16BigEndian; kind = "UTF-16BE"
        } else {
            encoding = .utf8; kind = "UTF-8"
            if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { start = 3 }
        }
        let payload = data.dropFirst(start)
        if kind != "UTF-8" { try validateUTF16(Array(payload), littleEndian: kind == "UTF-16LE") }
        guard var source = String(data: payload, encoding: encoding) else { throw ReaderError.invalid("EPUB 文字编码无效") }
        if let match = Self.xmlEncodingDeclarationRegex.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)), let range = Range(match.range(at: 2), in: source) {
            let declared = source[range].uppercased()
            guard declared == kind || (declared == "UTF-16" && kind.hasPrefix("UTF-16")) else { throw ReaderError.invalid("EPUB 文字编码与声明不一致") }
            source.replaceSubrange(range, with: "UTF-8")
        }
        return try normalizeEntities(source)
    }

    private static func validateUTF16(_ bytes: [UInt8], littleEndian: Bool) throws {
        guard bytes.count.isMultiple(of: 2) else { throw ReaderError.invalid("EPUB UTF-16 文字编码无效") }
        func unit(_ i: Int) -> UInt16 { littleEndian ? UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8 : UInt16(bytes[i]) << 8 | UInt16(bytes[i + 1]) }
        var index = 0
        while index < bytes.count {
            let value = unit(index); index += 2
            if (0xD800...0xDBFF).contains(value) {
                guard index < bytes.count, (0xDC00...0xDFFF).contains(unit(index)) else { throw ReaderError.invalid("EPUB UTF-16 文字编码无效") }
                index += 2
            } else if (0xDC00...0xDFFF).contains(value) { throw ReaderError.invalid("EPUB UTF-16 文字编码无效") }
        }
    }

    private static func normalizeEntities(_ source: String) throws -> String {
        try Task.checkCancellation()
        guard source.contains("&") else { return source }
        let entities = Self.htmlEntities
        var result = "", index = source.startIndex, checked = 0
        result.reserveCapacity(source.utf8.count)
        while index < source.endIndex {
            checked += 1
            if checked.isMultiple(of: 4096) { try Task.checkCancellation() }
            let tail = source[index...]
            let terminator: String? = tail.hasPrefix("<![CDATA[") ? "]]>" : (tail.hasPrefix("<!--") ? "-->" : (tail.hasPrefix("<?") ? "?>" : nil))
            if let terminator {
                let end = tail.range(of: terminator)?.upperBound ?? source.endIndex
                result += source[index..<end]; index = end; continue
            }
            if tail.hasPrefix("<!DOCTYPE") {
                var end = index, quote: Character?, brackets = 0
                while end < source.endIndex {
                    let character = source[end]; end = source.index(after: end)
                    if let current = quote { if character == current { quote = nil }; continue }
                    if character == "\"" || character == "'" { quote = character }
                    else if character == "[" { brackets += 1 }
                    else if character == "]" { brackets -= 1 }
                    else if character == ">", brackets == 0 { break }
                }
                result += source[index..<end]; index = end; continue
            }
            if source[index] == "&" {
                let nameStart = source.index(after: index)
                var cursor = nameStart
                var scanned = 0
                var matchedSemi: String.Index?
                while cursor < source.endIndex && scanned < 10 {
                    let ch = source[cursor]
                    if ch == ";" {
                        matchedSemi = cursor
                        break
                    }
                    guard ch.isASCII && (ch.isLetter || ch.isNumber) else { break }
                    cursor = source.index(after: cursor)
                    scanned += 1
                }
                if let semi = matchedSemi, scanned > 0,
                   let codePoint = entities[String(source[nameStart..<semi])] {
                    result += "&#\(codePoint);"
                    index = source.index(after: semi)
                    continue
                }
            }
            result.append(source[index])
            index = source.index(after: index)
        }
        return result
    }
}

private final class PlainTextOutput {
    var text = ""
    private var lineBreaks = 0, space = false, cell = false
    func boundary(_ count: Int) { lineBreaks = max(lineBreaks, count); space = false; cell = false }
    func cellBoundary() { cell = true; space = false }
    private func flush() {
        if !text.isEmpty {
            if lineBreaks > 0 {
                let existing = text.hasSuffix("\n\n") ? 2 : (text.hasSuffix("\n") ? 1 : 0)
                if lineBreaks > existing { text += String(repeating: "\n", count: lineBreaks - existing) }
            } else if cell { text += "\t" }
            else if space, !text.hasSuffix("\n"), !text.hasSuffix(" ") { text += " " }
        }
        lineBreaks = 0; space = false; cell = false
    }
    func append(_ value: String, preformatted: Bool) {
        if preformatted { flush(); text += value; return }
        for character in value {
            if character == " " || character == "\t" || character == "\r" || character == "\n" { space = true }
            else { flush(); text.append(character) }
        }
    }
}
