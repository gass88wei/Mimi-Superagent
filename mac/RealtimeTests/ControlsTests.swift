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
        RTControls.smokeTest()
        print("ControlsTests PASS")
    }
}
#endif
