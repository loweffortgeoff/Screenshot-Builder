import Testing
import Foundation
@testable import ScreenshotBuilder

@MainActor
struct MCPServerTests {
    private func reply(_ server: MCPServer, _ line: String) throws -> JSON {
        let text = try #require(server.handle(line))
        return try JSONDecoder().decode(JSON.self, from: Data(text.utf8))
    }

    private var testTools: [Tool] {
        [Tool(name: "echo", description: "Echoes text.",
              inputSchema: .object(["type": .string("object")]),
              call: { args in ToolResult(content: [.text(args["text"]?.stringValue ?? "")]) }),
         Tool(name: "fails", description: "Always fails.",
              inputSchema: .object(["type": .string("object")]),
              call: { _ in throw BuilderError.message("Nope.") })]
    }

    @Test func initializeEchoesIdAndAdvertisesTools() throws {
        let server = MCPServer(tools: testTools)
        let r = try reply(server, #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#)
        #expect(r["id"] == .number(1))
        #expect(r["result"]?["serverInfo"]?["name"] == .string("matte"))
        #expect(r["result"]?["capabilities"]?["tools"] != nil)
        #expect(r["result"]?["protocolVersion"] == .string("2025-06-18"))
    }

    @Test func initializeWithUnknownVersionGetsServerVersion() throws {
        let r = try reply(MCPServer(tools: []), #"{"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#)
        #expect(r["id"] == .string("a"))
        #expect(r["result"]?["protocolVersion"] == .string("2025-11-25"))
    }

    @Test func batchingRevisionIsNotOffered() throws {
        let r = try reply(MCPServer(tools: []), #"{"jsonrpc":"2.0","id":9,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#)
        #expect(r["result"]?["protocolVersion"] == .string("2025-11-25"))
    }

    @Test func notificationGetsNoReply() {
        #expect(MCPServer(tools: []).handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
    }

    @Test func pingReturnsEmptyResult() throws {
        let r = try reply(MCPServer(tools: []), #"{"jsonrpc":"2.0","id":2,"method":"ping"}"#)
        #expect(r["result"] == .object([:]))
    }

    @Test func unknownMethodIsMethodNotFound() throws {
        let r = try reply(MCPServer(tools: []), #"{"jsonrpc":"2.0","id":3,"method":"server/discover"}"#)
        #expect(r["error"]?["code"] == .number(-32601))
    }

    @Test func malformedLineIsParseError() throws {
        let r = try reply(MCPServer(tools: []), "{not json")
        #expect(r["error"]?["code"] == .number(-32700))
        #expect(r["id"] == .null)
    }

    @Test func toolsListAndCallRoute() throws {
        let server = MCPServer(tools: testTools)
        let list = try reply(server, #"{"jsonrpc":"2.0","id":4,"method":"tools/list"}"#)
        #expect(list["result"]?["tools"]?.arrayValue?.first?["name"] == .string("echo"))
        #expect(list["result"]?["tools"]?.arrayValue?.first?["inputSchema"] != nil)

        let echo = try reply(server, #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"echo","arguments":{"text":"hi"}}}"#)
        #expect(echo["result"]?["content"] == .array([.object(["type": .string("text"), "text": .string("hi")])]))
        #expect(echo["result"]?["isError"] != .bool(true))

        let fails = try reply(server, #"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"fails","arguments":{}}}"#)
        #expect(fails["result"]?["isError"] == .bool(true))
        #expect(fails["result"]?["content"]?.arrayValue?.first?["text"] == .string("Nope."))

        let missing = try reply(server, #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"missing"}}"#)
        #expect(missing["error"]?["code"] == .number(-32602))
    }
}
