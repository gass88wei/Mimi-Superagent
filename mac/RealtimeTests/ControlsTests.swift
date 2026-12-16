#if MIMI_REALTIME && MIMI_FRAME_TESTS
import AppKit

@main struct ControlsTests {
    @MainActor static func main() {
        guard #available(macOS 14, *) else { fatalError("Requires macOS 14") }
        _ = NSApplication.shared
        RTControls.smokeTest()
        print("ControlsTests PASS")
    }
}
#endif
