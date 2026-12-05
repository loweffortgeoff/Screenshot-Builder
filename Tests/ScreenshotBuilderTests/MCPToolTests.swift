import Testing
import AppKit
@testable import ScreenshotBuilder

/// Helpers for MCP tool tests. Every file lives in a fresh temporary folder.
@MainActor
enum MCPFixture {
    static func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("matte-mcp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func bitmap(width: Int, height: Int) throws -> NSBitmapImageRep {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: height / 2, width: width, height: height / 2))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))
        return NSBitmapImageRep(cgImage: try #require(context.makeImage()))
    }

    /// Writes a PNG and returns its absolute path.
    static func png(width: Int = 200, height: Int = 400, in dir: URL, name: String) throws -> String {
        let url = dir.appendingPathComponent("\(name).png")
        try #require(try bitmap(width: width, height: height).representation(using: .png, properties: [:])).write(to: url)
        return url.path
    }

    static func call(_ tool: String, _ args: [String: JSON]) throws -> ToolResult {
        let found = try #require(MatteTools.all.first { $0.name == tool })
        do { return try found.call(.object(args)) } catch {
            return ToolResult(content: [.text(error.localizedDescription)], isError: true)
        }
    }

    static func text(_ result: ToolResult) -> String {
        result.content.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined(separator: "\n")
    }

    static func summary(_ result: ToolResult) throws -> JSON {
        try JSONDecoder().decode(JSON.self, from: Data(text(result).utf8))
    }

    static func paths(_ values: [String]) -> JSON { .array(values.map(JSON.string)) }

    /// A new project of `count` 200 × 400 shots named a, b, c, … Returns the project path and folder.
    static func project(shots count: Int) throws -> (path: String, dir: URL) {
        let dir = try tempDir()
        let names = (0..<count).map { String(UnicodeScalar(UInt8(97 + $0))) }
        let images = try names.map { try png(in: dir, name: $0) }
        let path = dir.appendingPathComponent("p.shotset").path
        let result = try call("create_project", ["project": .string(path), "images": paths(images)])
        #expect(!result.isError, "\(text(result))")
        return (path, dir)
    }

    static func bytes(_ path: String) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: path)) }
    static func load(_ path: String) throws -> ShotDocument { try ShotDocument.decode(bytes(path)) }
}

@MainActor
struct MCPToolTests {
    typealias F = MCPFixture
    static let longHeadline = String(repeating: "Long caption with many words. ", count: 50)

    // MARK: Task 2: create_project, get_project

    @Test func createProjectWritesDecodableFile() throws {
        let dir = try F.tempDir()
        let images = [try F.png(in: dir, name: "a"), try F.png(in: dir, name: "b")]
        let path = dir.appendingPathComponent("p.shotset").path
        let result = try F.call("create_project", ["project": .string(path), "images": F.paths(images), "preset": .string("phone65")])
        #expect(!result.isError, "\(F.text(result))")
        let document = try F.load(path)
        #expect(document.shots.count == 2)
        #expect(document.style.preset == .phone65)
        let first = try #require(try F.summary(result)["shots"]?.arrayValue?.first)
        #expect(first["index"] == .number(1))
        #expect(first["width"] == .number(200))
        #expect(first["height"] == .number(400))
    }

    @Test func createProjectAppliesLook() throws {
        let dir = try F.tempDir()
        let path = dir.appendingPathComponent("p.shotset").path
        let result = try F.call("create_project", ["project": .string(path), "images": F.paths([try F.png(in: dir, name: "a")]),
                                                   "look": .string("Calm")])
        #expect(!result.isError, "\(F.text(result))")
        #expect(try #require(Look.all.first { $0.name == "Calm" }).matches(try F.load(path).style))
    }

    @Test func createProjectRefusesExistingFile() throws {
        let dir = try F.tempDir()
        let path = dir.appendingPathComponent("p.shotset").path
        try Data("x".utf8).write(to: URL(fileURLWithPath: path))
        let result = try F.call("create_project", ["project": .string(path), "images": F.paths([try F.png(in: dir, name: "a")])])
        #expect(result.isError)
        #expect(try F.bytes(path) == Data("x".utf8))
    }

    @Test func createProjectRejectsTIFF() throws {
        let dir = try F.tempDir()
        let tiff = dir.appendingPathComponent("a.tiff")
        try #require(try F.bitmap(width: 200, height: 400).tiffRepresentation).write(to: tiff)
        let path = dir.appendingPathComponent("p.shotset").path
        let result = try F.call("create_project", ["project": .string(path), "images": F.paths([tiff.path])])
        #expect(result.isError)
        #expect(F.text(result).contains("PNG") && F.text(result).contains("JPEG"))
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test func createProjectRejectsElevenImages() throws {
        let dir = try F.tempDir()
        let image = try F.png(in: dir, name: "a")
        let path = dir.appendingPathComponent("p.shotset").path
        let result = try F.call("create_project", ["project": .string(path), "images": F.paths(Array(repeating: image, count: 11))])
        #expect(result.isError)
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test func relativeAndTildePathsAreRejected() throws {
        let dir = try F.tempDir()
        let image = try F.png(in: dir, name: "a")
        for project in ["a.shotset", "~/a.shotset"] {
            let result = try F.call("create_project", ["project": .string(project), "images": F.paths([image])])
            #expect(result.isError)
            #expect(F.text(result).contains("absolute"))
        }
    }

    @Test func badPresetListsValidValues() throws {
        let dir = try F.tempDir()
        let path = dir.appendingPathComponent("p.shotset").path
        let result = try F.call("create_project", ["project": .string(path), "images": F.paths([try F.png(in: dir, name: "a")]),
                                                   "preset": .string("phone99")])
        #expect(result.isError)
        #expect(F.text(result).contains("phone69"))
    }

    @Test func getProjectOnCorruptFileFails() throws {
        let dir = try F.tempDir()
        let path = dir.appendingPathComponent("p.shotset").path
        try Data("{}".utf8).write(to: URL(fileURLWithPath: path))
        let result = try F.call("get_project", ["project": .string(path)])
        #expect(result.isError)
        #expect(try F.bytes(path) == Data("{}".utf8))
    }

    @Test func getProjectReportsBlockingIssues() throws {
        let (path, _) = try F.project(shots: 1)
        _ = try ProjectStore.mutate(path) { $0.shots[0].headline = Self.longHeadline }
        let result = try F.call("get_project", ["project": .string(path)])
        let blocking = try #require(try F.summary(result)["shots"]?.arrayValue?.first?["blocking"]?.arrayValue)
        #expect(blocking.contains { $0.stringValue?.contains("too long") == true })
    }

    // MARK: Task 3: shot list tools

    private func names(_ path: String) throws -> [String] { try F.load(path).shots.map(\.name) }

    @Test func addShotsInsertsAtPosition() throws {
        let (path, dir) = try F.project(shots: 2)
        let c = try F.png(in: dir, name: "c")
        #expect(!(try F.call("add_shots", ["project": .string(path), "images": F.paths([c]), "at": .number(1)])).isError)
        #expect(try names(path) == ["c", "a", "b"])
        let d = try F.png(in: dir, name: "d")
        #expect(!(try F.call("add_shots", ["project": .string(path), "images": F.paths([d])])).isError)
        #expect(try names(path) == ["c", "a", "b", "d"])
    }

    @Test func addShotsPastTenFailsAndLeavesFile() throws {
        let (path, dir) = try F.project(shots: 9)
        let before = try F.bytes(path)
        let x = try F.png(in: dir, name: "x")
        #expect(try F.call("add_shots", ["project": .string(path), "images": F.paths([x, x])]).isError)
        #expect(try F.bytes(path) == before)
    }

    @Test func moveShotReorders() throws {
        let (path, _) = try F.project(shots: 3)
        #expect(!(try F.call("move_shot", ["project": .string(path), "shot": .number(3), "to": .number(1)])).isError)
        #expect(try names(path) == ["c", "a", "b"])
    }

    @Test func removeShotClearsCompanion() throws {
        let (path, _) = try F.project(shots: 3)
        _ = try ProjectStore.mutate(path) { document in
            document.shots[0].arrangement = .duo
            document.shots[0].companion = document.shots[2].id
        }
        #expect(!(try F.call("remove_shot", ["project": .string(path), "shot": .number(3)])).isError)
        let document = try F.load(path)
        #expect(document.shots.map(\.name) == ["a", "b"])
        #expect(document.shots[0].companion == nil)
    }

    @Test func removeLastShotFails() throws {
        let (path, _) = try F.project(shots: 1)
        #expect(try F.call("remove_shot", ["project": .string(path), "shot": .number(1)]).isError)
        #expect(try F.load(path).shots.count == 1)
    }

    @Test func replaceImageKeepsCaptions() throws {
        let (path, dir) = try F.project(shots: 1)
        _ = try ProjectStore.mutate(path) { $0.shots[0].headline = "Keep" }
        let big = try F.png(width: 300, height: 600, in: dir, name: "big")
        #expect(!(try F.call("replace_image", ["project": .string(path), "shot": .number(1), "image": .string(big)])).isError)
        let shot = try F.load(path).shots[0]
        #expect(shot.headline == "Keep")
        #expect(shot.cgImage?.width == 300)
    }

    @Test func shotOutOfRangeFails() throws {
        let (path, _) = try F.project(shots: 3)
        let result = try F.call("remove_shot", ["project": .string(path), "shot": .number(4)])
        #expect(result.isError)
        #expect(F.text(result).contains("has 3 shots"))
    }

    // MARK: Task 4: update_shot

    private func update(_ path: String, shot: Int = 1, _ fields: [String: JSON]) throws -> ToolResult {
        try F.call("update_shot", fields.merging(["project": .string(path), "shot": .number(Double(shot))]) { a, _ in a })
    }

    @Test func updateShotIsPartial() throws {
        let (path, _) = try F.project(shots: 1)
        _ = try ProjectStore.mutate(path) { $0.shots[0].subtitle = "Stays" }
        #expect(!(try update(path, ["headline": .string("New")])).isError)
        let shot = try F.load(path).shots[0]
        #expect(shot.headline == "New")
        #expect(shot.subtitle == "Stays")
    }

    @Test func compositionSetFollowsSet() throws {
        let (path, _) = try F.project(shots: 1)
        #expect(!(try update(path, ["composition": .string("Overlay")])).isError)
        #expect(try F.load(path).shots[0].composition == .overlay)
        #expect(!(try update(path, ["composition": .string("set")])).isError)
        #expect(try F.load(path).shots[0].composition == nil)
    }

    @Test func calloutRectSetsCustomRegion() throws {
        let (path, _) = try F.project(shots: 1)
        #expect(!(try update(path, ["calloutRect": .array([0.1, 0.1, 0.3, 0.2].map(JSON.number))])).isError)
        let shot = try F.load(path).shots[0]
        #expect(shot.calloutRegion == .custom)
        #expect(shot.calloutRect == CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.2))
    }

    @Test func badCalloutRectFails() throws {
        let (path, _) = try F.project(shots: 1)
        let before = try F.bytes(path)
        for rect in [[0.9, 0.1, 0.2, 0.2], [0.1, 0.1, 0.001, 0.2], [0.1, 0.2, 0.3]] {
            #expect(try update(path, ["calloutRect": .array(rect.map(JSON.number))]).isError)
        }
        #expect(try F.bytes(path) == before)
    }

    @Test func macCropOutOfRangeFails() throws {
        let (path, _) = try F.project(shots: 1)
        let before = try F.bytes(path)
        #expect(try update(path, ["macCropPosition": .number(1.5)]).isError)
        #expect(try F.bytes(path) == before)
    }

    @Test func companionMustBeAnotherShot() throws {
        let (path, _) = try F.project(shots: 2)
        let document = try F.load(path)
        #expect(try update(path, ["companion": .string(UUID().uuidString)]).isError)
        #expect(try update(path, ["companion": .string(document.shots[0].id.uuidString)]).isError)
        #expect(!(try update(path, ["arrangement": .string("Duo"), "companion": .string(document.shots[1].id.uuidString)])).isError)
        let shot = try F.load(path).shots[0]
        #expect(shot.companion == document.shots[1].id)
        #expect(shot.arrangement == .duo)
    }

    @Test func unknownFieldListsValidFields() throws {
        let (path, _) = try F.project(shots: 1)
        let result = try update(path, ["headlne": .string("x")])
        #expect(result.isError)
        #expect(F.text(result).contains("headline"))
    }

    // MARK: Task 5: style tools

    private func style(_ path: String, _ fields: [String: JSON]) throws -> ToolResult {
        try F.call("update_style", fields.merging(["project": .string(path)]) { a, _ in a })
    }

    @Test func updateStyleIsPartial() throws {
        let (path, _) = try F.project(shots: 1)
        let before = try F.load(path).style.alignment
        #expect(!(try style(path, ["font": .string("Serif")])).isError)
        let after = try F.load(path).style
        #expect(after.font == .serif)
        #expect(after.alignment == before)
    }

    @Test func themeSetsAllThreeColors() throws {
        let (path, _) = try F.project(shots: 1)
        let theme = Theme.all[3]
        #expect(!(try style(path, ["theme": .string(theme.name)])).isError)
        let s = try F.load(path).style
        #expect(s.background == theme.background && s.foreground == theme.foreground && s.accent == theme.accent)
    }

    @Test func themeWithColorsFails() throws {
        let (path, _) = try F.project(shots: 1)
        let before = try F.bytes(path)
        #expect(try style(path, ["theme": .string(Theme.all[0].name), "accent": .string("#FF0000")]).isError)
        #expect(try F.bytes(path) == before)
    }

    @Test func badHexFails() throws {
        let (path, _) = try F.project(shots: 1)
        #expect(try style(path, ["accent": .string("#12345")]).isError)
        #expect(!(try style(path, ["accent": .string("#FF8000")])).isError)
        #expect(try F.load(path).style.accent == RGBColor(hex: 0xFF8000))
    }

    @Test func imageScaleOutOfRangeFails() throws {
        let (path, _) = try F.project(shots: 1)
        let before = try F.bytes(path)
        #expect(try style(path, ["imageScale": .number(0.4)]).isError)
        #expect(try F.bytes(path) == before)
    }

    @Test func backgroundGradient() throws {
        let (path, _) = try F.project(shots: 1)
        let background: JSON = .object(["kind": .string("Gradient"), "colors": .array([.string("#112233"), .string("#445566")]),
                                        "angle": .number(45)])
        #expect(!(try style(path, ["background": background])).isError)
        let fill = try F.load(path).style.background
        #expect(fill.kind == .linear)
        #expect(fill.colors == [RGBColor(hex: 0x112233), RGBColor(hex: 0x445566)])
        #expect(fill.angle == 45)
    }

    @Test func decorIsPartial() throws {
        let (path, _) = try F.project(shots: 1)
        #expect(!(try style(path, ["decor": .object(["eyebrow": .string("App name"), "appName": .string("Matte")])])).isError)
        #expect(!(try style(path, ["decor": .object(["rule": .bool(true)])])).isError)
        let decor = try F.load(path).style.decor
        #expect(decor.rule)
        #expect(decor.eyebrow == .appName)
        #expect(decor.appName == "Matte")
    }

    @Test func applyLookMatches() throws {
        let (path, _) = try F.project(shots: 2)
        _ = try ProjectStore.mutate(path) { $0.shots[0].composition = .overlay }
        #expect(!(try F.call("apply_look", ["project": .string(path), "look": .string("Editorial")])).isError)
        let document = try F.load(path)
        #expect(try #require(Look.all.first { $0.name == "Editorial" }).matches(document.style))
        #expect(document.shots.allSatisfy { $0.composition == nil })
    }

    @Test func layoutMixVaryMatchesModel() throws {
        let (path, _) = try F.project(shots: 4)
        var expected = try F.load(path)
        expected.varyLayouts()
        #expect(!(try F.call("set_layout_mix", ["project": .string(path), "mode": .string("vary")])).isError)
        #expect(try F.load(path).shots.map(\.arrangement) == expected.shots.map(\.arrangement))
        #expect(!(try F.call("set_layout_mix", ["project": .string(path), "mode": .string("uniform")])).isError)
        #expect(try F.load(path).shots.allSatisfy { $0.arrangement == .standard })
    }

    @Test func unknownThemeListsNames() throws {
        let (path, _) = try F.project(shots: 1)
        let result = try style(path, ["theme": .string("Nope")])
        #expect(result.isError)
        #expect(F.text(result).contains(Theme.all[0].name))
    }

    // MARK: Task 6: preview and export

    private func image(_ result: ToolResult) throws -> CGImage {
        let png = try #require(result.content.compactMap { if case .image(let d) = $0 { d } else { nil } }.first)
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    private func rgba(_ image: CGImage) throws -> Data {
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: try #require(context.data), count: image.width * image.height * 4)
    }

    @Test func previewShotRespectsMaxDimension() throws {
        let (path, _) = try F.project(shots: 1)
        let result = try F.call("render_preview", ["project": .string(path), "shot": .number(1), "maxDimension": .number(600)])
        #expect(!result.isError, "\(F.text(result))")
        let picture = try image(result)
        #expect(max(picture.width, picture.height) == 600)
    }

    @Test func previewMatchesExport() throws {
        let (path, dir) = try F.project(shots: 1)
        let preview = try image(try F.call("render_preview", ["project": .string(path), "shot": .number(1), "maxDimension": .number(2868)]))
        let out = dir.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: false)
        let export = try F.call("export", ["project": .string(path), "folder": .string(out.path)])
        #expect(!export.isError, "\(F.text(export))")
        let folder = try #require(try F.summary(export)["folder"]?.stringValue)
        let source = try #require(CGImageSourceCreateWithURL(URL(fileURLWithPath: folder).appendingPathComponent("01.png") as CFURL, nil))
        let exported = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(preview.width == exported.width && preview.height == exported.height)
        #expect(try rgba(preview) == rgba(exported))
    }

    @Test func tenShotContactSheetStaysWithinDefault() throws {
        let (path, _) = try F.project(shots: 10)
        let result = try F.call("render_preview", ["project": .string(path)])
        #expect(!result.isError, "\(F.text(result))")
        let sheet = try image(result)
        #expect(max(sheet.width, sheet.height) <= 2000)
        #expect(sheet.width > sheet.height)
    }

    @Test func exportWritesNumberedFiles() throws {
        let (path, dir) = try F.project(shots: 3)
        let result = try F.call("export", ["project": .string(path), "folder": .string(dir.path)])
        #expect(!result.isError, "\(F.text(result))")
        let summary = try F.summary(result)
        #expect(summary["files"] == .array(["01.png", "02.png", "03.png"].map(JSON.string)))
        let folder = try #require(summary["folder"]?.stringValue)
        for name in ["01.png", "02.png", "03.png"] {
            #expect(FileManager.default.fileExists(atPath: URL(fileURLWithPath: folder).appendingPathComponent(name).path))
        }
    }

    @Test func exportBlockedReportsIssue() throws {
        let (path, dir) = try F.project(shots: 1)
        _ = try ProjectStore.mutate(path) { $0.shots[0].headline = Self.longHeadline }
        let result = try F.call("export", ["project": .string(path), "folder": .string(dir.path)])
        #expect(result.isError)
        #expect(F.text(result).contains("Shot 1"))
    }

    // MARK: Final review fixes

    @Test func hexWithSignFails() throws {
        let (path, _) = try F.project(shots: 1)
        let before = try F.bytes(path)
        #expect(try style(path, ["accent": .string("#+12345")]).isError)
        #expect(try style(path, ["background": .object(["colors": .array([.string("#-12345")])])]).isError)
        #expect(try F.bytes(path) == before)
    }

    @Test func replaceImageResetsCustomZoomRegion() throws {
        let (path, dir) = try F.project(shots: 1)
        _ = try ProjectStore.mutate(path) { document in
            document.shots[0].calloutRegion = .custom
            document.shots[0].calloutRect = CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.2)
        }
        let fresh = try F.png(width: 300, height: 600, in: dir, name: "fresh")
        #expect(!(try F.call("replace_image", ["project": .string(path), "shot": .number(1), "image": .string(fresh)])).isError)
        let shot = try F.load(path).shots[0]
        #expect(shot.calloutRegion == .auto)
        #expect(shot.calloutRect == nil)
    }

    @Test func gradientOverSolidGetsSecondStop() throws {
        let (path, _) = try F.project(shots: 1)
        #expect(!(try style(path, ["background": .object(["kind": .string("Solid"), "colors": .array([.string("#336699")])])])).isError)
        #expect(!(try style(path, ["background": .object(["kind": .string("Gradient")])])).isError)
        let fill = try F.load(path).style.background
        #expect(fill.kind == .linear)
        #expect(fill.colors.count == 2)
        #expect(fill.colors[0] == RGBColor(hex: 0x336699))
    }

    @Test func createProjectNeedsShotsetExtension() throws {
        let dir = try F.tempDir()
        let path = dir.appendingPathComponent("set.json").path
        let result = try F.call("create_project", ["project": .string(path), "images": F.paths([try F.png(in: dir, name: "a")])])
        #expect(result.isError)
        #expect(F.text(result).contains(".shotset"))
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test func scriptedSessionThroughTheServer() throws {
        let (path, _) = try F.project(shots: 2)
        let server = MCPServer(tools: MatteTools.all)
        func reply(_ line: String) throws -> JSON {
            try JSONDecoder().decode(JSON.self, from: Data(try #require(server.handle(line)).utf8))
        }
        #expect(try reply(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#)["result"] != nil)
        #expect(server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        let names = try reply(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)["result"]?["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue }
        #expect(names?.count == 12)
        #expect(names?.contains("get_project") == true)
        let call = JSON.object(["jsonrpc": .string("2.0"), "id": .number(3), "method": .string("tools/call"),
                                "params": .object(["name": .string("get_project"), "arguments": .object(["project": .string(path)])])])
        let result = try reply(call.text())["result"]
        #expect(result?["isError"] == nil)
        let text = try #require(result?["content"]?.arrayValue?.first?["text"]?.stringValue)
        #expect(try JSONDecoder().decode(JSON.self, from: Data(text.utf8))["shots"]?.arrayValue?.count == 2)
    }
}
