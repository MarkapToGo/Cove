import Foundation
import Testing
@testable import CoveCore

struct TypedPathTests {
    @Test func understandsManyWaysToWriteAPath() throws {
        let box = try Sandbox()
        let folder = URL(filePath: DirectoryReader.canonicalPath(box.url)).standardizedFileURL
        let spaced = try box.folder("Mein Ordner")
        let wanted = folder.appending(path: "Mein Ordner").path
        for typed in [wanted, "  \(wanted)\n", "\"\(wanted)\"", "Mein Ordner", "Mein Ordner/", "Mein Ordner/../Mein Ordner", "Mein\\ Ordner",
                      wanted.replacing(" ", with: "\\ "), URL(filePath: wanted).absoluteString] {
            #expect(TypedPath.url(typed, in: folder)?.path == wanted, "\(typed)")
        }
        #expect(FileManager.default.fileExists(atPath: spaced.path))
        #expect(TypedPath.url("~", in: folder)?.path == NSHomeDirectory())
        #expect(TypedPath.url("~/Desktop", in: folder)?.path == NSHomeDirectory() + "/Desktop")
        #expect(TypedPath.url("/", in: folder)?.path == "/")
        #expect(TypedPath.url("..", in: folder)?.path == folder.deletingLastPathComponent().path)
        #expect(TypedPath.url("  ", in: folder) == nil)
    }

    @Test func completesFolders() throws {
        let box = try Sandbox()
        for name in ["Dokumente", "Downloads", "Musik", ".versteckt"] { _ = try box.folder(name) }
        try box.file("Musikliste.txt", bytes: 1)
        #expect(TypedPath.completed("mus", in: box.url) == "Musik/", "files are not offered")
        #expect(TypedPath.completed("d", in: box.url) == "Do")
        #expect(TypedPath.completed("Do", in: box.url) == nil, "two fit equally well")
        #expect(TypedPath.completed(box.url.path + "/dow", in: URL(filePath: "/")) == box.url.path + "/Downloads/")
        #expect(TypedPath.completed(".v", in: box.url) == ".versteckt/")
        #expect(TypedPath.completed("x", in: box.url) == nil)
        // Through a link, and from inside one.
        try FileManager.default.createDirectory(at: box.url.appending(path: "Musik/Jazz"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: box.url.appending(path: "Link"), withDestinationURL: box.url.appending(path: "Musik"))
        #expect(TypedPath.completed("Link/j", in: box.url) == "Link/Jazz/" && TypedPath.completed("j", in: box.url.appending(path: "Link")) == "Jazz/")
    }
}
