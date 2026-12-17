#if MIMI_REALTIME && MIMI_FRAME_TESTS
import AppKit

@main struct ControlsTests {
    @MainActor static func main() {
        guard #available(macOS 14, *) else { fatalError("Requires macOS 14") }
        _ = NSApplication.shared
        var events = RTBeamEvents()
        for id in 1...3 {
            precondition(events.accept(["kind":"post","action_id":id,"op":"click"]).isEmpty)
        }
        precondition(events.accept(["kind":"receipt","action_id":3,"ok":true]).isEmpty)
        precondition(events.accept(["kind":"receipt","action_id":2,"ok":false]).isEmpty)
        let trail = events.accept(["kind":"receipt","action_id":1,"ok":true])
        precondition(trail.compactMap { $0["action_id"] as? Int } == [1,1,3,3])
        precondition(events.accept(["kind":"receipt","action_id":1,"ok":true]).isEmpty)
        let audit = RTSessionAudit()
        audit.record(["kind":"request_started","cause":"initial","request_id":1,"title":"private-title","key":"secret"])
        audit.record(["kind":"frame","pixels":Data([1])])
        let exported = try! JSONSerialization.jsonObject(with:audit.data()) as! [String:Any]
        let rows = exported["events"] as! [[String:Any]]
        precondition(rows.count == 1 && audit.starts == 1 && rows[0]["cause"] as? String == "initial")
        precondition(rows[0]["key"] == nil && rows[0]["title"] == nil)
        RTControls.smokeTest()
        print("ControlsTests PASS")
    }
}
#endif
