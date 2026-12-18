import Foundation

/// A stdio MCP server: one JSON-RPC 2.0 message per line in, one reply per line out, handled in order.
/// It speaks the `initialize` handshake. Clients that also know the 2026 stateless revision probe with
/// `server/discover`, get "method not found", and fall back to `initialize`.
@MainActor
final class MCPServer {
    /// 2025-03-26 is left out: it allowed JSON-RPC batches, which this server does not handle.
    static let supportedVersions = ["2025-11-25", "2025-06-18"]
    private let tools: [Tool]
    // The installer can replace Matte.app while this stdio session is alive.
    private let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

    init(tools: [Tool]) { self.tools = tools }

    /// The reply line for one message, or `nil` for a notification.
    func handle(_ line: String) -> String? {
        guard let message = try? JSONDecoder().decode(JSON.self, from: Data(line.utf8)), message.objectValue != nil else {
            return Self.error(id: .null, code: -32700, "Parse error.")
        }
        guard let id = message["id"] else { return nil }
        guard let method = message["method"]?.stringValue else { return Self.error(id: id, code: -32600, "Invalid request.") }
        let params = message["params"] ?? .object([:])
        switch method {
        case "initialize":
            let asked = params["protocolVersion"]?.stringValue ?? ""
            let version = Self.supportedVersions.contains(asked) ? asked : Self.supportedVersions[0]
            return Self.result(id: id, .object([
                "protocolVersion": .string(version),
                "capabilities": .object(["tools": .object([:])]),
                "serverInfo": .object(["name": .string("matte"), "version": .string(appVersion)])
            ]))
        case "ping":
            return Self.result(id: id, .object([:]))
        case "tools/list":
            return Self.result(id: id, .object(["tools": .array(tools.map { tool in
                .object(["name": .string(tool.name), "description": .string(tool.description), "inputSchema": tool.inputSchema])
            })]))
        case "tools/call":
            guard let name = params["name"]?.stringValue, let tool = tools.first(where: { $0.name == name }) else {
                return Self.error(id: id, code: -32602, "Unknown tool: \(params["name"]?.stringValue ?? "none").")
            }
            let result: ToolResult
            do { result = try tool.call(params["arguments"] ?? .object([:])) } catch {
                result = ToolResult(content: [.text(error.localizedDescription)], isError: true)
            }
            return Self.result(id: id, Self.encode(result))
        default:
            return Self.error(id: id, code: -32601, "Method not found: \(method).")
        }
    }

    /// Reads stdin until it closes. Replies go to stdout; nothing else may write there.
    static func runStdio(tools: [Tool]) -> Never {
        let server = MCPServer(tools: tools)
        while let line = readLine(strippingNewline: true) {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty, let reply = server.handle(line) else { continue }
            FileHandle.standardOutput.write(Data((reply + "\n").utf8))
        }
        exit(0)
    }

    private static func encode(_ result: ToolResult) -> JSON {
        var object: [String: JSON] = ["content": .array(result.content.map { item in
            switch item {
            case .text(let text): .object(["type": .string("text"), "text": .string(text)])
            case .image(let png): .object(["type": .string("image"), "data": .string(png.base64EncodedString()), "mimeType": .string("image/png")])
            }
        })]
        if result.isError { object["isError"] = .bool(true) }
        return .object(object)
    }

    private static func result(id: JSON, _ result: JSON) -> String {
        JSON.object(["jsonrpc": .string("2.0"), "id": id, "result": result]).text()
    }

    private static func error(id: JSON, code: Int, _ message: String) -> String {
        JSON.object(["jsonrpc": .string("2.0"), "id": id,
                     "error": .object(["code": .number(Double(code)), "message": .string(message)])]).text()
    }
}
