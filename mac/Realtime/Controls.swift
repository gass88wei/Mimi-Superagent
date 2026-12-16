import AppKit

@available(macOS 14, *)
@MainActor final class RTControls: NSObject, NSWindowDelegate {
    private static let shared = RTControls()
    static func present() {
        let c = shared
        if c.product != nil || c.launch != nil { c.end("已接管", "manual") }
        c.show()
    }

    private struct Target: Equatable {
        let pid: Int32
        let id: UInt32
        let title: String
        var displayID: CGDirectDisplayID? = nil
    }
    private let panel = NSWindow(contentRect: .zero, styleMask: [.titled, .closable],
                                 backing: .buffered, defer: false)
    private let picker = NSPopUpButton()
    private let key = NSSecureTextField()
    private let remember = NSButton(checkboxWithTitle: "钥匙串记住 2 小时", target: nil, action: nil)
    private let leaseInfo = NSTextField(wrappingLabelWithString: " ")
    private let profile = NSPopUpButton()
    private let settings = NSTextField(wrappingLabelWithString: " ")
    private let goal = NSTextField()
    private let continuous = NSButton(checkboxWithTitle: "连续操作（最多 10 次）", target: nil, action: nil)
    private let speechButton = NSButton(title: "语音开始", target: nil, action: nil)
    private var optical: RTOptical?
    private let consent = NSButton(checkboxWithTitle: "允许向模型上传所选窗口画面，并在该窗口最多操作 1 次", target: nil, action: nil)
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
    private var listening: Task<Void, Never>?

    private var sessionEnvironment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        let preset: (String, String, String)
        env["MIMI_RT_POLICY"] = "full"
        switch profile.indexOfSelectedItem {
        case 1: preset = ("full", "544", "jpeg")
        case 2: preset = ("full", "640", "png")
        case 3: preset = ("full", "0", "png")
        default: return env
        }
        (env["MIMI_RT_POLICY"], env["MIMI_RT_EDGE"], env["MIMI_RT_FORMAT"]) = preset
        return env
    }

    @objc private func profileChanged() {
        settings.stringValue = Self.settingsSummary(sessionEnvironment)
        changed()
    }

    private var knownExpiry: Date?

    private func updateExpiry(at now: Date = Date()) {
        guard remember.state == .on, let date = knownExpiry else { return }
        leaseInfo.stringValue = date <= now ? "密钥已过期，请重新输入。"
            : "密钥有效至 " + date.formatted(date: .numeric, time: .standard) + "，复用不续期。"
    }

    private func trackExpiry(_ date: Date) {
        knownExpiry = date
        updateExpiry()
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + max(0, date.timeIntervalSinceNow)) { [weak self] in
            self?.updateExpiry()
        }
    }

    @objc private func rememberChanged() {
        key.placeholderString = remember.state == .on ? "API 密钥（留空复用有效密钥）" : "API 密钥（仅本次使用）"
        leaseInfo.stringValue = remember.state == .on
            ? "开始时保存新密钥。复用不续期，过期后需重新输入。"
            : "本次不读写钥匙串。已有密钥可用「忘记」删除。"
        updateExpiry()
        changed()
    }

    @objc private func forget() {
        key.stringValue = ""
        changed()
        do {
            try RTKeyLease.shared.clear()
            knownExpiry = nil
            leaseInfo.stringValue = "已清除保存的密钥。"
        } catch {
            leaseInfo.stringValue = "清除失败，请检查钥匙串权限。"
        }
    }

    private func sessionKey() -> (String, RTSessionExpiry?)? {
        let entered = key.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entered.contains(where: { $0.isWhitespace }) else { return nil }
        guard remember.state == .on else { return entered.isEmpty ? nil : (entered, nil) }
        let lease = RTKeyLease.shared
        do {
            let value: String
            let date: Date
            if entered.isEmpty {
                guard let original = lease.expiresAt, let saved = try lease.load(),
                      lease.expiresAt == original, !saved.isEmpty,
                      !saved.contains(where: { $0.isWhitespace }) else {
                    knownExpiry = nil
                    leaseInfo.stringValue = "没有有效密钥或已过期，请重新输入。"
                    return nil
                }
                date = original
                value = saved
            } else {
                try lease.save(entered)
                guard let savedUntil = lease.expiresAt else { throw POSIXError(.EINVAL) }
                date = savedUntil
                value = entered
            }
            trackExpiry(date)
            return (value, RTSessionExpiry(date))
        } catch {
            leaseInfo.stringValue = "钥匙串访问失败。可取消勾选并输入一次性密钥。"
            return nil
        }
    }

    private static func settingsSummary(_ env: [String: String]) -> String {
        func value(_ name: String, _ choices: [String], _ fallback: String = "默认") -> String {
            guard let raw = env["MIMI_RT_" + name] else { return fallback }
            return choices.contains(raw) ? raw : "无效"
        }
        func number(_ name: String, _ range: ClosedRange<Int>) -> String {
            guard let raw = env["MIMI_RT_" + name] else { return "默认" }
            guard let n = Int(raw), range.contains(n) else { return "无效" }
            return String(n)
        }
        let edge = (env["MIMI_RT_EDGE"] ?? "0") == "0" ? "原尺寸" : number("EDGE", 320...1280)
        let policy = value("POLICY", ["full", "focus", "hybrid", "temporal", "adaptive"], "full")
        let format = value("FORMAT", ["png", "jpeg", "webp", "gif"], "png")
        return """
        本次配置 · FPS \(value("FPS", ["30", "60", "120", "adaptive"])) · 缓冲 \(value("BUFFER", ["copy", "pool"]))
        \(policy) · \(edge) · \(format) · 质量 \(number("QUALITY", 1...100)) · 预编码 \(value("PREENCODE", ["0", "1"], "1"))
        Responses · DeepSeek Flash High · 细节 \(value("DETAIL", ["auto", "low", "original"], "auto")) · 8192 tokens · 流式
        """
    }

    private override init() {
        super.init()
        panel.title = "Mimi · 实时视觉 V3"
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.delegate = self
        remember.state = .on
        remember.target = self
        remember.action = #selector(rememberChanged)
        rememberChanged()
        profile.addItems(withTitles: ["启动默认", "快速 JPEG 544", "均衡 PNG 640", "精细 PNG 原尺寸"])
        profile.target = self
        profile.action = #selector(profileChanged)
        profileChanged()
        goal.placeholderString = "输入操作目标，或直接选择语音开始"
        picker.target = self
        picker.action = #selector(modeChanged)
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
            "可在所选窗口或整块显示器跨应用移动指针、点击、拖动、滚动、输入文字或按键。\n中文语音由本机 18766 端口识别，定稿后才操作。连续模式持续监听改口，最多 30 秒。\n手动输入即接管，也可点菜单栏 Mimi。恢复需重新授权并开始新会话。")
        let options = NSStackView(views: [remember, button("忘记", #selector(forget)), profile])
        let stack = NSStackView(views: [row, key, options, leaseInfo, goal, note, settings, continuous, consent, actions, info, transcript])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18)
        for view in [row, key, leaseInfo, goal, note, settings, info, transcript] as [NSView] {
            view.widthAnchor.constraint(equalToConstant: 440).isActive = true
        }
        transcript.maximumNumberOfLines = 3
        let scroll = NSScrollView()
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = stack
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor).isActive = true
        stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor).isActive = true
        panel.contentView = scroll
    }

    private func fit(_ size: NSSize) {
        guard let scroll = panel.contentView as? NSScrollView, let document = scroll.documentView else { return }
        let ideal = document.fittingSize
        panel.setContentSize(NSSize(width: max(1, min(size.width, max(496, ideal.width + 20))),
                                    height: max(1, min(size.height - 48, ideal.height + 52))))
        scroll.layoutSubtreeIfNeeded()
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
        updateExpiry()
        fit(NSScreen.main?.visibleFrame.size ?? NSSize(width: 496, height: 720))
        panel.center()
        NSApp.unhide(nil)
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc private func modeChanged() {
        let multi = continuous.state == .on
        let index = picker.indexOfSelectedItem - 1
        let desktop = targets.indices.contains(index) && targets[index].displayID != nil
        let scope = desktop ? "整块显示器画面并跨应用操作" : "所选窗口画面并仅在窗口内操作"
        consent.title = "允许向 DeepSeek 上传" + scope + (multi ? "（30 秒内 10 次）" : "（最多 1 次）")
        changed()
    }

    @objc private func changed() { consent.state = .off }
    @objc private func refresh() {
        changed()
        targets = NSScreen.screens.compactMap { screen -> Target? in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 else { return nil }
            return Target(pid: 0, id: 0, title: "完整桌面 · " + screen.localizedName + " · " + String(id), displayID: id)
        } + windows()
        picker.removeAllItems()
        picker.addItems(withTitles: ["请选择显示器或可见窗口"] + targets.map(\.title))
        modeChanged()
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
        listening?.cancel()
        listening = nil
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
        updateExpiry()
        status(message)
    }

    private func begin(_ speech: Bool) {
        let multi = continuous.state == .on
        let limit = multi ? 10 : 1
        let index = picker.indexOfSelectedItem - 1
        let text = speech ? "" : goal.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard targets.indices.contains(index), consent.state == .on,
              speech || !text.isEmpty else {
            status("请选择显示器或窗口、指定目标，并勾选授权。")
            return
        }
        let target = targets[index]
        let app = target.displayID == nil ? NSRunningApplication(processIdentifier: target.pid) : nil
        guard target.displayID.map({ CGDisplayIsActive($0) != 0 }) ?? (windows().contains(target) && app != nil) else {
            refresh()
            status("窗口已变化，请重新选择。")
            return
        }
        guard let (secret, expiry) = sessionKey() else {
            status("请检查密钥或钥匙串状态。")
            return
        }
        let environment = sessionEnvironment
        end("正在切换窗口", "replaced")
        let token = epoch
        approvals = 0
        receipts.removeAll()
        feedback.removeAll()
        optical = RTOptical(pid: target.pid, windowID: target.id, displayID: target.displayID)
        spokenFinal = false
        transcript.stringValue = " "
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        for (title, action) in [("人工接管", #selector(takeover)), ("取消", #selector(cancel))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        item?.menu = menu
        status("切换中")
        panel.orderOut(nil)
        if let app {
            NSApp.yieldActivation(to: app)
            app.activate(options: [])
        } else {
            NSApp.deactivate()
        }
        launch = Task { [weak self] in
            guard let self else { return }
            do {
                for _ in 0..<20 {
                    try await Task.sleep(for: .milliseconds(50))
                    if app?.isActive ?? true { break }
                }
                guard self.epoch == token else { return }
                if let app, !app.isActive || self.windows().first(where: { $0.pid == target.pid }) != target {
                    self.end("请先将所选窗口置于应用最前方，再重新开始。", "inactive")
                    self.show()
                    return
                }
                if let expiry, expiry.remaining() <= 0 {
                    self.end("密钥已过期，请重新输入。", "lease_expired")
                    self.show()
                    return
                }
                let session = RTProduct(pid: target.pid, windowID: target.id, key: secret, goal: text,
                    limit: limit, seconds: multi ? 30 : 45, optical: false, expiry: expiry, environment: environment,
                    toolsEnabled: true, displayID: target.displayID, emit: { [weak self] event in
                        guard let self, self.epoch == token else { return }
                        let kind = event["kind"] as? String
                        if kind != "stopped" { self.optical?.ingest(event) }
                        switch kind {
                        case "receipt":
                            if event["ok"] as? Bool == true, let id = (event["action_id"] ?? event["seq"]) as? Int {
                                self.receipts.insert(id)
                            }
                        case "visual_feedback_observed", "feedback":
                            if let id = (event["action_id"] ?? event["seq"]) as? Int { self.feedback.insert(id) }
                        case "stopped":
                            self.listening?.cancel()
                            self.voice?.stop()
                            self.voice = nil
                            let count = self.receipts.count
                            let observed = self.feedback.intersection(self.receipts).count
                            let message = "L1 已投递 \(count) 次，L3 画面反馈 \(observed) 次，目标是否达成未知。"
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
                        guard let self, self.epoch == token, self.approvals < limit, app?.isActive ?? true,
                              !speech || self.spokenFinal else { return false }
                        self.approvals += 1
                        return true
                    })
                self.product = session
                self.status(speech ? "连接语音" : "识别中")
                try await session.start()
                guard self.epoch == token else { session.stop("stale"); return }
                guard speech else { return }
                let mic = RTVoice(port: 18766, language: "zh", update: { [weak self] words, final in
                    guard let self, self.epoch == token, !self.spokenFinal || multi else { return }
                    self.spokenFinal = final
                    let line = (final ? "定稿 " : "临时 ") + words
                    self.transcript.stringValue = line
                    self.status(String(line.prefix(16)))
                    session.intent(words, final: final)
                    guard final, multi, self.epoch == token else { return }
                    self.listening = Task { [weak self] in
                        guard let self, self.epoch == token, !Task.isCancelled else { return }
                        do { try await self.voice?.start() }
                        catch {
                            guard self.epoch == token, !Task.isCancelled else { return }
                            self.end("语音连接中断", "asr_failed")
                            self.show()
                        }
                    }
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

    #if MIMI_FRAME_TESTS
    static func smokeTest() {
        let c = RTControls()
        let scroll = c.panel.contentView as! NSScrollView
        let stack = scroll.documentView as! NSStackView
        func titles(_ view: NSView) -> [String] {
            var result = view.subviews.flatMap { titles($0) }
            if let button = view as? NSButton { result.append(button.title) }
            return result
        }
        let buttons = Set(titles(stack))
        precondition(buttons.isSuperset(of: ["刷新", "忘记", "开始", "语音开始", "取消", "钥匙串记住 2 小时"]))
        precondition(c.profile.itemTitles == ["启动默认", "快速 JPEG 544", "均衡 PNG 640", "精细 PNG 原尺寸"])
        let presets = [["full","544","jpeg"], ["full","640","png"], ["full","0","png"]]
        for (index, preset) in presets.enumerated() {
            c.consent.state = .on
            c.profile.selectItem(at: index + 1)
            c.profileChanged()
            let env = c.sessionEnvironment
            precondition(["POLICY","EDGE","FORMAT"].compactMap { env["MIMI_RT_" + $0] } == preset)
            precondition(c.consent.state == .off)
        }
        c.targets = [Target(pid: 0, id: 0, title: "Display", displayID: 1)]
        c.picker.addItems(withTitles: ["请选择", "Display"])
        c.picker.selectItem(at: 1)
        c.consent.state = .on
        c.modeChanged()
        precondition(c.consent.state == .off && c.consent.title.contains("跨应用") && c.settings.stringValue.contains("High"))
        c.picker.removeAllItems()
        c.targets = [Target(pid: 1, id: 1, title: "Fixture")]
        c.picker.addItems(withTitles: ["请选择可见窗口", "Fixture"])
        c.picker.selectItem(at: 1)
        c.goal.stringValue = "Fixture"
        c.begin(false)
        precondition(c.info.stringValue.contains("勾选授权") && c.launch == nil)
        c.consent.state = .on
        c.continuous.state = .on
        c.modeChanged()
        precondition(c.speechButton.isEnabled && c.consent.state == .off && c.consent.title.contains("10 次"))
        for size in [NSSize(width: 1024, height: 768), NSSize(width: 300, height: 200)] {
            c.fit(size)
            precondition(!c.panel.isVisible && c.panel.frame.width <= size.width && c.panel.frame.height <= size.height)
            precondition(stack.arrangedSubviews.allSatisfy { $0.frame.width > 0 && $0.frame.height > 0 })
        }
        precondition(scroll.hasHorizontalScroller && scroll.hasVerticalScroller)
        precondition(stack.frame.width > scroll.contentSize.width && stack.frame.height > scroll.contentSize.height)
        let now = Date()
        let date = now.addingTimeInterval(60)
        let expiry = RTSessionExpiry(date, now: now)
        precondition(expiry.remaining(at: date) == 0 && expiry.remaining(at: now) > 0)
        c.knownExpiry = date
        c.end("完成", "done")
        precondition(c.speechButton.isEnabled && c.leaseInfo.stringValue.contains("有效至"))
        c.updateExpiry(at: date)
        precondition(c.leaseInfo.stringValue.contains("已过期"))
    }
    #endif
}
