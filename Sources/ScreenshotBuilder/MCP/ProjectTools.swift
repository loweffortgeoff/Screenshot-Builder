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
            guard path.hasSuffix(".shotset") else { throw BuilderError.message("project must end in .shotset, so Matte can open it.") }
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

    static let addShots = Tool(
        name: "add_shots",
        description: "Add PNG or JPEG captures to a project, at a position or at the end. A project holds at most 10 shots.",
        inputSchema: Schema.object([
            "project": Schema.project,
            "images": Schema.strings("Absolute paths of PNG or JPEG captures, in order."),
            "at": Schema.integer("Shot number the first new shot takes. Default: after the last shot.")
        ], required: ["project", "images"]),
        call: { json in
            let args = try Args(json, allowed: ["project", "images", "at"])
            let images = try args.paths("images") ?? []
            guard !images.isEmpty else { throw BuilderError.message("Give at least one image.") }
            return try ProjectStore.summaryResult(ProjectStore.mutate(args.requiredPath("project")) { document in
                guard document.shots.count + images.count <= 10 else {
                    throw BuilderError.message("A project holds at most 10 shots. It has \(document.shots.count).")
                }
                let at = try args.int("at") ?? document.shots.count + 1
                guard (1...document.shots.count + 1).contains(at) else {
                    throw BuilderError.message("at must be 1 to \(document.shots.count + 1).")
                }
                document.shots.insert(contentsOf: try ProjectStore.importShots(images), at: at - 1)
            })
        })

    static let moveShot = Tool(
        name: "move_shot",
        description: "Move a shot to a new position in the set.",
        inputSchema: Schema.object(["project": Schema.project, "shot": Schema.shot, "to": Schema.integer("Its new shot number.")],
                                   required: ["project", "shot", "to"]),
        call: { json in
            let args = try Args(json, allowed: ["project", "shot", "to"])
            return try ProjectStore.summaryResult(ProjectStore.mutate(args.requiredPath("project")) { document in
                let from = try args.shotIndex("shot", in: document)
                let to = try args.shotIndex("to", in: document)
                document.shots.insert(document.shots.remove(at: from), at: to)
            })
        })

    static let removeShot = Tool(
        name: "remove_shot",
        description: "Remove a shot. Any Duo shot that showed it as its second screen goes back to the next shot.",
        inputSchema: Schema.object(["project": Schema.project, "shot": Schema.shot], required: ["project", "shot"]),
        call: { json in
            let args = try Args(json, allowed: ["project", "shot"])
            return try ProjectStore.summaryResult(ProjectStore.mutate(args.requiredPath("project")) { document in
                let index = try args.shotIndex("shot", in: document)
                guard document.shots.count > 1 else { throw BuilderError.message("A project needs at least one shot.") }
                let removed = document.shots.remove(at: index).id
                for i in document.shots.indices where document.shots[i].companion == removed { document.shots[i].companion = nil }
            })
        })

    static let replaceImage = Tool(
        name: "replace_image",
        description: "Replace a shot's capture. Its captions and options stay.",
        inputSchema: Schema.object(["project": Schema.project, "shot": Schema.shot,
                                    "image": Schema.string("Absolute path of a PNG or JPEG capture.")],
                                   required: ["project", "shot", "image"]),
        call: { json in
            let args = try Args(json, allowed: ["project", "shot", "image"])
            let image = try args.requiredPath("image")
            return try ProjectStore.summaryResult(ProjectStore.mutate(args.requiredPath("project")) { document in
                let index = try args.shotIndex("shot", in: document)
                let fresh = try ProjectStore.importShots([image])[0]
                document.shots[index].imageData = fresh.imageData
                document.shots[index].name = fresh.name
                // As the editor does: a custom Zoom region was snapped to the old capture's rows.
                if document.shots[index].calloutRegion == .custom {
                    document.shots[index].calloutRegion = .auto
                    document.shots[index].calloutRect = nil
                }
            })
        })
}
