import AppKit

@available(macOS 14, *)
@MainActor final class RTControls: NSObject, NSWindowDelegate {
    private static let shared = RTControls()
    static func present() {
        let c = shared
        if c.product != nil { c.end("已接管", "manual") }
        c.show()
    }

    private struct Target: Equatable {
        let pid: Int32
        let id: UInt32
        let title: String
    }
    private let panel = NSWindow(contentRect: .zero, styleMask: [.titled, .closable],
                                 backing: .buffered, defer: false)
    private let picker = NSPopUpButton()
    private let key = NSSecureTextField()
    private let goal = NSTextField()
    private let continuous = NSButton(checkboxWithTitle: "连续点击（仅文字目标）", target: nil, action: nil)
    private let speechButton = NSButton(title: "语音开始", target: nil, action: nil)
    private var optical: RTOptical?
    private let consent = NSButton(checkboxWithTitle: "允许上传所选窗口画面，并授权本次最多点击该窗口一次", target: nil, action: nil)
    private let info = NSTextField(wrappingLabelWithString: "等待开始")
    private let transcript = NSTextField(wrappingLabelWithString: " ")
    private var targets = [Target]()
    private var item: NSStatusItem?
    private var product: RTProduct?
    private var voice: RTVoice?
    private var launch: Task<Void, Never>?
    private var epoch = 0
    private var approvals = 0
    private var receipts = Set<Int>()
    private var feedback = Set<Int>()
    private var spokenFinal = false

    private override init() {
        super.init()
        panel.title = "Mimi · 视觉操作 V4.5"
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.delegate = self
        key.placeholderString = "模型 API 密钥（仅本次使用）"
        goal.placeholderString = "输入点击目标，或直接选择语音开始"
        picker.target = self
        picker.action = #selector(changed)
        func button(_ title: String, _ action: Selector) -> NSButton {
            NSButton(title: title, target: self, action: action)
        }
        let row = NSStackView(views: [picker, button("刷新", #selector(refresh))])
        picker.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        continuous.target = self
        continuous.action = #selector(modeChanged)
        speechButton.target = self
        speechButton.action = #selector(startVoice)
        modeChanged()
        let actions = NSStackView(views: [button("开始", #selector(startText)),
            speechButton, button("取消", #selector(cancel))])
        let note = NSTextField(wrappingLabelWithString:
            "画面会发给模型。中文语音由本机 18766 端口识别，临时转写仅供预判，定稿后才允许点击。\n手动输入即接管，也可点菜单栏 Mimi。恢复需重新授权并开始新会话。")
        let stack = NSStackView(views: [row, key, goal, note, continuous, consent, actions, info, transcript])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18)
        for view in [row, key, goal, note, info, transcript] as [NSView] {
            view.widthAnchor.constraint(equalToConstant: 440).isActive = true
        }
        transcript.maximumNumberOfLines = 3
        panel.contentView = stack
        panel.setContentSize(NSSize(width: 476, height: stack.fittingSize.height + 52))
        panel.center()
    }

    private func windows() -> [Target] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        return (list as? [[String: Any]] ?? []).compactMap { w in
            guard w[kCGWindowLayer as String] as? Int == 0,
                  let pid = w[kCGWindowOwnerPID as String] as? Int32, pid != getpid(),
                  let id = w[kCGWindowNumber as String] as? UInt32,
                  let app = w[kCGWindowOwnerName as String] as? String,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { return nil }
            let title = w[kCGWindowName as String] as? String ?? ""
            return Target(pid: pid, id: id, title: "\(app) · PID \(pid) · ID \(id)  \(title)")
        }
    }

    private func show() {
        refresh()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc private func modeChanged() {
        let multi = continuous.state == .on
        speechButton.isEnabled = !multi
        consent.title = multi
            ? "允许上传所选窗口画面，并授权本次文字目标 30 秒内最多点击 10 次"
            : "允许上传所选窗口画面，并授权本次最多点击该窗口一次"
        changed()
    }

    @objc private func changed() { consent.state = .off }
    @objc private func refresh() {
        changed()
        targets = windows()
        picker.removeAllItems()
        picker.addItems(withTitles: ["请选择可见窗口"] + targets.map(\.title))
    }
    @objc private func startText() { begin(false) }
    @objc private func startVoice() { begin(true) }
    @objc private func takeover() { end("已人工接管", "manual"); show() }
    @objc private func cancel() { end("已取消", "cancel"); show() }
    func windowWillClose(_ notification: Notification) {
        end("已关闭", "closed")
        transcript.stringValue = " "
        goal.stringValue = ""
    }

    private func status(_ text: String) {
        info.stringValue = text
        item?.button?.title = "Mimi · " + text
        item?.button?.toolTip = transcript.stringValue
    }

    private func end(_ message: String, _ reason: String) {
        epoch += 1
        launch?.cancel()
        launch = nil
        voice?.stop()
        voice = nil
        let old = product
        product = nil
        old?.stop(reason)
        optical?.stop()
        optical = nil
        continuous.state = .off
        modeChanged()
        key.stringValue = ""
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
        status(message)
    }

    private func begin(_ speech: Bool) {
        let multi = continuous.state == .on
        guard !speech || !multi else { return }
        let limit = multi ? 10 : 1
        let index = picker.indexOfSelectedItem - 1
        let text = speech ? "" : goal.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard targets.indices.contains(index), consent.state == .on,
              !key.stringValue.isEmpty, speech || !text.isEmpty else {
            status("请选择窗口、填写密钥和目标，并勾选授权。")
            return
        }
        let target = targets[index]
        guard windows().contains(target), let app = NSRunningApplication(processIdentifier: target.pid) else {
            refresh()
            status("窗口已变化，请重新选择。")
            return
        }
        let secret = key.stringValue
        end("正在切换窗口", "replaced")
        let token = epoch
        approvals = 0
        receipts.removeAll()
        feedback.removeAll()
        optical = RTOptical(pid: target.pid, windowID: target.id)
        spokenFinal = false
        transcript.stringValue = " "
        let session = RTProduct(pid: target.pid, windowID: target.id, key: secret, goal: text,
            limit: limit, seconds: multi ? 30 : 45, optical: false, emit: { [weak self] event in
                guard let self, self.epoch == token else { return }
                let kind = event["kind"] as? String
                if kind != "stopped" { self.optical?.ingest(event) }
                switch kind {
                case "receipt":
                    if event["ok"] as? Bool == true, let seq = event["seq"] as? Int {
                        self.receipts.insert(seq)
                    }
                case "visual_feedback_observed", "feedback":
                    if let seq = event["seq"] as? Int { self.feedback.insert(seq) }
                case "stopped":
                    let count = self.receipts.count
                    let observed = self.feedback.intersection(self.receipts).count
                    let message = count == 0 ? "已停止，点击结果未知"
                        : "点击回执 \(count) 次，独立画面反馈 \(observed) 次，目标是否达成未知。"
                    // Keep only the receipt-driven renderer alive for its 500 ms pulse.
                    let linger = count > 0 && ["limit", "done"].contains(event["reason"] as? String ?? "")
                    if !linger { self.optical?.stop() }
                    Task { @MainActor in
                        if linger { try? await Task.sleep(for: .milliseconds(500)) }
                        guard self.epoch == token else { return }
                        self.end(message, "stopped")
                        self.show()
                    }
                default: break
                }
            }, confirm: { [weak self] _, _ in
                guard let self, self.epoch == token, self.approvals < limit, app.isActive,
                      self.receipts.count == self.approvals,
                      self.receipts.isSubset(of: self.feedback),
                      !speech || self.spokenFinal else { return false }
                self.approvals += 1
                return true
            })
        product = session
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        for (title, action) in [("人工接管", #selector(takeover)), ("取消", #selector(cancel))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        item?.menu = menu
        status("切换中")
        panel.orderOut(nil)
        NSApp.yieldActivation(to: app)
        app.activate(options: [])
        launch = Task { [weak self] in
            guard let self else { return }
            do {
                for _ in 0..<20 {
                    try await Task.sleep(for: .milliseconds(50))
                    if app.isActive { break }
                }
                guard self.epoch == token else { return }
                guard app.isActive, self.windows().first(where: { $0.pid == target.pid }) == target else {
                    self.end("请先将所选窗口置于应用最前方，再重新开始。", "inactive")
                    self.show()
                    return
                }
                self.status(speech ? "连接语音" : "识别中")
                try await session.start()
                guard self.epoch == token else { session.stop("stale"); return }
                guard speech else { return }
                let mic = RTVoice(port: 18766, language: "zh", update: { [weak self] words, final in
                    guard let self, self.epoch == token, !self.spokenFinal else { return }
                    self.spokenFinal = final
                    let line = (final ? "定稿 " : "临时 ") + words
                    self.transcript.stringValue = line
                    self.status(String(line.prefix(16)))
                    session.intent(words, final: final)
                }, failed: { [weak self] in
                    guard let self, self.epoch == token else { return }
                    self.end("语音识别失败，请检查本机服务和麦克风权限。", "asr_failed")
                    self.show()
                })
                self.voice = mic
                self.status("请说出目标")
                try await mic.start()
                if self.epoch != token { mic.stop() }
            } catch {
                guard self.epoch == token else { return }
                self.end("启动失败，请检查权限、窗口和服务。", "start_failed")
                self.show()
            }
        }
    }
}
