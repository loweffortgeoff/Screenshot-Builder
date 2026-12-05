import Foundation
import UniformTypeIdentifiers

/// Reads and writes `.shotset` files for the MCP tools. Every write is checked with `ShotDocument.decode` first and
/// written atomically, so a failed call never changes the file.
@MainActor
enum ProjectStore {
    static func load(_ path: String) throws -> ShotDocument {
        let data: Data
        do { data = try Data(contentsOf: URL(fileURLWithPath: path)) } catch {
            throw BuilderError.message("Could not read \(path): \(error.localizedDescription)")
        }
        do { return try ShotDocument.decode(data) } catch {
            throw BuilderError.message("\(path) is not a Matte project Matte can open: \(error.localizedDescription)")
        }
    }

    static func save(_ document: ShotDocument, to path: String) throws {
        let data = try JSONEncoder().encode(document)
        do { _ = try ShotDocument.decode(data) } catch {
            throw BuilderError.message("The change would make a project Matte cannot open: \(error.localizedDescription)")
        }
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    /// Loads, changes, and saves the project. Nothing is written if `change` throws.
    static func mutate(_ path: String, _ change: (inout ShotDocument) throws -> Void) throws -> ShotDocument {
        var document = try load(path)
        try change(&document)
        try save(document, to: path)
        return document
    }

    /// PNG and JPEG only, as the app's importer.
    static func importShots(_ paths: [String]) throws -> [Shot] {
        try paths.map { path in
            let url = URL(fileURLWithPath: path)
            guard let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .png) || type.conforms(to: .jpeg) else {
                throw BuilderError.message("Matte imports PNG and JPEG images only: \(url.lastPathComponent).")
            }
            return try Shot.importing(url)
        }
    }

    /// The project as an agent needs it: the style, and each shot's settings and issues. No image data.
    static func summary(_ document: ShotDocument) throws -> JSON {
        let style = document.style, shots = document.shots
        let band = ShotRenderer.captionBand(shots: shots, style: style)
        let items: [JSON] = shots.enumerated().map { index, shot in
            let issues = ShotRenderer.issues(shot: shot, style: style, captionBand: band,
                                             companion: ShotRenderer.companion(for: shot, in: shots))
            let image = shot.cgImage
            return .object([
                "index": .number(Double(index + 1)),
                "id": .string(shot.id.uuidString),
                "name": .string(shot.name),
                "width": .number(Double(image?.width ?? 0)),
                "height": .number(Double(image?.height ?? 0)),
                "headline": .string(shot.headline),
                "subtitle": .string(shot.subtitle),
                "accents": .array(shot.accents.map(JSON.string)),
                "badge": .string(shot.badge),
                "stat": .string(shot.stat),
                "eyebrow": .string(shot.eyebrow),
                "composition": .string(shot.composition?.rawValue ?? "set"),
                "effectiveComposition": .string(style.effectiveComposition(for: shot).rawValue),
                "arrangement": .string(shot.arrangement.rawValue),
                "companion": shot.companion.map { .string($0.uuidString) } ?? .null,
                "calloutRegion": .string(shot.calloutRegion.rawValue),
                "calloutMarker": .string(shot.calloutMarker.rawValue),
                "lensStyle": .string(shot.lensStyle.rawValue),
                "calloutRect": shot.calloutRect.map { r in .array([r.minX, r.minY, r.width, r.height].map { .number(Double($0)) }) } ?? .null,
                "macFit": .string(shot.macFit.rawValue),
                "macCropPosition": .number(shot.macCropPosition),
                "blocking": .array(issues.blocking.map(JSON.string)),
                "advisory": .array(issues.advisory.map(JSON.string))
            ])
        }
        return .object(["style": try JSON.encoding(style), "shots": .array(items)])
    }

    static func summaryResult(_ document: ShotDocument) throws -> ToolResult {
        ToolResult(content: [.text(try summary(document).text())])
    }
}
