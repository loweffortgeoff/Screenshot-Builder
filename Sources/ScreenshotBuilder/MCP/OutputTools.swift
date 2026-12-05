import AppKit

/// Tools that draw the set: previews for the agent to look at, and the final PNG export.
@MainActor
enum OutputTools {
    static let preview = Tool(
        name: "render_preview",
        description: "Render one shot, or the whole set as a contact sheet, as a PNG image to look at. Writes nothing. "
            + "Also lists each shot's issues.",
        inputSchema: Schema.object([
            "project": Schema.project,
            "shot": Schema.integer("Shot number to render. Omit for a contact sheet of the whole set."),
            "maxDimension": Schema.integer("Longest side in pixels. One shot: default 1200, at most 2868. Contact sheet: default 2000, at most 4000.")
        ], required: ["project"]),
        call: { json in
            let args = try Args(json, allowed: ["project", "shot", "maxDimension"])
            let document = try ProjectStore.load(args.requiredPath("project"))
            let shots = document.shots, style = document.style
            guard !shots.isEmpty else { throw BuilderError.message("The project has no shots.") }
            let single = args.has("shot")
            let limit: Double = single ? 2868 : 4000
            let size = Double(try args.int("maxDimension") ?? (single ? 1200 : 2000))
            guard size >= 100, size <= limit else { throw BuilderError.message("maxDimension must be 100 to \(Int(limit)).") }
            let band = ShotRenderer.captionBand(shots: shots, style: style)
            @MainActor func render(_ index: Int, max: CGFloat) throws -> NSBitmapImageRep {
                try ShotRenderer.render(shot: shots[index], style: style, maxDimension: max,
                                        position: .init(index: index, count: shots.count), captionBand: band,
                                        companion: ShotRenderer.companion(for: shots[index], in: shots))
            }
            let picture: NSBitmapImageRep
            let indices: [Int]
            if single {
                let index = try args.shotIndex("shot", in: document)
                indices = [index]
                picture = try render(index, max: size)
            } else {
                indices = Array(shots.indices)
                // Render tiles near their final size, then let the sheet scale the rest (the gaps) down to the limit.
                let canvas = style.size, gap = CGFloat(ContactSheet.gap)
                let natural = max(CGFloat(shots.count) * canvas.width + CGFloat(shots.count + 1) * gap, canvas.height + gap * 2)
                let tileMax = (max(canvas.width, canvas.height) * CGFloat(size) / natural).rounded(.up)
                picture = try ContactSheet.make(try indices.map { try render($0, max: tileMax) }, maxDimension: size)
            }
            guard let png = picture.representation(using: .png, properties: [:]) else {
                throw BuilderError.message("Could not encode the preview.")
            }
            let notes = indices.map { index in
                let found = ShotRenderer.issues(shot: shots[index], style: style, captionBand: band,
                                                companion: ShotRenderer.companion(for: shots[index], in: shots))
                let all = found.blocking.map { "blocking: \($0)" } + found.advisory.map { "advice: \($0)" }
                return "Shot \(index + 1): " + (all.isEmpty ? "no issues." : all.joined(separator: " "))
            }
            return ToolResult(content: [.image(png: png), .text(notes.joined(separator: "\n"))])
        })

    static let export = Tool(
        name: "export",
        description: "Export the set as numbered PNGs into a new folder inside folder. Blocking issues stop the export.",
        inputSchema: Schema.object([
            "project": Schema.project,
            "folder": Schema.string("Absolute path of an existing folder. The export makes a new folder inside it.")
        ], required: ["project", "folder"]),
        call: { json in
            let args = try Args(json, allowed: ["project", "folder"])
            let document = try ProjectStore.load(args.requiredPath("project"))
            let parent = URL(fileURLWithPath: try args.requiredPath("folder"), isDirectory: true)
            let folder = try SetExporter.export(shots: document.shots, style: document.style, parent: parent)
            let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".png") }.sorted()
            return ToolResult(content: [.text(JSON.object(["folder": .string(folder.path), "files": .array(files.map(JSON.string))]).text())])
        })
}
