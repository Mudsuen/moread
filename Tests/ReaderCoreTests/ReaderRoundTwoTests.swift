import XCTest
@testable import ReaderCore

final class ReaderRoundTwoTests: XCTestCase {
    func testChapterJumpAndMultiWordSearchShareOrdering() {
        let chapters = [Chapter(title: "第一节 Swift 导读", path: "a"), Chapter(title: "附录 12", path: "b")]
        XCTAssertEqual(chapters.matchingChapterIndices("  #2  "), [1])
        XCTAssertEqual(chapters.matchingChapterIndices("导读 swift"), [0])
        XCTAssertEqual(chapters.matchingChapterIndices("12"), [1])
        XCTAssertEqual(chapters.matchingChapterIndices("  "), [0, 1])
        for invalid in ["#0", "#-1", "#3"] {
            XCTAssertTrue(chapters.matchingChapterIndices(invalid).isEmpty)
        }
    }

    var root: URL!
    override func setUpWithError() throws { root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }
    func write(_ path: String, _ contents: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
    }

    func testLiteralPercentPathsSurviveDirectoryZipAndSavedLibrary() throws {
        try write("source/META-INF/container.xml", "<container><rootfiles><rootfile full-path='OEBPS/book%2520name.opf'/></rootfiles></container>")
        try write("source/OEBPS/book%20name.opf", "<package><metadata><title>Percent</title></metadata><manifest><item id='c' href='chapter%2520one.xhtml?query=1#start' media-type='application/xhtml+xml'/><item id='toc' href='toc.xhtml' media-type='application/xhtml+xml' properties='nav'/></manifest><spine><itemref idref='c'/></spine></package>")
        try write("source/OEBPS/toc.xhtml", "<html xmlns:epub='http://www.idpf.org/2007/ops'><body><nav epub:type='toc'><a href='chapter%2520one.xhtml#start'>Correct chapter</a></nav></body></html>")
        try write("source/OEBPS/chapter%20one.xhtml", "<html><body><p>Literal percent target</p></body></html>")
        try write("source/OEBPS/chapter one.xhtml", "<html><body><p>Wrong space target</p></body></html>")
        let source = root.appendingPathComponent("source"), archive = root.appendingPathComponent("book.epub")
        let zip = Process(); zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip"); zip.arguments = ["-qr", archive.path, "META-INF", "OEBPS"]; zip.currentDirectoryURL = source
        try zip.run(); zip.waitUntilExit(); XCTAssertEqual(zip.terminationStatus, 0)
        for input in [source, archive] {
            let book = try EPUB.importBook(from: input, library: root.appendingPathComponent(UUID().uuidString))
            XCTAssertEqual(book.chapters.first?.path, "OEBPS/chapter%20one.xhtml")
            XCTAssertEqual(book.chapters.first?.title, "Correct chapter")
            var library = LibraryState(); library.books = [book]; library.selectedBook = book.id
            let json = root.appendingPathComponent("library.json"); try library.save(to: json)
            let restored = try LibraryState.load(from: json)
            XCTAssertEqual(try restored.books[0].text(at: 0), "Literal percent target")
        }
        XCTAssertEqual(try EPUB.relativePath(for: "%252e%252e/ch.xhtml", from: root, under: root), "%2e%2e/ch.xhtml")
        XCTAssertEqual(try EPUB.relativePath(for: "中文%20%25.xhtml#part", from: root, under: root), "中文 %.xhtml")
        XCTAssertEqual(try EPUB.safeURL("%2e%2e/ch.xhtml", under: root).lastPathComponent, "ch.xhtml")
        for reference in ["%2e%2e/outside", "%2Fetc/passwd", "https://example.org/ch.xhtml", "broken%zz.xhtml"] {
            XCTAssertThrowsError(try EPUB.relativePath(for: reference, from: root, under: root))
        }
    }

    func testStrictUTF8UTF16AndCDATAHaveIdenticalText() throws {
        let body = "<html><body><p>中文🙂 &nbsp;&mdash;</p><p><![CDATA[&nbsp; &mdash; &amp; 中文🙂]]></p><p>&amp;nbsp; &amp;mdash;</p></body></html>"
        let expected = "中文🙂 \u{00A0}—\n\n&nbsp; &mdash; &amp; 中文🙂\n\n&nbsp; &mdash;"
        let utf8 = Data(("<?xml version='1.0' encoding='UTF-8'?>" + body).utf8)
        var le = Data([0xFF, 0xFE]); le.append(("<?xml version='1.0' encoding='UTF-16'?>" + body).data(using: .utf16LittleEndian)!)
        var be = Data([0xFE, 0xFF]); be.append(("<?xml version='1.0' encoding='UTF-16BE'?>" + body).data(using: .utf16BigEndian)!)
        for data in [utf8, le, be] { XCTAssertEqual(try EPUB.plainText(data), expected) }
        var invalid = Data("<html><body>bad ".utf8); invalid.append(0xFF); invalid.append(Data(" byte</body></html>".utf8))
        XCTAssertThrowsError(try EPUB.plainText(invalid))
        var mismatch = Data([0xFF, 0xFE]); mismatch.append(("<?xml version='1.0' encoding='UTF-8'?>" + body).data(using: .utf16LittleEndian)!)
        XCTAssertThrowsError(try EPUB.plainText(mismatch))
        XCTAssertThrowsError(try EPUB.plainText(Data([0xFF, 0xFE, 0x00, 0xD8])))
        XCTAssertThrowsError(try EPUB.plainText(Data(("<?xml version='1.0' encoding='ISO-8859-1'?>" + body).utf8)))
        let contexts = "<?xml version='1.0'?><!-- &nbsp; --><?sample &mdash;?><html><body><p><![CDATA[&nbsp;]]></p><p>&nbsp;</p></body></html>"
        let normalized = try EPUB.normalizedXML(Data(contexts.utf8))
        XCTAssertTrue(normalized.contains("<!-- &nbsp; --><?sample &mdash;?>"))
        XCTAssertTrue(normalized.contains("<![CDATA[&nbsp;]]>"))
        XCTAssertTrue(normalized.contains("<p>&#160;</p>"))
    }

    func testSourceWhitespaceBreaksPreAndTableStructureAreDistinct() throws {
        let source = "<html><body>\n<p>Hello\n    <em>world</em></p><p>A<br/>B</p><pre>if x:\n    print(x)\n\nend</pre><h5>Heading</h5><table><tr><th>A</th><th>B</th></tr><tr><td>C</td><td>D</td></tr></table>\n</body></html>"
        XCTAssertEqual(try EPUB.plainText(Data(source.utf8)), "Hello world\n\nA\nB\n\nif x:\n    print(x)\n\nend\n\nHeading\n\nA\tB\n\nC\tD")
        XCTAssertEqual(try EPUB.plainText(Data("<html><body><p>Hello world</p></body></html>".utf8)), "Hello world")
    }

    func testExistingPositionsExplicitlyCarryLegacyExtractionVersion() throws {
        let old = try JSONDecoder().decode(ReadingPosition.self, from: Data(#"{"chapter":3,"character":891}"#.utf8))
        XCTAssertEqual(old.character, 891); XCTAssertTrue(old.requiresTextMigration)
        let migrated = ReadingPosition(chapter: old.chapter, character: 0, legacyCharacter: old.character, legacyChapter: old.chapter)
        let restored = try JSONDecoder().decode(ReadingPosition.self, from: JSONEncoder().encode(migrated))
        XCTAssertFalse(restored.requiresTextMigration); XCTAssertEqual(restored.chapter, 3); XCTAssertEqual(restored.character, 0); XCTAssertEqual(restored.legacyCharacter, 891); XCTAssertEqual(restored.legacyChapter, 3)
    }

    func testExpandedHTML4EntitiesAndEntityFreeFastPath() throws {
        let html = """
        <html><body>
        <p>A&ensp;B&emsp;C&middot;D&copy;&reg;&times;&deg;&bull;&laquo;引&raquo;&shy;&hellip;&mdash;&ndash;&lsquo;a&rsquo;&ldquo;b&rdquo;&euro;&trade;&alpha;&rarr;</p>
        <p>&amp;copy; &amp;emsp;</p>
        <p><![CDATA[&copy;&emsp;]]></p>
        </body></html>
        """
        let extracted = try EPUB.plainText(Data(html.utf8))
        XCTAssertEqual(
            extracted,
            "A\u{2002}B\u{2003}C\u{00B7}D\u{00A9}\u{00AE}\u{00D7}\u{00B0}\u{2022}\u{00AB}引\u{00BB}\u{00AD}\u{2026}\u{2014}\u{2013}\u{2018}a\u{2019}\u{201C}b\u{201D}\u{20AC}\u{2122}\u{03B1}\u{2192}\n\n&copy; &emsp;\n\n&copy;&emsp;"
        )
        let plain = "<html><body><p>无实体快速路径测试</p></body></html>"
        XCTAssertEqual(try EPUB.normalizedXML(Data(plain.utf8)), plain)
        XCTAssertEqual(try EPUB.plainText(Data(plain.utf8)), "无实体快速路径测试")
    }

    func testEPUBParserEdgeCasesNavResetNCXFirstNonEmptyCoverResilientMultiCreatorAndPrimaryTitle() throws {
        try write("META-INF/container.xml", "<container><rootfiles><rootfile full-path='OEBPS/book.opf'/></rootfiles></container>")
        try write("OEBPS/book.opf", """
        <package xmlns:dc="http://purl.org/dc/elements/1.1/">
          <metadata>
            <dc:title>主书名</dc:title>
            <dc:title>副标题</dc:title>
            <dc:creator>作者甲</dc:creator>
            <dc:creator>作者乙</dc:creator>
          </metadata>
          <manifest>
            <item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/>
            <item id="c2" href="c2.xhtml" media-type="application/xhtml+xml"/>
            <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="cov" href="../../outside-cover.jpg" media-type="image/jpeg" properties="cover-image"/>
          </manifest>
          <spine toc="ncx">
            <itemref idref="c1"/>
            <itemref idref="c2"/>
          </spine>
        </package>
        """)
        try write("OEBPS/toc.ncx", """
        <ncx><navMap>
          <navPoint><navLabel><text>   </text></navLabel><content src="c1.xhtml"/></navPoint>
          <navPoint><navLabel><text>第一章 正名</text></navLabel><content src="c1.xhtml"/>
            <navPoint><navLabel><text>子节不该覆盖</text></navLabel><content src="c1.xhtml#sub1"/></navPoint>
          </navPoint>
        </navMap></ncx>
        """)
        try write("OEBPS/nav.xhtml", """
        <html xmlns:epub="http://www.idpf.org/2007/ops"><body>
          <nav epub:type="toc">
            <a href="https://example.com/external">外链</a>不应混入下一章
            <a href="c2.xhtml">第二章&nbsp;&mdash;&nbsp;正文</a>
          </nav>
        </body></html>
        """)
        try write("OEBPS/c1.xhtml", "<html><body><p>第一章内容</p></body></html>")
        try write("OEBPS/c2.xhtml", "<html><body><p>第二章内容</p></body></html>")

        let book = try EPUB.load(directory: root)
        XCTAssertEqual(book.title, "主书名")
        XCTAssertEqual(book.author, "作者甲 / 作者乙")
        XCTAssertNil(book.cover, "Invalid optional cover href should degrade cleanly to nil")
        XCTAssertEqual(book.chapters.map(\.title), ["第一章 正名", "第二章\u{00A0}—\u{00A0}正文"])
    }

    func testEncryptionInspectsPerEncryptedDataAndZipBombCap() throws {
        let fontOnly = root.appendingPathComponent("font-only.xml")
        try """
        <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
          <enc:EncryptedData><enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/></enc:EncryptedData>
          <enc:EncryptedData><enc:EncryptionMethod Algorithm="http://ns.adobe.com/pdf/enc#RC"/></enc:EncryptedData>
        </encryption>
        """.write(to: fontOnly, atomically: true, encoding: .utf8)
        XCTAssertNoThrow(try EPUB.validateEncryption(at: fontOnly))

        let mixedDRM = root.appendingPathComponent("mixed-drm.xml")
        try """
        <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
          <enc:EncryptedData><enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/></enc:EncryptedData>
          <enc:EncryptedData><enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes128-cbc"/></enc:EncryptedData>
        </encryption>
        """.write(to: mixedDRM, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try EPUB.validateEncryption(at: mixedDRM))

        let missingMethod = root.appendingPathComponent("missing-method.xml")
        try "<encryption><EncryptedData/></encryption>".write(to: missingMethod, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try EPUB.validateEncryption(at: missingMethod))

        let safeZipInfo = """
        Archive:  /tmp/sample.epub
        Zip file size: 278 bytes, number of entries: 2
        ?rw-------  2.0 unx     1000 b-       11 defN 26-Dec-20 18:02 META-INF/container.xml
        ?rw-------  2.0 unx     2500 b-       19 defN 26-Dec-20 18:02 OEBPS/ch1.xhtml
        2 files, 3500 bytes uncompressed, 30 bytes compressed:  99.1%
        """
        XCTAssertNoThrow(try EPUB.validateZipInfo(safeZipInfo, maxUncompressedBytes: 10_000))
        XCTAssertThrowsError(try EPUB.validateZipInfo(safeZipInfo, maxUncompressedBytes: 2_000))

        let symlinkZipInfo = """
        Archive:  /tmp/link.epub
        lrwxr-xr-x  2.0 unx       10 b-       10 stor 26-Dec-20 18:02 OEBPS/link
        1 file, 10 bytes uncompressed, 10 bytes compressed:  0.0%
        """
        XCTAssertThrowsError(try EPUB.validateZipInfo(symlinkZipInfo))
    }
}
