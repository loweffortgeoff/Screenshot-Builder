import Foundation

/// Every tool the Matte MCP server offers, in `tools/list` order.
@MainActor
enum MatteTools {
    static let all: [Tool] = [
        ProjectTools.create, ProjectTools.get, ProjectTools.addShots, ProjectTools.moveShot, ProjectTools.removeShot,
        ProjectTools.replaceImage, ShotTools.update, StyleTools.update, StyleTools.applyLook, StyleTools.layoutMix,
        OutputTools.preview, OutputTools.export
    ]
}
