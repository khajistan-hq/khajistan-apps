import XCTest
@testable import KhajistanCore

final class MediaFilePolicyTests: XCTestCase {
    func testVideoDownloadsAreBlockedByEachIndependentSignal() {
        let safe = URL(string: "https://khajistan-archive.pages.dev/document.pdf")!
        for (url, page, mime, filename) in [
            ("https://customer-x.cloudflarestream.com/token/downloads/default.mp4", "/about.html", "application/pdf", "book.pdf"),
            (safe.absoluteString, "/film/volume-1", "application/pdf", "book.pdf"),
            (safe.absoluteString, "/about.html", "video/mp4", "book.pdf"),
            (safe.absoluteString, "/about.html", "application/pdf", "FILM.MOV"),
            ("blob:https://khajistan-archive.pages.dev/object", "/film/volume-1", "application/pdf", "book.pdf")
        ] {
            XCTAssertFalse(MediaFilePolicy.allowsBrowserDownload(url: URL(string: url),
                page: URL(string: "https://khajistan-archive.pages.dev" + page), mime: mime, filename: filename))
        }
        XCTAssertTrue(MediaFilePolicy.allowsBrowserDownload(url: safe, page: nil, mime: "application/pdf", filename: "book.pdf"))
    }

    func testDisguisedVideoIsBlockedAndOtherDocumentsRetainExport() {
        let mp4 = Data([0, 0, 0, 24] + Array("ftypisom".utf8))
        XCTAssertFalse(MediaFilePolicy.hasExportableHeader(mp4, extension: "pdf"))
        XCTAssertFalse(MediaFilePolicy.hasExportableHeader(Data("#EXTM3U".utf8), extension: "jpg"))
        XCTAssertTrue(MediaFilePolicy.hasExportableHeader(Data("PK-document".utf8), extension: "zip"))
        XCTAssertTrue(MediaFilePolicy.hasExportableHeader(Data("A plain text document".utf8), extension: "txt"))
        XCTAssertTrue(MediaFilePolicy.allowsBrowserDownload(url: URL(string: "https://example.test/book.pdf"),
            page: nil, mime: "application/octet-stream", filename: "book.pdf"))
        XCTAssertFalse(MediaFilePolicy.hasExportableHeader(Data("%PDF-1.7".utf8), extension: "mp4"))
        XCTAssertTrue(MediaFilePolicy.hasExportableHeader(Data("%PDF-1.7".utf8), extension: "PDF"))
    }

    func testStillImagesInAnIsoBoxAreKeptAndVideoIsNot() {
        // The first 512 bytes of real 800x600 photos from Apple's encoder (sips): ftyp, meta, and
        // an mdat box that starts inside the bytes read (HEIC at 430, AVIF at 325).
        let heic = Data(base64Encoded: "AAAAJGZ0eXBoZWljAAAAAG1pZjFNaVBybWlhZk1pSEJoZWljAAABhm1ldGEAAAAAAAAAIWhkbHIAAAAAAAAAAHBpY3QAAAAAAAAAAAAAAAAAAAAAJGRpbmYAAAAcZHJlZgAAAAAAAAABAAAADHVybCAAAAABAAAADnBpdG0AAAAAAAEAAAAjaWluZgAAAAAAAQAAABVpbmZlAgAAAAABAABodmMxAAAAAOZpcHJwAAAAxWlwY28AAAATY29scm5jbHgAAgACAAaAAAAADGNsbGkAywBAAAAAFGlzcGUAAAAAAAADIAAAAlgAAAAJaXJvdAAAAAAQcGl4aQAAAAADCAgIAAAAcWh2Y0MBA3AAAACwAAAAAABa8AD8/fj4AAALA6AAAQAXQAEMAf//A3AAAAMAsAAAAwAAAwBacCShAAEAI0IBAQNwAAADALAAAAMAAAMAWqAGQgCYfLiHuRZVNwICBgCAogABAAlEAcBhcshEU2QAAAAZaXBtYQAAAAAAAAABAAEGgQIDBYaEAAAAHmlsb2MAAAAARAAAAQABAAAAAQAAAboAAAEeAAAAAW1kYXQAAAAAAAABLgAAARooAa+EzQqJIoHHGmFlkkkEEEEQRoF8//y2F/7n7L7S+j7Fv2elHskxrwGhYcAAAAMAAAMBDT5txfzjiovyvzTeCAA=")!
        let avif = Data(base64Encoded: "AAAAIGZ0eXBhdmlmAAAAAE1pUHJhdmlmbWlhZm1pZjEAAAEhbWV0YQAAAAAAAAAhaGRscgAAAAAAAAAAcGljdAAAAAAAAAAAAAAAAAAAAAAkZGluZgAAABxkcmVmAAAAAAAAAAEAAAAMdXJsIAAAAAEAAAAOcGl0bQAAAAAAAQAAACNpaW5mAAAAAAABAAAAFWluZmUCAAAAAAEAAGF2MDEAAAAAgWlwcnAAAABgaXBjbwAAABNjb2xybmNseAACAAIABoAAAAAMY2xsaQDLAEAAAAAUaXNwZQAAAAAAAAMgAAACWAAAAAlpcm90AAAAABBwaXhpAAAAAAMICAgAAAAMYXYxQ4EEDAAAAAAZaXBtYQAAAAAAAAABAAEGgQIDBYaEAAAAHmlsb2MAAAAARAAAAQABAAAAAQAAAVEAAAB2AAAAAW1kYXQAAAAAAAAAhhIACg4AAAAkzj8rv/8CBAQNCDJiEAGEgAIIIIj0uZS4xkmCqMP+FLdtPOcq9zN3txVf8fVQSZN0UDXEXk9ApW8o7fEktu+YA4pFi50fetKu5d/tmxtn/YqH/lv3xlSM2rHlOC29nR57QkmMfTJ7unhuODb4AdQ=")!
        XCTAssertTrue(MediaFilePolicy.hasExportableHeader(heic, extension: "heic"), "real HEIC")
        XCTAssertTrue(MediaFilePolicy.hasExportableHeader(avif, extension: "avif"), "real AVIF")
        for brand in ["heic", "mif1", "avif"] {
            let header = Data([0, 0, 0, 16] + Array("ftyp\(brand)".utf8) + [0, 0, 0, 0])
            XCTAssertTrue(MediaFilePolicy.hasExportableHeader(header + Data([0, 0, 0, 8] + Array("meta".utf8)), extension: "heic"), brand)
            for box in ["mdat", "moov", "free", "wide"] {
                XCTAssertFalse(MediaFilePolicy.hasExportableHeader(header + Data([0, 0, 0, 8] + Array(box.utf8)), extension: "heic"), "\(brand) then \(box)")
            }
        }
        let relabelled = Data([0, 0, 0, 24] + Array("ftypmif1".utf8) + [0, 0, 0, 0] + Array("mif1".utf8) + [0, 0, 0, 8] + Array("moov".utf8))
        XCTAssertFalse(MediaFilePolicy.hasExportableHeader(relabelled, extension: "heic"), "a movie box under a photo brand")
        for brand in ["isom", "mp42", "qt  ", "M4V "] {
            XCTAssertFalse(MediaFilePolicy.hasExportableHeader(Data([0, 0, 0, 24] + Array("ftyp\(brand)".utf8)), extension: "jpg"), brand)
        }
    }

    func testM2tsWithFourByteTimestampsIsBlocked() {
        var m2ts = Data(count: 400); m2ts[4] = 0x47; m2ts[196] = 0x47
        XCTAssertFalse(MediaFilePolicy.hasExportableHeader(m2ts, extension: "bin"))
        var plain = Data(count: 400); plain[4] = 0x47
        XCTAssertTrue(MediaFilePolicy.hasExportableHeader(plain, extension: "bin"), "one 0x47 alone is not a stream")
    }

    func testActualOldFilesAndSymlinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let pdf = root.appendingPathComponent("document.pdf"), video = root.appendingPathComponent("video.pdf")
        try Data("%PDF-1.7".utf8).write(to: pdf)
        try Data([0, 0, 0, 24] + Array("ftypisom".utf8)).write(to: video)
        XCTAssertTrue(MediaFilePolicy.canPreviewOrExport(pdf))
        XCTAssertFalse(MediaFilePolicy.canPreviewOrExport(video))
        let link = root.appendingPathComponent("link.pdf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: pdf)
        XCTAssertFalse(MediaFilePolicy.canPreviewOrExport(link))
    }
}
