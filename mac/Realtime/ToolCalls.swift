#if MIMI_REALTIME
import Foundation

@available(macOS 14.0, *)
struct RTCommand: Sendable, Equatable {
    let op: String
    let x, y, x2, y2, dx, dy: Int
    let text: String
    let modifiers: [String]
    let callID: String

    init(op: String, x: Int = 0, y: Int = 0, x2: Int = 0, y2: Int = 0,
         dx: Int = 0, dy: Int = 0, text: String = "", modifiers: [String] = [], callID: String = "") {
        self.op = op
        self.x = x; self.y = y; self.x2 = x2; self.y2 = y2
        self.dx = dx; self.dy = dy
        self.text = text; self.modifiers = modifiers; self.callID = callID
    }
}

private enum ToolError: Error { case invalid }
private typealias Object = [String: Any]

// Only JSON strings, integers, arrays and objects. Check keys before dictionary insertion.
private struct Literals {
    let bytes: [UInt8]
    var i = 0
    init(_ s: String) { bytes = Array(s.utf8) }

    mutating func space() {
        while i < bytes.count && [9,10,13,32].contains(bytes[i]) { i += 1 }
    }

    mutating func take(_ token: String) -> Bool {
        space()
        guard bytes[i...].starts(with: token.utf8) else { return false }
        i += token.utf8.count
        return true
    }

    mutating func require(_ token: String) throws {
        guard take(token) else { throw ToolError.invalid }
    }

    mutating func string() throws -> String {
        try require("\"")
        let start = i - 1
        while i < bytes.count {
            let byte = bytes[i]
            i += 1
            if byte == 92 {
                guard i < bytes.count else { throw ToolError.invalid }
                i += 1
            } else if byte == 34 {
                guard let s = try? JSONDecoder().decode(String.self, from: Data(bytes[start..<i])),
                      !s.utf8.contains(0) else { throw ToolError.invalid }
                return s
            }
        }
        throw ToolError.invalid
    }

    mutating func value(_ depth: Int = 0) throws -> Any {
        space()
        guard depth < 5, i < bytes.count else { throw ToolError.invalid }
        if bytes[i] == 34 { return try string() }
        if take("{") {
            var result: Object = [:]
            if take("}") { return result }
            repeat {
                let key = try string()
                guard result.count < 10, result[key] == nil else { throw ToolError.invalid }
                try require(":")
                result[key] = try value(depth + 1)
            } while take(",")
            try require("}")
            return result
        }
        if take("[") {
            var result: [Any] = []
            repeat {
                if result.isEmpty && take("]") { return result }
                guard result.count < 4 else { throw ToolError.invalid }
                result.append(try value(depth + 1))
            } while take(",")
            try require("]")
            return result
        }
        let start = i
        if bytes[i] == 45 { i += 1 }
        let digits = i
        while i < bytes.count && (48...57).contains(bytes[i]) { i += 1 }
        guard digits < i, i == digits + 1 || bytes[digits] != 48,
              let n = Int(String(decoding: bytes[start..<i], as: UTF8.self)) else { throw ToolError.invalid }
        return n
    }

    mutating func statement() throws -> (String, Object) {
        try require("await")
        let end = i
        try require("window.")
        guard i > end + 7 else { throw ToolError.invalid }
        let start = i
        while i < bytes.count && ((65...90).contains(bytes[i]) || (97...122).contains(bytes[i])) { i += 1 }
        var op = String(decoding: bytes[start..<i], as: UTF8.self)
        try require("(")
        let first = try value()
        var args: Object = [:]
        switch op {
        case "typeText": args["text"] = first
        case "pressKey":
            args["key"] = first
            if take(",") { args["modifiers"] = try value() }
        case "scroll":
            guard let d = first as? Object, Set(d.keys) == ["x","y","deltaLinesX","deltaLinesY"] else { throw ToolError.invalid }
            args = ["x":d["x"]!, "y":d["y"]!, "dx":d["deltaLinesX"]!, "dy":d["deltaLinesY"]!]
        case "mouseMove", "drag", "click":
            guard let p = first as? [Int], p.count == 2 else { throw ToolError.invalid }
            args = ["x":p[0], "y":p[1]]
            if op == "mouseMove" { op = "move" }
            else if op == "drag" {
                try require(",")
                guard let q = try value() as? [Int], q.count == 2 else { throw ToolError.invalid }
                args["x2"] = q[0]; args["y2"] = q[1]
            } else if take(",") {
                guard let opts = try value() as? Object, Set(opts.keys).isSubset(of: ["mouseButton","clickCount"]),
                      let button = (opts["mouseButton"] ?? "left") as? String,
                      let count = (opts["clickCount"] ?? 1) as? Int else { throw ToolError.invalid }
                switch (button,count) {
                case ("left",1): break
                case ("left",2): op = "doubleClick"
                case ("right",1): op = "rightClick"
                default: throw ToolError.invalid
                }
            }
        default: throw ToolError.invalid
        }
        try require(")")
        space()
        if i < bytes.count { try require(";") }
        space()
        return (op,args)
    }
}

@available(macOS 14.0, *)
struct RTToolStream {
    private struct Call {
        var id = "", name = "", args = ""
    }
    private var calls: [Int: Call] = [:]
    private var closed = false
    private var finished = false
    private var remaining = 65536
    private var events = 8192
    init() {}

    private static let specs: [(String,[String])] = [
        ("click",["x","y"]), ("doubleClick",["x","y"]), ("rightClick",["x","y"]),
        ("scroll",["x","y","dx","dy"]), ("move",["x","y"]), ("drag",["x","y","x2","y2"]),
        ("typeText",["text"]), ("pressKey",["key","modifiers"]), ("done",[]), ("stop",[]),
        ("run_code",["code","description"])
    ]
    private static let mods = ["command","control","option","shift"]
    static let guidance = """
    Use function calls only, in execution order. At most 10 actions per response including any final done or stop.
    Use latest screenshot pixels (integers 0..65535) in the bound window. Scroll dx/dy are lines -10..10,
    positive left/up, not both zero. Keys are single key names, modifiers optional unique command/control/option/shift.
    run_code requires code and a short nonempty description. Only semicolon-separated await window.method(...)
    statements with strict JSON literals. Supported: click([x,y], optional {"mouseButton":"left" or "right","clickCount":1 or 2}),
    right only once; mouseMove([x,y]); drag([x,y],[x2,y2]); scroll({"x":1,"y":2,"deltaLinesX":0,"deltaLinesY":-1});
    typeText("text"); pressKey("Tab",["shift"]). No other objects, expressions or options.
    """
    static var tools: [[String: Any]] {
        specs.map { name, fields in
            var properties: Object = [:]
            for field in fields {
                switch field {
                case "modifiers": properties[field] = ["type":"array","uniqueItems":true,"items":["type":"string","enum":mods]] as Object
                case "text","key","code","description": properties[field] = ["type":"string","minLength":1] as Object
                case "dx","dy": properties[field] = ["type":"integer","minimum":-10,"maximum":10] as Object
                default: properties[field] = ["type":"integer","minimum":0,"maximum":65535] as Object
                }
            }
            let params: Object = ["type":"object","properties":properties,"additionalProperties":false,
                                  "required":fields.filter { $0 != "modifiers" }]
            let function: Object = ["name":name,"parameters":params,
                                    "description":name == "run_code" ? guidance : "Bound window: " + name]
            return ["type":"function","function":function]
        }
    }

    private static func command(_ op: String, _ args: Object, _ id: String) throws -> RTCommand {
        guard op != "run_code", let fields = specs.first(where: { $0.0 == op })?.1,
              Set(args.keys).isSubset(of: fields),
              let modifiers = (args["modifiers"] ?? [String]()) as? [String],
              Set(modifiers).count == modifiers.count, Set(modifiers).isSubset(of: mods) else { throw ToolError.invalid }
        for field in fields where field != "modifiers" {
            if field == "text" || field == "key" {
                guard let s = args[field] as? String, !s.isEmpty, s.utf8.count <= (field == "key" ? 64 : 16384) else { throw ToolError.invalid }
            } else {
                let range = field.hasPrefix("d") ? -10...10 : 0...65535
                guard let n = args[field] as? Int, range.contains(n) else { throw ToolError.invalid }
            }
        }
        func n(_ k: String) -> Int { args[k] as? Int ?? 0 }
        guard op != "scroll" || n("dx") != 0 || n("dy") != 0 else { throw ToolError.invalid }
        return RTCommand(op: op, x:n("x"), y:n("y"), x2:n("x2"), y2:n("y2"), dx:n("dx"), dy:n("dy"),
                         text:(args["key"] ?? args["text"]) as? String ?? "", modifiers:modifiers, callID:id)
    }

    static func decode(id: String, name: String, arguments: String) throws -> [RTCommand] {
        guard !id.isEmpty, id.utf8.count <= 256, id.utf8.allSatisfy({ $0 > 32 && $0 < 127 }),
              name.utf8.count <= 32, arguments.utf8.count <= 65536 else { throw ToolError.invalid }
        var stream = RTToolStream()
        stream.calls[0] = Call(id: id, name: name, args: arguments)
        return try stream.finish()
    }

    private func finish() throws -> [RTCommand] {
        var ids = Set<String>()
        var result: [RTCommand] = []
        for index in 0..<calls.count {
            guard let c = calls[index], !c.id.isEmpty, ids.insert(c.id).inserted else { throw ToolError.invalid }
            var parser = Literals(c.args)
            guard let args = try parser.value() as? Object else { throw ToolError.invalid }
            parser.space()
            guard parser.i == parser.bytes.count else { throw ToolError.invalid }
            if c.name == "run_code" {
                guard args.count == 2, let code = args["code"] as? String,
                      let description = args["description"] as? String, description.utf8.count <= 1024,
                      !description.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw ToolError.invalid }
                var program = Literals(code)
                repeat {
                    guard result.count < 10 else { throw ToolError.invalid }
                    let (op, fields) = try program.statement()
                    result.append(try Self.command(op, fields, c.id))
                } while program.i < program.bytes.count
            } else {
                result.append(try Self.command(c.name, args, c.id))
            }
        }
        guard (1...10).contains(result.count), !result.dropLast().contains(where: { ["done","stop"].contains($0.op) })
        else { throw ToolError.invalid }
        return result
    }

    private func index(_ value: Any?) throws -> Int {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              let i = Int(n.stringValue), (0..<10).contains(i) else { throw ToolError.invalid }
        return i
    }

    mutating func feed(_ event: [String:Any]) throws -> [RTCommand]? {
        // Any thrown error permanently poisons the stream.
        events -= 1
        if finished, events >= 0, event["error"] == nil, let choices = event["choices"] as? [Object], choices.isEmpty { return nil }
        guard !closed else { throw ToolError.invalid }
        closed = true
        guard events >= 0, event["error"] == nil, let choices = event["choices"] as? [Object],
              choices.count <= 1 else { throw ToolError.invalid }
        guard let choice = choices.first else { closed = false; return nil }
        guard try index(choice["index"] ?? 0) == 0,
              let delta = (choice["delta"] ?? Object()) as? Object,
              let chunks = (delta["tool_calls"] is NSNull ? [] : delta["tool_calls"] ?? [Object]()) as? [Object],
              chunks.count <= 10 else { throw ToolError.invalid }
        var seen = Set<Int>()
        for chunk in chunks {
            let i = try index(chunk["index"])
            guard seen.insert(i).inserted, chunk["type"] == nil || chunk["type"] is NSNull || chunk["type"] as? String == "function",
                  let f = (chunk["function"] ?? Object()) as? Object else { throw ToolError.invalid }
            var call = calls[i] ?? Call()
            for (key, raw) in [("id",chunk["id"]),("name",f["name"]),("arguments",f["arguments"])] {
                guard let raw = raw, !(raw is NSNull) else { continue }
                guard let s = raw as? String, s.utf8.count <= remaining else { throw ToolError.invalid }
                remaining -= s.utf8.count
                switch key {
                case "id": call.id += s
                case "name": call.name += s
                default: call.args += s
                }
            }
            guard call.id.utf8.count <= 256, call.name.utf8.count <= 32,
                  call.id.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) else { throw ToolError.invalid }
            calls[i] = call
        }
        if let reason = choice["finish_reason"], !(reason is NSNull) {
            guard reason as? String == "tool_calls" else { throw ToolError.invalid }
            let commands = try finish()
            finished = true
            return commands
        }
        closed = false
        return nil
    }
}
#endif
