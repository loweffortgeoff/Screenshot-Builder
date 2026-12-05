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

/// A tool call's arguments, checked against the keys the tool accepts. Every accessor returns `nil` for a missing or
/// null key and throws a readable error for a value of the wrong type.
struct Args {
    let values: [String: JSON]

    init(_ json: JSON, allowed: Set<String>) throws {
        guard let object = json.objectValue else { throw BuilderError.message("Arguments must be a JSON object.") }
        if let unknown = object.keys.sorted().first(where: { !allowed.contains($0) }) {
            throw BuilderError.message("Unknown argument \"\(unknown)\". Valid arguments: \(allowed.sorted().joined(separator: ", ")).")
        }
        values = object.filter { $0.value != .null }
    }

    func has(_ key: String) -> Bool { values[key] != nil }

    func string(_ key: String) throws -> String? {
        guard let value = values[key] else { return nil }
        guard let text = value.stringValue else { throw BuilderError.message("\(key) must be a string.") }
        return text
    }

    func requiredString(_ key: String) throws -> String {
        guard let text = try string(key) else { throw BuilderError.message("\(key) is required.") }
        return text
    }

    func double(_ key: String) throws -> Double? {
        guard let value = values[key] else { return nil }
        guard let number = value.doubleValue, number.isFinite else { throw BuilderError.message("\(key) must be a number.") }
        return number
    }

    func int(_ key: String) throws -> Int? {
        guard let number = try double(key) else { return nil }
        guard number.rounded() == number, abs(number) < 1e9 else { throw BuilderError.message("\(key) must be a whole number.") }
        return Int(number)
    }

    func requiredInt(_ key: String) throws -> Int {
        guard let number = try int(key) else { throw BuilderError.message("\(key) is required.") }
        return number
    }

    func bool(_ key: String) throws -> Bool? {
        guard let value = values[key] else { return nil }
        guard let flag = value.boolValue else { throw BuilderError.message("\(key) must be true or false.") }
        return flag
    }

    func stringArray(_ key: String) throws -> [String]? {
        guard let value = values[key] else { return nil }
        guard let items = value.arrayValue?.map(\.stringValue), !items.contains(nil) else {
            throw BuilderError.message("\(key) must be an array of strings.")
        }
        return items.compactMap { $0 }
    }

    func numberArray(_ key: String) throws -> [Double]? {
        guard let value = values[key] else { return nil }
        guard let items = value.arrayValue?.map(\.doubleValue), !items.contains(nil) else {
            throw BuilderError.message("\(key) must be an array of numbers.")
        }
        return items.compactMap { $0 }
    }

    func object(_ key: String) throws -> JSON? {
        guard let value = values[key] else { return nil }
        guard value.objectValue != nil else { throw BuilderError.message("\(key) must be an object.") }
        return value
    }

    /// One of `choices`, exactly as written.
    func choice(_ key: String, from choices: [String]) throws -> String? {
        guard let text = try string(key) else { return nil }
        guard choices.contains(text) else {
            throw BuilderError.message("\"\(text)\" is not a valid \(key). Use one of: \(choices.joined(separator: ", ")).")
        }
        return text
    }

    func enumValue<E: RawRepresentable & CaseIterable>(_ key: String, _ type: E.Type) throws -> E? where E.RawValue == String {
        try choice(key, from: E.allCases.map(\.rawValue)).flatMap(E.init(rawValue:))
    }

    func path(_ key: String) throws -> String? {
        guard let text = try string(key) else { return nil }
        try Args.checkAbsolute(text, key)
        return text
    }

    func requiredPath(_ key: String) throws -> String {
        guard let text = try path(key) else { throw BuilderError.message("\(key) is required.") }
        return text
    }

    func paths(_ key: String) throws -> [String]? {
        guard let items = try stringArray(key) else { return nil }
        for item in items { try Args.checkAbsolute(item, key) }
        return items
    }

    /// A 1-based shot number in `document`, returned 0-based.
    func shotIndex(_ key: String, in document: ShotDocument) throws -> Int {
        let number = try requiredInt(key)
        guard (1...document.shots.count).contains(number) else {
            throw BuilderError.message("Shot \(number) does not exist. The project has \(document.shots.count) shots.")
        }
        return number - 1
    }

    private static func checkAbsolute(_ path: String, _ key: String) throws {
        guard path.hasPrefix("/") else { throw BuilderError.message("Use an absolute path for \(key), not \"\(path)\".") }
    }
}

/// JSON Schema pieces for tool input schemas.
enum Schema {
    static func object(_ properties: [String: JSON], required: [String] = []) -> JSON {
        .object(["type": .string("object"), "properties": .object(properties),
                 "required": .array(required.map(JSON.string)), "additionalProperties": .bool(false)])
    }
    static func string(_ description: String) -> JSON { .object(["type": .string("string"), "description": .string(description)]) }
    static func number(_ description: String) -> JSON { .object(["type": .string("number"), "description": .string(description)]) }
    static func integer(_ description: String) -> JSON { .object(["type": .string("integer"), "description": .string(description)]) }
    static func boolean(_ description: String) -> JSON { .object(["type": .string("boolean"), "description": .string(description)]) }
    static func array(of items: JSON, _ description: String) -> JSON {
        .object(["type": .string("array"), "items": items, "description": .string(description)])
    }
    static func strings(_ description: String) -> JSON { array(of: .object(["type": .string("string")]), description) }
    static func choice(_ values: [String], _ description: String) -> JSON {
        .object(["type": .string("string"), "enum": .array(values.map(JSON.string)), "description": .string(description)])
    }
    static func enumeration<E: RawRepresentable & CaseIterable>(_ type: E.Type, _ description: String) -> JSON where E.RawValue == String {
        choice(E.allCases.map(\.rawValue), description)
    }
    static let project = string("Absolute path of the .shotset project.")
    static let shot = integer("Shot number, starting at 1.")
}
