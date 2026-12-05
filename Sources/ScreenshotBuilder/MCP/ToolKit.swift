import Foundation

/// What a tool call returns: text and PNG images, or an error the agent can read.
struct ToolResult {
    enum Content { case text(String), image(png: Data) }
    var content: [Content]
    var isError = false
}

/// One MCP tool. `call` gets the call's `arguments` object and throws `BuilderError` for a tool error.
struct Tool {
    let name: String
    let description: String
    let inputSchema: JSON
    let call: @MainActor (JSON) throws -> ToolResult
}
