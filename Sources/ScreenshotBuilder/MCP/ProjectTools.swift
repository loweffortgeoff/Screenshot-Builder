import Foundation

/// Tools that make projects and change which shots they hold.
@MainActor
enum ProjectTools {
    static let create = Tool(
        name: "create_project",
        description: "Create a new .shotset project from 1 to 10 PNG or JPEG captures. Fails if the file exists. Returns the project summary.",
        inputSchema: Schema.object([
            "project": Schema.project,
            "images": Schema.strings("Absolute paths of PNG or JPEG captures, in order."),
            "preset": Schema.enumeration(OutputPreset.self, "Output size. Default phone69."),
            "landscape": Schema.boolean("Landscape output, where the preset allows it."),
            "look": Schema.choice(Look.all.map(\.name), "A starter look to apply.")
        ], required: ["project", "images"]),
        call: { json in
            let args = try Args(json, allowed: ["project", "images", "preset", "landscape", "look"])
            let path = try args.requiredPath("project")
            let images = try args.paths("images") ?? []
            guard (1...10).contains(images.count) else { throw BuilderError.message("Give 1 to 10 images. A project holds at most 10 shots.") }
            let preset = try args.enumValue("preset", OutputPreset.self)
            let landscape = try args.bool("landscape")
            let look = try args.choice("look", from: Look.all.map(\.name)).flatMap { name in Look.all.first { $0.name == name } }
            guard !FileManager.default.fileExists(atPath: path) else {
                throw BuilderError.message("A file already exists at \(path). Choose a new path.")
            }
            var document = ShotDocument()
            document.shots = try ProjectStore.importShots(images)
            if let preset { document.style.preset = preset }
            if let landscape { document.style.landscape = landscape }
            if let look { document.apply(look) }
            try ProjectStore.save(document, to: path)
            return try ProjectStore.summaryResult(document)
        })

    static let get = Tool(
        name: "get_project",
        description: "Read a project: its style, and each shot's captions, options, and issues. Blocking issues stop export.",
        inputSchema: Schema.object(["project": Schema.project], required: ["project"]),
        call: { json in
            let args = try Args(json, allowed: ["project"])
            return try ProjectStore.summaryResult(ProjectStore.load(args.requiredPath("project")))
        })
}
