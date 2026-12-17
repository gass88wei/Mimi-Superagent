import AppKit
import QuartzCore

@available(macOS 14, *)
@MainActor final class RTControls: NSObject, NSWindowDelegate, NSTextFieldDelegate {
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
        var workspace: [UInt32:Int32] = [:]
    }
    private let panel = NSWindow(contentRect: .zero, styleMask: [.titled, .closable],
                                 backing: .buffered, defer: false)
    private let picker = NSPopUpButton()
    private let key = NSSecureTextField()
    private let remember = NSButton(checkboxWithTitle: "复用钥匙串", target: nil, action: nil)
    private let keep = NSButton(checkboxWithTitle: "保存至忘记", target: nil, action: nil)
    private let leaseInfo = NSTextField(wrappingLabelWithString: " ")
    private let profile = NSPopUpButton()
    private let reasoning = NSPopUpButton()
    private var effort: RTModel.Effort { RTModel.Effort.allCases[reasoning.indexOfSelectedItem] }
    private let settings = NSTextField(wrappingLabelWithString: " ")
    private let goal = NSTextField()
    private let duration = NSTextField()
    private let followButton = NSTextField()

    func controlTextDidChange(_ notification: Notification) {
        if let field = notification.object as? NSTextField, field === followButton { modeChanged() }
    }
    private let speechButton = NSButton(title: "语音开始", target: nil, action: nil)
    private var optical: RTOptical?
    private let consent = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let info = NSTextField(wrappingLabelWithString: "等待开始")
    private let transcript = NSTextField(wrappingLabelWithString: " ")
    private var targets = [Target]()
    private var item: NSStatusItem?
    private var product: RTProduct?
    private var voice: RTVoice?
    private var launch: Task<Void, Never>?
    private var epoch = 0
    private var audit = RTSessionAudit()
    @objc private func exportAudit() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "mimi-events.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try audit.data().write(to:url,options:.atomic) }
        catch { status("诊断导出失败") }
    }
    private var receiptCount = 0
    private var feedbackCount = 0
    private var spokenFinal = false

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
        settings.stringValue = Self.settingsSummary(sessionEnvironment, effort:effort)
        changed()
    }

    private var knownExpiry: Date?

    private func updateExpiry(at now: Date = Date()) {
        guard remember.state == .on, let date = knownExpiry else { return }
        leaseInfo.stringValue = date <= now ? "密钥已过期，请重新输入。"
            : "密钥有效至 " + date.formatted(date: .numeric, time: .standard) + "，复用不续期，到期停止操作。"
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
        keep.isEnabled = remember.state == .on
        leaseInfo.stringValue = remember.state == .on
            ? (keep.state == .on ? "新输入保存至忘记。留空沿用原期限，修改需点「应用于已有密钥」。" : "新输入只保存两小时。留空沿用原期限，修改需点「应用于已有密钥」。")
            : "本次不读写钥匙串。已有密钥可用「忘记」删除。"
        updateExpiry()
        changed()
    }

    @objc private func retainExisting() {
        changed()
        guard remember.state == .on, key.stringValue.isEmpty else {
            leaseInfo.stringValue = "请勾选复用钥匙串并留空输入框。"
            return
        }
        do {
            guard try RTKeyLease.shared.retainExisting(untilForgotten:keep.state == .on) else {
                leaseInfo.stringValue = "没有可保留的有效密钥。"
                return
            }
            knownExpiry = nil
            leaseInfo.stringValue = keep.state == .on ? "现有密钥已保存至忘记。" : "现有密钥按两小时策略保存，原有限时租约不续期。"
        } catch {
            leaseInfo.stringValue = "钥匙串访问失败，未更改保存方式。"
        }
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
        guard remember.state == .on else {
            key.stringValue = ""
            return entered.isEmpty ? nil : (entered, nil)
        }
        let lease = RTKeyLease.shared
        do {
            let entry: RTKeyLease.Entry
            if entered.isEmpty {
                guard let existing = try lease.current() else {
                    knownExpiry = nil
                    leaseInfo.stringValue = "未找到有效密钥。"
                    return nil
                }
                entry = existing
            } else {
                entry = try lease.save(entered, untilForgotten:keep.state == .on)
                key.stringValue = ""
            }
            if let date = entry.expiry {
                trackExpiry(date)
                return (entry.key, RTSessionExpiry(date))
            }
            knownExpiry = nil
            leaseInfo.stringValue = "已使用本机钥匙串，保存至忘记。"
            return (entry.key,nil)
        } catch {
            leaseInfo.stringValue = "钥匙串访问失败。可取消勾选并输入一次性密钥。"
            return nil
        }
    }

    private static func settingsSummary(_ env: [String: String], effort: RTModel.Effort) -> String {
        func value(_ name: String, _ choices: [String], _ fallback: String = "默认") -> String {
            guard let raw = env["MIMI_RT_" + name] else { return fallback }
            return choices.contains(raw) ? raw : "无效"
        }
        func number(_ name: String, _ range: ClosedRange<Int>) -> String {
            guard let raw = env["MIMI_RT_" + name] else { return "默认" }
            guard let n = Int(raw), range.contains(n) else { return "无效" }
            return String(n)
        }
        let edge = (env["MIMI_RT_EDGE"] ?? "0") == "0" ? "原尺寸" : number("EDGE", 1...Int.max)
        let fps = env["MIMI_RT_FPS"] == "adaptive" ? "adaptive" :
            (env["MIMI_RT_FPS"] == nil || env["MIMI_RT_FPS"] == "native" ? "系统" : number("FPS", 1...Int(Int32.max)))
        let policy = value("POLICY", ["full", "focus", "hybrid", "temporal", "adaptive"], "full")
        let format = value("FORMAT", ["png", "jpeg", "webp", "gif"], "png")
        return """
        本次配置 · FPS \(fps) · 缓冲 \(value("BUFFER", ["copy", "pool", "retain"]))
        \(policy) · \(edge) · \(format) · 质量 \(number("QUALITY", 1...100)) · 预编码 \(value("PREENCODE", ["0", "1"], "1"))
        Responses · DeepSeek Flash \(effort.rawValue.capitalized) · 细节 \(value("DETAIL", ["auto", "low", "original"], "auto")) · 流式
        """
    }

    private override init() {
        super.init()
        if let revision = Bundle.main.object(forInfoDictionaryKey:"MimiSourceRevision") as? String {
            panel.title = "Mimi Dev · 实时视觉 V3 · " + revision.prefix(7)
        } else {
            panel.title = "Mimi · 实时视觉 V3"
        }
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.delegate = self
        keep.state = .on
        keep.target = self
        keep.action = #selector(rememberChanged)
        remember.state = .on
        remember.target = self
        remember.action = #selector(rememberChanged)
        rememberChanged()
        profile.addItems(withTitles: ["启动默认", "快速 JPEG 544", "均衡 PNG 640", "精细 PNG 原尺寸"])
        reasoning.addItems(withTitles:["High · 高推理", "Low · 低推理", "None · 关闭推理"])
        reasoning.selectItem(at:RTModel.Effort.allCases.firstIndex(of:.none)!)
        reasoning.target = self
        reasoning.action = #selector(profileChanged)
        profile.target = self
        profile.action = #selector(profileChanged)
        profileChanged()
        followButton.placeholderString = "仅单窗口 · 持续点击的按钮全名（可选，每次出现点一次）"
        followButton.delegate = self
        duration.placeholderString = "可选执行时长（秒，从会话启动起，留空不限）"
        goal.placeholderString = "输入操作目标，或直接选择语音开始"
        picker.target = self
        picker.action = #selector(modeChanged)
        func button(_ title: String, _ action: Selector) -> NSButton {
            NSButton(title: title, target: self, action: action)
        }
        let row = NSStackView(views: [picker, button("工作空间…", #selector(selectWorkspace)), button("刷新", #selector(refresh))])
        picker.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        speechButton.target = self
        speechButton.action = #selector(startVoice)
        modeChanged()
        let actions = NSStackView(views: [button("开始", #selector(startText)),
            speechButton, button("取消", #selector(cancel)), button("导出诊断", #selector(exportAudit))])
        let note = NSTextField(wrappingLabelWithString:
            "可在所选窗口或整块显示器跨应用移动指针、点击、拖动、滚动、输入文字或按键。\n中文语音由本机 18766 端口识别，定稿后才操作，持续监听改口。\n操作不设次数或时长上限，直到完成、接管、授权失效或出错。\n工作空间模式允许在其他应用操作。菜单栏点人工接管或按 Esc 停止。其他模式手动输入即接管。恢复需重新授权并开始新会话。")
        let options = NSStackView(views: [remember, keep, button("应用于已有密钥", #selector(retainExisting)), button("忘记", #selector(forget))])
        let mode = NSStackView(views:[profile, NSTextField(labelWithString:"推理强度"), reasoning])
        let stack = NSStackView(views: [row, key, options, leaseInfo, goal, duration, followButton, mode, note, settings, consent, actions, info, transcript])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18)
        for view in [row, key, leaseInfo, goal, duration, followButton, note, settings, info, transcript] as [NSView] {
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

    @objc private func selectWorkspace() {
        let choices = windows()
        let alert = NSAlert()
        alert.messageText = "选择同一显示器上的任务窗口"
        alert.informativeText = "只采集勾选的窗口。后台输入取决于应用支持。请勿同时编辑任务窗口。"
        alert.addButton(withTitle:"使用所选窗口")
        alert.addButton(withTitle:"取消")
        let scroll = NSScrollView(frame:NSRect(x:0,y:0,width:420,height:240))
        scroll.hasVerticalScroller = true
        let document = NSView(frame:NSRect(x:0,y:0,width:394,height:max(240, CGFloat(choices.count)*26)))
        let checks = choices.enumerated().map { i, choice in
            let box = NSButton(checkboxWithTitle:choice.title, target:nil, action:nil)
            box.frame = NSRect(x:0,y:document.frame.height-CGFloat(i+1)*26,width:390,height:25)
            box.toolTip = choice.title
            document.addSubview(box)
            return box
        }
        scroll.documentView = document
        document.scroll(NSPoint(x:0,y:document.frame.height))
        alert.accessoryView = scroll
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let chosen = choices.indices.filter { checks[$0].state == .on }.map { choices[$0] }
        let ids = Dictionary(uniqueKeysWithValues: chosen.map { ($0.id,$0.pid) })
        guard !ids.isEmpty,
              let rows = CGWindowListCopyWindowInfo(.optionOnScreenOnly,kCGNullWindowID) as? [[String:Any]]
        else { status("请选择任务窗口"); return }
        let frames = rows.compactMap { row -> CGRect? in
            guard let id = row[kCGWindowNumber as String] as? UInt32, let pid = ids[id],
                  row[kCGWindowOwnerPID as String] as? Int32 == pid,
                  let data = row[kCGWindowBounds as String] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation:data)
        }
        guard frames.count == ids.count, let display = NSScreen.screens.compactMap({
            $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32
        }).first(where: { id in frames.allSatisfy { CGDisplayBounds(id).contains($0) } })
        else { status("请将任务窗口完整放在同一显示器上"); return }
        let title = "工作空间 · " + String(ids.count) + " 个窗口 · " + chosen.map(\.title).joined(separator:" / ")
        targets.append(Target(pid:0,id:0,title:title,displayID:display,workspace:ids))
        picker.menu?.addItem(NSMenuItem(title:title,action:nil,keyEquivalent:""))
        picker.selectItem(at:targets.count)
        modeChanged()
    }

    @objc private func modeChanged() {
        let index = picker.indexOfSelectedItem - 1
        let desktop = targets.indices.contains(index) && targets[index].displayID != nil
        let scope = desktop && !targets[index].workspace.isEmpty ? "工作空间所选窗口画面并定向操作" : desktop ? "整块显示器画面并跨应用操作" : "所选窗口画面并仅在窗口内操作"
        followButton.isEnabled = !desktop
        if desktop { followButton.stringValue = "" }
        let follow = !followButton.stringValue.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        consent.title = follow ? "允许上传窗口画面，按目标持续点击指定按钮，直至停止" :
            "允许向 DeepSeek 上传" + scope + "，持续至任务结束"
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
        voice?.stop()
        voice = nil
        let old = product
        product = nil
        old?.stop(reason)
        optical?.stop()
        optical = nil
        modeChanged()
        key.stringValue = ""
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
        updateExpiry()
        status(message)
    }

    private func begin(_ speech: Bool) {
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
        let raw = duration.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        let seconds = Double(raw)
        guard raw.isEmpty || seconds.map({ $0.isFinite && $0 > 0 }) == true else {
            status("执行时长必须为正数")
            return
        }
        guard let (secret, expiry) = sessionKey() else {
            status("请检查密钥或钥匙串状态。")
            return
        }
        let environment = sessionEnvironment
        let selectedEffort = effort
        let label=followButton.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        let adapter = label.isEmpty || target.displayID != nil ? nil :
            RTNamedButton(pid:target.pid,title:label).adapter
        end("正在切换窗口", "replaced")
        let token = epoch
        receiptCount = 0
        feedbackCount = 0
        let audit = RTSessionAudit()
        self.audit = audit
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
                let cutoff = seconds.map { CACurrentMediaTime() + $0 }
                let session = RTProduct(pid: target.pid, windowID: target.id, key: secret, goal: text,
                    optical: false, expiry: expiry, environment: environment,
                    toolsEnabled: true, displayID: target.displayID, workspace: target.workspace, effort: selectedEffort, adapter:adapter, deadline:{ cutoff }, emit: { [weak self] event in
                        audit.record(event)
                        guard let self, self.epoch == token else { return }
                        let kind = event["kind"] as? String
                        if kind != "stopped" { self.optical?.ingest(event) }
                        switch kind {
                        case "waiting_for_frame":
                            self.status("等待画面变化或新指令")
                        case "semantic_registered":
                            self.status("持续追踪中")
                        case "request_started":
                            self.status("识别中")
                        case "receipt":
                            if event["ok"] as? Bool == true { self.receiptCount += 1 }
                        case "feedback":
                            // V3 emits this once per action, only after a successful L1.
                            self.feedbackCount += 1
                        case "stopped":
                            self.voice?.stop()
                            self.voice = nil
                            let reason = event["reason"] as? String ?? "unknown"
                            let label: String
                            switch reason {
                            case "done": label = event["completion_source"] as? String == "model" ? "模型报告任务完成" : "已满足任务完成条件"
                            case "stop": label = "已停止"
                            case "manual","takeover": label = "已人工接管"
                            case "lease_expired": label = "密钥授权已过期"
                            case "target_lost","target_exited": label = "操作目标已失效"
                            default: label = "操作中断（\(reason)）"
                            }
                            let message = "\(label)。已投递 \(self.receiptCount) 次，画面反馈 \(self.feedbackCount) 次，语义请求启动 \(audit.starts) 次。"
                            let linger = self.receiptCount > 0 && reason == "done"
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
                        guard let self, self.epoch == token, app?.isActive ?? true else { return false }
                        return !speech || self.spokenFinal
                    })
                self.product = session
                if let cutoff {
                    DispatchQueue.main.asyncAfter(deadline:.now() + max(0,cutoff-CACurrentMediaTime())) { [weak session] in
                        session?.stop("deadline")
                    }
                }
                self.status(speech ? "连接语音" : "识别中")
                try await session.start()
                guard self.epoch == token else { session.stop("stale"); return }
                guard speech else { return }
                let mic = RTVoice(port: 18766, language: "zh", update: { [weak self] words, final in
                    guard let self, self.epoch == token, words.contains(where: { !$0.isWhitespace }) else { return }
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
        precondition(buttons.isSuperset(of: ["工作空间…", "刷新", "忘记", "开始", "语音开始", "取消", "复用钥匙串", "保存至忘记", "应用于已有密钥"]))
        precondition(c.profile.itemTitles == ["启动默认", "快速 JPEG 544", "均衡 PNG 640", "精细 PNG 原尺寸"])
        precondition(c.effort == .none)
        for (index, choice) in RTModel.Effort.allCases.enumerated() {
            c.reasoning.selectItem(at:index)
            c.consent.state = .on
            c.profileChanged()
            precondition(c.effort == choice && c.consent.state == .off)
            precondition(c.settings.stringValue.contains(choice.rawValue.capitalized))
        }
        c.reasoning.selectItem(at:0)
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
        c.targets[0].workspace = [10:101,20:102]
        c.consent.state = .on
        c.modeChanged()
        precondition(c.consent.state == .off && c.consent.title.contains("工作空间所选窗口"))
        precondition(!c.consent.title.contains("整块显示器"))
        c.picker.removeAllItems()
        c.targets = [Target(pid: 1, id: 1, title: "Fixture")]
        c.picker.addItems(withTitles: ["请选择可见窗口", "Fixture"])
        c.picker.selectItem(at: 1)
        c.goal.stringValue = "Fixture"
        c.begin(false)
        precondition(c.info.stringValue.contains("勾选授权") && c.launch == nil)
        c.consent.state = .on
        c.modeChanged()
        precondition(c.speechButton.isEnabled && c.consent.state == .off && c.consent.title.contains("持续至任务结束"))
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
