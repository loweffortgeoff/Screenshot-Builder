import Foundation

/// `update_shot`: one shot's captions and options. Input is checked before the model changes, because the file decoder
/// repairs some bad values silently instead of rejecting them.
@MainActor
enum ShotTools {
    static let fields = ["headline", "subtitle", "accents", "badge", "stat", "eyebrow", "composition", "arrangement", "companion",
                         "calloutRegion", "calloutMarker", "lensStyle", "calloutRect", "macFit", "macCropPosition"]

    static let update = Tool(
        name: "update_shot",
        description: "Change one shot's captions and options. Omitted fields stay as they are. Wrap headline words in *asterisks* "
            + "or list them in accents to draw them in the accent color.",
        inputSchema: Schema.object([
            "project": Schema.project,
            "shot": Schema.shot,
            "headline": Schema.string("Headline text."),
            "subtitle": Schema.string("Subtitle text."),
            "accents": Schema.strings("Headline words drawn in the accent color."),
            "badge": Schema.string("Short pill above the headline, such as NEW. Empty for none."),
            "stat": Schema.string("Big number figure, such as 2× or 10k. Big number needs it."),
            "eyebrow": Schema.string("This shot's section label, for Section and Numbered eyebrows."),
            "composition": Schema.choice(CaptionComposition.allCases.map(\.rawValue) + ["set"], "This shot's composition, or set to follow the set."),
            "arrangement": Schema.enumeration(Arrangement.self, "How the shot places its device. Standard follows the set layout."),
            "companion": Schema.string("For Duo: the id of the shot shown as the second screen. Empty uses the next shot."),
            "calloutRegion": Schema.enumeration(CalloutRegion.self, "For Zoom: the part of the capture to magnify."),
            "calloutMarker": Schema.enumeration(CalloutMarker.self, "For Zoom: how the source is marked."),
            "lensStyle": Schema.enumeration(LensStyle.self, "For Zoom: how the card joins its source."),
            "calloutRect": Schema.array(of: .object(["type": .string("number")]),
                                        "For Zoom: [x, y, width, height] of the capture, 0 to 1, top-left origin. Sets the region to Custom."),
            "macFit": Schema.enumeration(MacFit.self, "Mac preset: how the capture sits in the screen."),
            "macCropPosition": Schema.number("Mac preset: which part of a cropped capture shows, 0 (left or top) to 1.")
        ], required: ["project", "shot"]),
        call: { json in
            let args = try Args(json, allowed: Set(["project", "shot"] + fields))
            return try ProjectStore.summaryResult(ProjectStore.mutate(args.requiredPath("project")) { document in
                let index = try args.shotIndex("shot", in: document)
                var shot = document.shots[index]
                if let v = try args.string("headline") { shot.headline = v }
                if let v = try args.string("subtitle") { shot.subtitle = v }
                if let v = try args.stringArray("accents") { shot.accents = v }
                if let v = try args.string("badge") { shot.badge = v }
                if let v = try args.string("stat") { shot.stat = v }
                if let v = try args.string("eyebrow") { shot.eyebrow = v }
                if let v = try args.choice("composition", from: CaptionComposition.allCases.map(\.rawValue) + ["set"]) {
                    shot.composition = CaptionComposition(rawValue: v)
                }
                if let v = try args.enumValue("arrangement", Arrangement.self) { shot.arrangement = v }
                if let v = try args.string("companion") { shot.companion = try companion(v, for: shot, in: document) }
                if let v = try args.enumValue("calloutRegion", CalloutRegion.self) { shot.calloutRegion = v }
                if let v = try args.enumValue("calloutMarker", CalloutMarker.self) { shot.calloutMarker = v }
                if let v = try args.enumValue("lensStyle", LensStyle.self) { shot.lensStyle = v }
                if let v = try args.numberArray("calloutRect") {
                    shot.calloutRect = try calloutRect(v)
                    shot.calloutRegion = .custom
                }
                if let v = try args.enumValue("macFit", MacFit.self) { shot.macFit = v }
                if let v = try args.double("macCropPosition") { shot.macCropPosition = try macCropPosition(v) }
                shot.validate()
                document.shots[index] = shot
            })
        })

    /// `[x, y, width, height]` in unit coordinates, inside the capture and at least 0.01 wide and tall.
    static func calloutRect(_ values: [Double]) throws -> CGRect {
        guard values.count == 4 else { throw BuilderError.message("calloutRect must be [x, y, width, height].") }
        let rect = CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
        guard Shot.isUsableCalloutRect(rect) else {
            throw BuilderError.message("calloutRect must lie inside the capture (0 to 1) and be at least 0.01 wide and tall.")
        }
        return rect
    }

    static func macCropPosition(_ value: Double) throws -> Double {
        guard (0...1).contains(value) else { throw BuilderError.message("macCropPosition must be 0 to 1.") }
        return value
    }

    /// The id of another shot in the project. Empty clears it.
    static func companion(_ text: String, for shot: Shot, in document: ShotDocument) throws -> UUID? {
        if text.isEmpty { return nil }
        guard let id = UUID(uuidString: text), id != shot.id, document.shots.contains(where: { $0.id == id }) else {
            throw BuilderError.message("companion must be the id of another shot in this project. get_project lists the ids.")
        }
        return id
    }
}
