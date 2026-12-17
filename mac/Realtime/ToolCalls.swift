#if MIMI_REALTIME
import Foundation

@available(macOS 14.0, *)
struct RTCommand: Sendable, Equatable {
    let op: String
    let x, y, x2, y2, dx, dy: Int
    let text: String
    let modifiers: [String]
    let callID: String
    let dispatch: String?
    var after: [Int]? = nil
    var box: [Int]? = nil
    var rule: RTVisualRule? = nil
    var finishOnCondition = false
    var expected: RTVisualRule? = nil
    var releaseOnDelivery = false
    var independentClick: Bool {
        op == "click" && modifiers.isEmpty && (dispatch == "independent" || dispatch == "independent_last")
    }

    init(op: String, x: Int = 0, y: Int = 0, x2: Int = 0, y2: Int = 0,
         dx: Int = 0, dy: Int = 0, text: String = "", modifiers: [String] = [], callID: String = "", dispatch: String? = nil) {
        self.op = op
        self.x = x; self.y = y; self.x2 = x2; self.y2 = y2
        self.dx = dx; self.dy = dy
        self.text = text; self.modifiers = modifiers; self.callID = callID
        self.dispatch = dispatch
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
                guard result[key] == nil else { throw ToolError.invalid }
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
    // A sealed plan binds to the request image. References are zero-based step indices.
    static var planTool: [String:Any] {
        let fields: [String:Any] = [
            "title":["type":"string"],
            "rule":RTVisualRule.schema,
            "expected":RTVisualRule.schema,
            "releaseOnDelivery":["type":"boolean","description":"Set only if a successful input receipt followed by a new frame is sufficient, without assuming the effect."],
            "finishOnCondition":["type":"boolean","description":"Only for a user-defined final observable check. True permits completion on verified presence, or on disappearance after a recurring action with missing=advance."],
            "after":["type":"array","items":["type":"integer"]] as [String:Any],
            "box":["type":"array","items":["type":"integer"]] as [String:Any],
            "operation":["type":"string","enum":["click","doubleClick","rightClick","verify"]]
        ]
        let step: [String:Any] = ["type":"object","properties":fields,
            "required":["title","operation"],"additionalProperties":false]
        return ["type":"function","name":"target_plan",
            "description":"Submit alone. title describes the target. Choose one binding: rule for a dynamic visual class with one matching connected object, exact accessible title, or a tight distinctive visual box [left,top,right,bottom] inclusive with the intended click at its center. Box refers to the current image. after lists zero-based prerequisites, [] for independent roots. Omit after for sequential steps. verify checks presence without clicking. Before a successor, a single gesture needs an expected visual rule (trigger once, matches after delivery) or explicit releaseOnDelivery. Repeating nodes with successors must exit on missing=advance.",
            "parameters":["type":"object","properties":["steps":["type":"array","items":step]],
                          "required":["steps"],"additionalProperties":false] as [String:Any]]
    }

    static func plan(id: String, arguments: String) throws -> [RTCommand] {
        guard let object = try JSONSerialization.jsonObject(with: Data(arguments.utf8)) as? [String:Any],
              object.count == 1, let steps = object["steps"] as? [[String:Any]], !steps.isEmpty
        else { throw ToolError.invalid }
        func integers(_ value: Any?) throws -> [Int]? {
            guard let value else { return nil }
            guard let numbers = value as? [NSNumber] else { throw ToolError.invalid }
            return try numbers.map {
                guard CFGetTypeID($0) != CFBooleanGetTypeID(), let n = Int($0.stringValue), n >= 0
                else { throw ToolError.invalid }
                return n
            }
        }
        let commands = try steps.enumerated().map { index, step -> RTCommand in
            guard Set(step.keys).isSubset(of:["title","operation","after","box","rule","expected","releaseOnDelivery","finishOnCondition"]),
                  let title = step["title"] as? String,
                  !title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  let op = step["operation"] as? String,
                  ["click","doubleClick","rightClick","verify"].contains(op)
            else { throw ToolError.invalid }
            var command = RTCommand(op:"target_plan",text:title,callID:id,dispatch:op)
            command.after = try integers(step["after"]) ?? (index == 0 ? [] : [index-1])
            if let box = try integers(step["box"]) {
                guard box.count == 4, box[0] < box[2], box[1] < box[3] else { throw ToolError.invalid }
                command.box = box
            }
            if let object = step["rule"] {
                let rule = try RTVisualRule.parse(object)
                guard !rule.recurring || op == "click" else { throw ToolError.invalid }
                command.rule = rule
            }
            if let value = step["releaseOnDelivery"] {
                guard let flag = value as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else { throw ToolError.invalid }
                command.releaseOnDelivery = flag.boolValue
            }
            if let value = step["expected"] {
                let condition = try RTVisualRule.parse(value)
                guard !condition.recurring, !command.releaseOnDelivery else { throw ToolError.invalid }
                command.expected = condition
            }
            if op == "verify" || command.rule?.recurring == true {
                guard command.expected == nil && !command.releaseOnDelivery else { throw ToolError.invalid }
            }
            if let value = step["finishOnCondition"] {
                guard let flag = value as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID(),
                      !flag.boolValue || op == "verify" || command.expected != nil || command.rule?.missing == .advance
                else { throw ToolError.invalid }
                command.finishOnCondition = flag.boolValue
            }
            return command
        }
        var incoming = commands.map { $0.after!.count }
        var edges = Array(repeating:[Int](),count:commands.count)
        for (i,c) in commands.enumerated() {
            let parents = c.after!
            guard Set(parents).count == parents.count else { throw ToolError.invalid }
            for j in parents {
                guard commands.indices.contains(j) else { throw ToolError.invalid }
                edges[j].append(i)
            }
        }
        for i in edges.indices where !edges[i].isEmpty {
            let node = commands[i]
            if let rule = node.rule, rule.recurring {
                guard rule.missing == .advance else { throw ToolError.invalid }
            } else {
                guard node.dispatch == "verify" || node.expected != nil || node.releaseOnDelivery else {
                    throw ToolError.invalid
                }
            }
        }
        // A local finish must be the sole sink: every other node is its ancestor.
        if commands.contains(where: { $0.finishOnCondition }) {
            let sinks = edges.indices.filter { edges[$0].isEmpty }
            guard sinks.count == 1, commands[sinks[0]].finishOnCondition,
                  commands.filter({ $0.finishOnCondition }).count == 1 else { throw ToolError.invalid }
        }
        var ready = incoming.indices.filter { incoming[$0] == 0 }
        var count = 0
        while let i = ready.popLast() {
            count += 1
            for j in edges[i] {
                incoming[j] -= 1
                if incoming[j] == 0 { ready.append(j) }
            }
        }
        guard count == commands.count, commands.contains(where: { $0.dispatch != "verify" })
        else { throw ToolError.invalid }
        return commands
    }

    private struct Call {
        var id = "", name = "", args = ""
    }
    private var calls: [Int: Call] = [:]
    private var closed = false
    private var finished = false
    init() {}

    private static let specs: [(String,[String])] = [
        ("click",["x","y"]), ("doubleClick",["x","y"]), ("rightClick",["x","y"]),
        ("scroll",["x","y","dx","dy"]), ("move",["x","y"]), ("drag",["x","y","x2","y2"]),
        ("typeText",["text"]), ("pressKey",["key","modifiers"]), ("done",[]), ("stop",[]),
        ("run_code",["code","description"])
    ]
    private static let mods = ["command","control","option","shift"]
    static let guidance = """
    Use function calls in execution order. Put done or stop last.
    Use integer coordinates inside the latest image of the bound window. Scroll dx/dy are signed lines,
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
                case "dx","dy": properties[field] = ["type":"integer","minimum":Int(Int32.min),"maximum":Int(Int32.max)] as Object
                default: properties[field] = ["type":"integer","minimum":0] as Object
                }
            }
            let params: Object = ["type":"object","properties":properties,"additionalProperties":false,
                                  "required":fields.filter { $0 != "modifiers" }]
            let function: Object = ["name":name,"parameters":params,
                                    "description":name == "run_code" ? guidance : "Bound window: " + name]
            return ["type":"function","function":function]
        }
    }

    private static func command(_ op: String, _ raw: Object, _ id: String) throws -> RTCommand {
        var args = raw
        var dispatch: String?
        if let value = args.removeValue(forKey: "dispatch") {
            guard op == "click", let marker = value as? String,
                  ["independent","independent_last"].contains(marker) else { throw ToolError.invalid }
            dispatch = marker
        }
        guard op != "run_code", let fields = specs.first(where: { $0.0 == op })?.1,
              Set(args.keys).isSubset(of: fields),
              let modifiers = (args["modifiers"] ?? [String]()) as? [String],
              Set(modifiers).count == modifiers.count, Set(modifiers).isSubset(of: mods) else { throw ToolError.invalid }
        for field in fields where field != "modifiers" {
            if field == "text" || field == "key" {
                guard let s = args[field] as? String, !s.isEmpty else { throw ToolError.invalid }
            } else {
                guard let n = args[field] as? Int,
                      (field.hasPrefix("d") ? Int32(exactly: n) != nil : n >= 0) else { throw ToolError.invalid }
            }
        }
        func n(_ k: String) -> Int { args[k] as? Int ?? 0 }
        guard op != "scroll" || n("dx") != 0 || n("dy") != 0 else { throw ToolError.invalid }
        return RTCommand(op: op, x:n("x"), y:n("y"), x2:n("x2"), y2:n("y2"), dx:n("dx"), dy:n("dy"),
                         text:(args["key"] ?? args["text"]) as? String ?? "", modifiers:modifiers, callID:id, dispatch:dispatch)
    }

    static func decode(id: String, name: String, arguments: String) throws -> [RTCommand] {
        guard !id.isEmpty, id.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) else { throw ToolError.invalid }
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
                      let description = args["description"] as? String,
                      !description.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw ToolError.invalid }
                var program = Literals(code)
                repeat {
                    let (op, fields) = try program.statement()
                    result.append(try Self.command(op, fields, c.id))
                } while program.i < program.bytes.count
            } else {
                result.append(try Self.command(c.name, args, c.id))
            }
        }
        guard !result.isEmpty, !result.dropLast().contains(where: { ["done","stop"].contains($0.op) })
        else { throw ToolError.invalid }
        return result
    }

    private func index(_ value: Any?) throws -> Int {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              let i = Int(n.stringValue), i >= 0 else { throw ToolError.invalid }
        return i
    }

    mutating func feed(_ event: [String:Any]) throws -> [RTCommand]? {
        // Any thrown error permanently poisons the stream.
        if finished, event["error"] == nil, let choices = event["choices"] as? [Object], choices.isEmpty { return nil }
        guard !closed else { throw ToolError.invalid }
        closed = true
        guard event["error"] == nil, let choices = event["choices"] as? [Object],
              choices.count <= 1 else { throw ToolError.invalid }
        guard let choice = choices.first else { closed = false; return nil }
        guard try index(choice["index"] ?? 0) == 0,
              let delta = (choice["delta"] ?? Object()) as? Object,
              let chunks = (delta["tool_calls"] is NSNull ? [] : delta["tool_calls"] ?? [Object]()) as? [Object] else { throw ToolError.invalid }
        var seen = Set<Int>()
        for chunk in chunks {
            let i = try index(chunk["index"])
            guard seen.insert(i).inserted, chunk["type"] == nil || chunk["type"] is NSNull || chunk["type"] as? String == "function",
                  let f = (chunk["function"] ?? Object()) as? Object else { throw ToolError.invalid }
            var call = calls[i] ?? Call()
            for (key, raw) in [("id",chunk["id"]),("name",f["name"]),("arguments",f["arguments"])] {
                guard let raw = raw, !(raw is NSNull) else { continue }
                guard let s = raw as? String else { throw ToolError.invalid }
                switch key {
                case "id": call.id += s
                case "name": call.name += s
                default: call.args += s
                }
            }
            guard call.id.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) else { throw ToolError.invalid }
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
