import Foundation

/// Every tool the Matte MCP server offers, in `tools/list` order.
@MainActor
enum MatteTools {
    static let all: [Tool] = [ProjectTools.create, ProjectTools.get]
}
