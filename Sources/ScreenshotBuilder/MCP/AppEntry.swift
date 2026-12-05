import SwiftUI

/// Starts the Matte window app, or with `--mcp` the stdio MCP server for agents.
@main
enum AppEntry {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--mcp") {
            MCPServer.runStdio(tools: MatteTools.all)
        }
        ScreenshotBuilderApp.main()
    }
}
