#if MIMI_REALTIME
import Foundation

@main
struct ToolCallsTests {
    typealias Dict = [String:Any]
    static func main() throws {
        guard #available(macOS 14.0, *) else { fatalError("Requires macOS 14") }
        try run()
    }

    @available(macOS 14.0, *)
    static func run() throws {
        func call(_ name: String, _ args: String, _ index: Any = 0, _ id: String = "a") -> Dict {
            ["index":index,"id":id,"type":"function","function":["name":name,"arguments":args]]
        }
        func event(_ calls: [Dict], _ reason: Any = "tool_calls") -> Dict {
            ["choices":[["index":0,"delta":["tool_calls":calls],"finish_reason":reason] as Dict]]
        }
        func batch(_ calls: [Dict]) throws -> [RTCommand] {
            var stream = RTToolStream()
            return try stream.feed(event(calls)) ?? []
        }
        func rejected(_ calls: [Dict]) {
            do { _ = try batch(calls); fatalError("accepted malformed batch") } catch {}
        }
        func program(_ code: String) -> Dict {
            let data = try! JSONEncoder().encode(["code":code,"description":"Offline"])
            return call("run_code",String(decoding:data,as:UTF8.self))
        }
        precondition(RTToolStream.tools.count == 11 && JSONSerialization.isValidJSONObject(RTToolStream.tools))
        var stream = RTToolStream()
        let partial = try stream.feed(event([call("type",#"{"text":"中\uD83"#,1,"b"),
                                             call("cl",#"{"x":1,"#,0,"a")],NSNull()))
        precondition(partial == nil)
        let result = try stream.feed(event([call("ick",#""y":2}"#,0,"1"),
                                            call("Text",#"D\uDE80"}"#,1,"2")]))
        precondition(result == [RTCommand(op:"click",x:1,y:2,callID:"a1"),
                                RTCommand(op:"typeText",text:"中🚀",callID:"b2")])
        let usage = try stream.feed(["choices":[Dict](),"usage":["total_tokens":42]])
        precondition(usage == nil)
        do { _ = try stream.feed(event([])); fatalError("replay") } catch {}
        let code = #"""
        await window.click([1,2]);
        await window.click([3,4],{"clickCount":2});
        await window.click([5,6],{"mouseButton":"right"});
        await window.mouseMove([7,8]);
        await window.drag([1,2],[3,4]);
        await window.scroll({"x":1,"y":2,"deltaLinesX":0,"deltaLinesY":-2});
        await window.typeText("a); \"中文\"");
        await window.pressKey("Tab", ["shift"]);
        """#
        let actions = try batch([program(code),call("done","{}",1,"end")])
        precondition(actions.map(\.op) == ["click","doubleClick","rightClick","move","drag","scroll","typeText","pressKey","done"])
        precondition(actions[4].y2 == 4 && actions[5].dy == -2 && actions[6].text == "a); \"中文\"" && actions[7].modifiers == ["shift"])
        let point = #"{"x":1,"y":2}"#
        let independent = try RTToolStream.decode(id:"f",name:"click",arguments:#"{"x":1,"y":2,"dispatch":"independent_last"}"#)
        precondition(independent[0].independentClick)
        rejected([call("click",#"{"x":1,"y":2,"dispatch":"anything"}"#)])
        rejected([call("move",#"{"x":1,"y":2,"dispatch":"independent"}"#)])
        let direct = try batch([call("click",point),call("doubleClick",point,1,"b"),call("rightClick",point,2,"c"),
            call("scroll",#"{"x":1,"y":2,"dx":-1,"dy":0}"#,3,"d"),call("move",point,4,"e"),
            call("drag",#"{"x":1,"y":2,"x2":3,"y2":4}"#,5,"f"),call("typeText",#"{"text":"字"}"#,6,"g"),
            call("pressKey",#"{"key":"Tab"}"#,7,"h"),call("click",point,8,"i"),call("stop","{}",9,"j")])
        precondition(direct.count == 10 && direct.last?.op == "stop")
        for args in [#"{"x":true,"y":2}"#,#"{"x":1,"\u0078":2,"y":2}"#,#"{"x":1.0,"y":2}"#,
                     #"{"x":01,"y":2}"#,point+"{}", "{}",String(repeating:" ",count:65537)] {
            rejected([call("click",args)])
        }
        for bad in ["window.click([1,2])","await window.click([1,2]); eval(1)",
                    "await app.typeText(1)", "await window.click([true,2])", "await window.click([1,2],{relative:true})",
                    "await window.click([1,2]); await window.pressKey('Tab')"] {
            rejected([program(bad)])
        }
        let series = try batch([program(String(repeating:"await window.click([1,2]);",count:41))])
        precondition(series.count == 41)
        let calls = try batch((0..<42).map { call("click",point,$0,"item\($0)") })
        precondition(calls.count == 42)
        let text = String(repeating:"文",count:25000)
        let longText = try batch([call("typeText", #"{"text":"\#(text)"}"#)])
        precondition(longText.first?.text == text)
        let scroll = try batch([call("scroll",#"{"x":0,"y":0,"dx":-50,"dy":100}"#)])
        precondition(scroll.first?.dy == 100)
        rejected([call("scroll",#"{"x":0,"y":0,"dx":2147483648,"dy":1}"#)])
        rejected([call("click",point,false)])
        rejected([call("done","{}",1)])
        rejected([call("click",point),call("stop","{}",1)])
        rejected([call("click",point),call("stop","{}",0,"b")])
        rejected([call("stop","{}"),call("click",point,1,"b")])
        rejected([call("typeText",#"{"text":"\uD800"}"#)])
        var broken = RTToolStream()
        do { _ = try broken.feed(event([call("click",point)],"length")); fatalError("length") } catch {}
        do { _ = try broken.feed(event([])); fatalError("retry") } catch {}
        print("RTToolStream offline PASS")
    }
}
#endif
