#if MIMI_REALTIME
    import AppKit
    import ApplicationServices

    /// Exact-title binding within the selected window, rechecked before input.
    @available(macOS 14, *)
    struct RTNamedButton: Sendable {
        let pid: Int32
        let title: String
        var buttonsOnly = true
        private var identifier: String { buttonsOnly ? "named_button" : "named_control" }

        private func attr(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(e, key as CFString, &value) == .success else {
                return nil
            }
            return value
        }

        private func rect(_ element: AXUIElement) -> CGRect? {
            var origin = CGPoint.zero
            var size = CGSize.zero
            guard let p = attr(element, kAXPositionAttribute), let s = attr(element, kAXSizeAttribute),
                CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID(),
                AXValueGetValue(p as! AXValue, .cgPoint, &origin),
                AXValueGetValue(s as! AXValue, .cgSize, &size),
                size.width > 0, size.height > 0
            else { return nil }
            return CGRect(origin: origin, size: size)
        }

        private func matches(_ element: AXUIElement) -> Bool {
            let roles = buttonsOnly ? [kAXButtonRole] :
                [kAXButtonRole,kAXCheckBoxRole,kAXRadioButtonRole,"AXLink",kAXTextFieldRole]
            guard let role = attr(element, kAXRoleAttribute) as? String, roles.contains(role),
                attr(element, kAXEnabledAttribute) as? Bool == true
            else { return false }
            let label = (attr(element, kAXTitleAttribute) as? String) ?? ""
            return (label.isEmpty ? attr(element, kAXDescriptionAttribute) as? String : label) == title
        }

        private func focused(_ app: AXUIElement, _ frame: RTFrame) -> AXUIElement? {
            guard let w = attr(app, kAXFocusedWindowAttribute), CFGetTypeID(w) == AXUIElementGetTypeID(),
                rect(w as! AXUIElement) == frame.captureBounds
            else { return nil }
            return (w as! AXUIElement)
        }

        private func unique(_ frame: RTFrame) -> CGRect? {
            let app = AXUIElementCreateApplication(pid)
            guard let root = focused(app, frame) else { return nil }
            var stack = [root]
            var seen = Set<AXUIElement>()
            var match: CGRect?
            while let element = stack.popLast() {
                guard seen.insert(element).inserted else { continue }
                if matches(element) {
                    guard match == nil, let box = rect(element), frame.captureBounds.contains(box) else {
                        return nil
                    }
                    match = box
                }
                if let children = attr(element, kAXChildrenAttribute) as? [AXUIElement] {
                    stack.append(contentsOf: children)
                }
            }
            return match
        }

        private func validate(_ frame: RTFrame, _ command: RTCommand) -> Bool {
            let app = AXUIElementCreateApplication(pid)
            guard let window = focused(app, frame) else { return false }
            let rect = frame.captureBounds
            let x = rect.minX + (Double(command.x) + 0.5) * rect.width / Double(frame.width)
            let y = rect.minY + (Double(command.y) + 0.5) * rect.height / Double(frame.height)
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(app, Float(x), Float(y), &hit) == .success,
                let hit, matches(hit), let owner = attr(hit, kAXWindowAttribute),
                CFEqual(owner, window)
            else { return false }
            return true
        }

        var adapter: RTVisualAdapter {
            RTVisualAdapter(
                id: identifier,
                description: "the unique enabled control named \(title) in the selected window",
                validate: { frame, command in validate(frame, command) }
            ) { frame, _, _ in
                guard let box = unique(frame) else { return nil }
                let frameBox = frame.captureBounds
                let sx = Double(frame.width) / frameBox.width
                let sy = Double(frame.height) / frameBox.height
                let bounds = CGRect(
                    x: (box.minX - frameBox.minX) * sx, y: (box.minY - frameBox.minY) * sy,
                    width: box.width * sx, height: box.height * sy)
                let x = Int(bounds.midX)
                let y = Int(bounds.midY)
                return RTVisualTarget(
                    id: identifier, bounds: bounds, signature: Data(title.utf8),
                    actionKey: Data(title.utf8)
                ) { _ in RTCommand(op: "click", x: x, y: y) }
            }
        }
    }
#endif
