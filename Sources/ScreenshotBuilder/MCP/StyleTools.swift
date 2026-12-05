import Foundation

/// Tools that change the set's style: one field at a time, a starter look, or the layout mix.
@MainActor
enum StyleTools {
    static let fields = ["preset", "landscape", "layout", "composition", "font", "weight", "textSize", "alignment", "theme",
                         "background", "foreground", "accent", "imageScale", "frameStyle", "finish", "shadow", "spanSet", "grain",
                         "decor", "backdrop"]

    static let update = Tool(
        name: "update_style",
        description: "Change the set's style. It applies to every shot. Omitted fields stay as they are. Use theme or explicit colors, not both.",
        inputSchema: Schema.object([
            "project": Schema.project,
            "preset": Schema.enumeration(OutputPreset.self, "Output size."),
            "landscape": Schema.boolean("Landscape output, where the preset allows it."),
            "layout": Schema.enumeration(CaptionLayout.self, "Where the caption sits."),
            "composition": Schema.enumeration(CaptionComposition.self, "The set's caption composition. A shot's own choice wins."),
            "font": Schema.enumeration(CaptionFont.self, "Caption typeface."),
            "weight": Schema.enumeration(CaptionWeight.self, "Headline weight."),
            "textSize": Schema.enumeration(CaptionSize.self, "Caption size: S, M, or L."),
            "alignment": Schema.enumeration(CaptionAlignment.self, "Caption alignment."),
            "theme": Schema.choice(Theme.all.map(\.name), "A theme: sets background, text, and accent colors together."),
            "background": Schema.object([
                "kind": Schema.enumeration(BackgroundKind.self, "Fill kind."),
                "colors": Schema.strings("1 to 3 #RRGGBB stops."),
                "angle": Schema.number("Gradient direction in degrees. 90 runs top to bottom.")
            ]),
            "foreground": Schema.string("Text color, #RRGGBB."),
            "accent": Schema.string("Accent color, #RRGGBB."),
            "imageScale": Schema.number("Device size, 0.5 to 1."),
            "frameStyle": Schema.enumeration(FrameStyle.self, "Device frame."),
            "finish": Schema.string("Device finish name. Unknown names use the device's first finish."),
            "shadow": Schema.boolean("Soft shadow under the device."),
            "spanSet": Schema.boolean("Gradients flow across the whole set."),
            "grain": Schema.boolean("Film grain over gradients."),
            "decor": Schema.object([
                "eyebrow": Schema.enumeration(EyebrowMode.self, "Label above the headline."),
                "appName": Schema.string("Text for App name eyebrows."),
                "monoEyebrow": Schema.boolean("Eyebrow in a monospace face."),
                "rule": Schema.boolean("Accent bar at the start of the eyebrow row."),
                "shapes": Schema.boolean("Two small accent shapes in a top corner.")
            ]),
            "backdrop": Schema.object([
                "kind": Schema.enumeration(BackdropKind.self, "Decorative layer behind the device."),
                "hueShift": Schema.boolean("Turn each shot's background hue a step further across the set.")
            ])
        ], required: ["project"]),
        call: { json in
            let args = try Args(json, allowed: Set(["project"] + fields))
            if args.has("theme") && (args.has("background") || args.has("foreground") || args.has("accent")) {
                throw BuilderError.message("Use theme or background, foreground, and accent colors, not both.")
            }
            return try ProjectStore.summaryResult(ProjectStore.mutate(args.requiredPath("project")) { document in
                var s = document.style
                if let v = try args.enumValue("preset", OutputPreset.self) { s.preset = v }
                if let v = try args.bool("landscape") { s.landscape = v }
                if let v = try args.enumValue("layout", CaptionLayout.self) { s.layout = v }
                if let v = try args.enumValue("composition", CaptionComposition.self) { s.composition = v }
                if let v = try args.enumValue("font", CaptionFont.self) { s.font = v }
                if let v = try args.enumValue("weight", CaptionWeight.self) { s.weight = v }
                if let v = try args.enumValue("textSize", CaptionSize.self) { s.textSize = v }
                if let v = try args.enumValue("alignment", CaptionAlignment.self) { s.alignment = v }
                if let name = try args.choice("theme", from: Theme.all.map(\.name)), let theme = Theme.named(name) { s.apply(theme) }
                if let v = try args.object("background") { s.background = try background(v, over: s.background) }
                if let v = try args.string("foreground") { s.foreground = try hexColor(v) }
                if let v = try args.string("accent") { s.accent = try hexColor(v) }
                if let v = try args.double("imageScale") {
                    guard (0.5...1).contains(v) else { throw BuilderError.message("imageScale must be 0.5 to 1.") }
                    s.imageScale = v
                }
                if let v = try args.enumValue("frameStyle", FrameStyle.self) { s.frameStyle = v }
                if let v = try args.string("finish") { s.finish = v }
                if let v = try args.bool("shadow") { s.shadow = v }
                if let v = try args.bool("spanSet") { s.spanSet = v }
                if let v = try args.bool("grain") { s.grain = v }
                if let v = try args.object("decor") {
                    let d = try Args(v, allowed: ["eyebrow", "appName", "monoEyebrow", "rule", "shapes"])
                    if let x = try d.enumValue("eyebrow", EyebrowMode.self) { s.decor.eyebrow = x }
                    if let x = try d.string("appName") { s.decor.appName = x }
                    if let x = try d.bool("monoEyebrow") { s.decor.monoEyebrow = x }
                    if let x = try d.bool("rule") { s.decor.rule = x }
                    if let x = try d.bool("shapes") { s.decor.shapes = x }
                }
                if let v = try args.object("backdrop") {
                    let b = try Args(v, allowed: ["kind", "hueShift"])
                    if let x = try b.enumValue("kind", BackdropKind.self) { s.backdrop.kind = x }
                    if let x = try b.bool("hueShift") { s.backdrop.hueShift = x }
                }
                document.style = s
            })
        })

    static let applyLook = Tool(
        name: "apply_look",
        description: "Apply a starter look to the whole set: theme, type, layout, backdrop, and decorations. Captions, arrangements, "
            + "and the device stay. Every shot follows the set's composition again.",
        inputSchema: Schema.object(["project": Schema.project, "look": Schema.choice(Look.all.map(\.name), "The look.")],
                                   required: ["project", "look"]),
        call: { json in
            let args = try Args(json, allowed: ["project", "look"])
            guard let name = try args.choice("look", from: Look.all.map(\.name)), let look = Look.all.first(where: { $0.name == name }) else {
                throw BuilderError.message("look is required.")
            }
            return try ProjectStore.summaryResult(ProjectStore.mutate(args.requiredPath("project")) { $0.apply(look) })
        })

    static let layoutMix = Tool(
        name: "set_layout_mix",
        description: "vary gives each shot the next composition and arrangement from a curated mix. uniform sets every shot back "
            + "to the set's composition and the Standard arrangement.",
        inputSchema: Schema.object(["project": Schema.project, "mode": Schema.choice(["vary", "uniform"], "The mix.")],
                                   required: ["project", "mode"]),
        call: { json in
            let args = try Args(json, allowed: ["project", "mode"])
            guard let mode = try args.choice("mode", from: ["vary", "uniform"]) else { throw BuilderError.message("mode is required.") }
            return try ProjectStore.summaryResult(ProjectStore.mutate(args.requiredPath("project")) { document in
                if mode == "vary" { document.varyLayouts() } else { document.makeUniform() }
            })
        })

    /// `#RRGGBB` only.
    static func hexColor(_ text: String) throws -> RGBColor {
        let digits = text.hasPrefix("#") ? String(text.dropFirst()) : ""
        guard digits.count == 6, digits.allSatisfy(\.isHexDigit), let value = UInt32(digits, radix: 16) else {
            throw BuilderError.message("\"\(text)\" is not a color. Use #RRGGBB.")
        }
        return RGBColor(hex: value)
    }

    /// A partial background over `current`: omitted keys stay.
    static func background(_ json: JSON, over current: Background) throws -> Background {
        let args = try Args(json, allowed: ["kind", "colors", "angle"])
        var fill = current
        if let kind = try args.enumValue("kind", BackgroundKind.self) { fill.kind = kind }
        if let colors = try args.stringArray("colors") {
            guard (1...3).contains(colors.count) else { throw BuilderError.message("background colors needs 1 to 3 stops.") }
            fill.colors = try colors.map(hexColor)
        }
        if let angle = try args.double("angle") { fill.angle = angle }
        if fill.kind != .solid && fill.colors.count < 2 {
            // As the Style tab does: derive a second stop so a solid color turns into a visible gradient.
            let base = fill.primary
            fill.colors.append(RGBColor(base.red * 0.7, base.green * 0.7, base.blue * 0.85))
        }
        return fill
    }
}
