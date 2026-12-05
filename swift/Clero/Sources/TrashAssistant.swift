import AppKit
import SwiftUI

@MainActor
final class TrashAssistantDelegate: NSObject, NSApplicationDelegate {
    static var isAssistantBundle: Bool {
        BackgroundAssistantService.isHelperProcess
    }

    private let watcher = TrashFolderWatcher()
    private let parentURL = Bundle.main.bundleURL.deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private var parentID: String?
    private var defaults: UserDefaults?
    private var preferences = OrganizerPreferences()
    private var preferenceData: Data?
    private var refreshTimer: Timer?
    private var statusItem: NSStatusItem?
    private var parentRunning = false
    private var watching = false
    private var exclusionSnapshot: Task<Set<FileIdentity>, Never>?
    private var pending: [RemovalTarget: AppRemovalReview.Input] = [:]
    private var inspection: Task<Void, Never>?
    private var offers: [TrashReviewOffer] = []
    private var panel: NSPanel?
    private var handoffFailed = false
    private var handingOff = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let id = Bundle(url: parentURL)?.bundleIdentifier else { return }
        parentID = id
        defaults = UserDefaults(suiteName: id)
        NSApp.setActivationPolicy(.accessory)

        // While Clero itself is closed, the assistant keeps the same menu bar mark Clero uses, never a text label.
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let mark = cleroMark.copy() as! NSImage
        mark.size = NSSize(width: 16, height: 16)
        item.button?.image = mark
        item.button?.toolTip = "Clero 后台助手"
        item.button?.setAccessibilityLabel("Clero 后台助手")
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.isVisible = false
        statusItem = item

        let workspaceNotifications = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceNotifications.addObserver(self, selector: #selector(parentApplicationChanged(_:)), name: name, object: nil)
        }
        refresh()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    func applicationWillTerminate(_ notification: Notification) {
        refreshTimer?.invalidate()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        watcher.stop()
        inspection?.cancel()
        exclusionSnapshot?.cancel()
    }

    @objc private func statusItemClicked() {
        guard let event = NSApp.currentEvent,
              event.type == .rightMouseUp || event.modifierFlags.contains(.control),
              let button = statusItem?.button else {
            openParent()
            return
        }
        let menu = NSMenu()
        menu.addItem(withTitle: "打开 Clero", action: #selector(openParent), keyEquivalent: "").target = self
        menu.addItem(.separator())
        let status = menu.addItem(withTitle: preferences.watchesTrash ? "正在检查废纸篓中的应用" : "废纸篓提醒已关闭",
                                  action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "退出后台助手", action: #selector(quitAssistant), keyEquivalent: "")
        quit.target = self
        quit.toolTip = "下次登录时会重新启动。要彻底关闭，请在 Clero 设置的“提醒与助手”中关闭后台助手。"
        // Attach the menu only for this click so the system places it like any other menu bar menu,
        // then detach it so a left click goes back to the item's own action.
        statusItem?.menu = menu
        button.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func quitAssistant() { NSApp.terminate(nil) }

    /// Any running copy of Clero counts here, wherever it was opened from, so a copy launched from a disk image
    /// or Downloads does not leave a second Clero item in the menu bar.
    private func isAnyCleroRunning() -> Bool {
        guard let parentID else { return false }
        return NSRunningApplication.runningApplications(withBundleIdentifier: parentID).contains { !$0.isTerminated }
    }

    @objc private func openParent() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.allowsRunningApplicationSubstitution = false
        NSWorkspace.shared.openApplication(at: parentURL, configuration: configuration)
    }

    @objc private nonisolated func parentApplicationChanged(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        let bundleID = app?.bundleIdentifier
        let bundleURL = app?.bundleURL
        Task { @MainActor [weak self] in
            guard let self, bundleID == self.parentID,
                  BackgroundAssistantService.matchesApplicationURL(bundleURL, expected: self.parentURL) else { return }
            self.refresh()
        }
    }

    private func isParentRunning() -> Bool {
        guard let parentID else { return false }
        return NSRunningApplication.runningApplications(withBundleIdentifier: parentID).contains {
            !$0.isTerminated && BackgroundAssistantService.matchesApplicationURL($0.bundleURL, expected: parentURL)
        }
    }

    private func refresh() {
        let running = isParentRunning()
        let parentClosed = parentRunning && !running
        parentRunning = running

        let data = defaults?.data(forKey: OrganizerPreferences.key)
        let previous = preferences
        if data != preferenceData {
            preferenceData = data
            preferences = data.flatMap { try? JSONDecoder().decode(OrganizerPreferences.self, from: $0) } ?? .init()
            if preferences.appearance != previous.appearance { preferences.appearance.apply() }
        }
        // Only stand in for Clero's own menu bar item, and only when the user asked for one.
        statusItem?.isVisible = preferences.showMenuBar && !isAnyCleroRunning()

        guard preferences.watchesTrash else {
            if watching {
                watching = false
                watcher.stop()
                updateAccessHint(unavailable: false)
                exclusionSnapshot?.cancel()
                exclusionSnapshot = nil
                discardWork()
                _ = TrashAssistantHandoff.takeForwardedReminders(for: parentURL)
            }
            return
        }

        let rules = preferences.exclusions(in: .applications)
        let exclusionsChanged = rules != previous.exclusions(in: .applications)
        if exclusionsChanged || parentClosed || !watching {
            updateExcludedIdentities(rules, preservingPrevious: !exclusionsChanged)
        }
        if running {
            panel?.orderOut(nil)
            forwardPendingReminders()
        } else if exclusionsChanged {
            let requests = offers.map(\.input)
            clearNotice()
            enqueue(requests)
        } else {
            pruneOffers()
        }
        if !watching {
            watching = true
            watcher.start(onChange: { [weak self] in self?.trashChanged($0) },
                          onAvailabilityChange: { [weak self] in self?.updateAccessHint(unavailable: $0) })
        }
        if !running {
            let deferred = TrashAssistantHandoff.takeDeferredReviews(for: parentURL) +
                TrashAssistantHandoff.takeForwardedReminders(for: parentURL)
            if !deferred.isEmpty {
                let current = watcher.collectNewItems(onAvailabilityChange: updateAccessHint(unavailable:))
                enqueue(current.map { .init(target: $0, original: nil) })
                enqueue(deferred)
            }
        }
        inspectPending()
        if parentClosed { renderNotice() }
    }

    private func forwardPendingReminders() {
        guard !handingOff, !pending.isEmpty || !offers.isEmpty else { return }
        var unresolved = pending
        for offer in offers where unresolved[offer.input.target]?.original == nil {
            unresolved[offer.input.target] = offer.input
        }
        let current = unresolved.values.filter { $0.target.isCurrent }
        do {
            try TrashAssistantHandoff.forwardReminders(current, to: parentURL)
            pending.removeAll()
            clearNotice()
        } catch {
            // Keep local ownership until the other process has a readable request.
        }
    }

    private func updateAccessHint(unavailable: Bool) {
        statusItem?.button?.toolTip = unavailable ? "后台助手无法读取部分废纸篓。请检查磁盘访问权限。" : nil
    }

    private func updateExcludedIdentities(_ rules: [OrganizerExclusion], preservingPrevious: Bool) {
        let previous = preservingPrevious ? exclusionSnapshot : nil
        if !preservingPrevious { exclusionSnapshot?.cancel() }
        exclusionSnapshot = rules.isEmpty ? nil : Task.detached(priority: .utility) {
            let known = await previous?.value ?? []
            return known.union(Self.excludedAppIdentities(rules))
        }
    }

    private nonisolated static func excludedAppIdentities(_ rules: [OrganizerExclusion]) -> Set<FileIdentity> {
        var found: Set<FileIdentity> = []
        for rule in rules {
            guard !Task.isCancelled else { break }
            let url = URL(fileURLWithPath: rule.path)
            let ancestors = sequence(first: url, next: {
                $0.path == "/" ? nil : $0.deletingLastPathComponent()
            })
            if let app = Array(ancestors).last(where: { $0.pathExtension.lowercased() == "app" }) {
                if let identity = FileIdentity(app), identity.isDirectory { found.insert(identity) }
                continue
            }
            guard rule.directory,
                  let children = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil,
                      options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in true }) else { continue }
            for case let child as URL in children {
                guard !Task.isCancelled else { return found }
                guard child.pathExtension.lowercased() == "app" else { continue }
                children.skipDescendants()
                if let identity = FileIdentity(child), identity.isDirectory { found.insert(identity) }
            }
        }
        return found
    }

    private func trashChanged(_ targets: [RemovalTarget]) {
        guard watching else { return }
        let running = isParentRunning()
        guard !parentRunning || !running else { return }
        pruneOffers()
        enqueue(targets.map { .init(target: $0, original: nil) })
        if running != parentRunning { refresh() }
        else { inspectPending() }
    }

    private func enqueue(_ inputs: [AppRemovalReview.Input]) {
        for input in inputs where pending[input.target]?.original == nil {
            let existing = offers.first { $0.input.target == input.target }
            if let existing, input.original == nil || existing.input.original != nil { continue }
            pending[input.target] = input
        }
    }

    private func inspectPending() {
        guard watching, !parentRunning, !isParentRunning(), inspection == nil, !pending.isEmpty else { return }
        let inputs = pending.values.sorted { $0.target.url.path < $1.target.url.path }
        pending.removeAll()
        let preferences = self.preferences
        let exclusionSnapshot = self.exclusionSnapshot
        inspection = Task { [weak self] in
            let worker = Task.detached(priority: .utility) {
                let excluded = await exclusionSnapshot?.value ?? []
                return Self.inspect(inputs, preferences: preferences, excluded: excluded)
            }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self else { return }
            self.refresh()
            self.inspection = nil
            defer { self.inspectPending() }
            guard !Task.isCancelled, self.watching else { return }
            guard preferences.exclusions(in: .applications) == self.preferences.exclusions(in: .applications) else {
                self.enqueue(inputs)
                return
            }
            let incomingLocations = Set(result.filter { $0.input.original != nil }.map(\.id))
            self.offers.removeAll { $0.input.original == nil && incomingLocations.contains($0.id) }
            var existing = Set(self.offers.map(\.id))
            let additions = result.filter { self.watcher.canInspect($0.input.target) &&
                $0.input.target.isCurrent && existing.insert($0.id).inserted }
            guard !additions.isEmpty else { return }
            self.offers.append(contentsOf: additions)
            if self.parentRunning { self.forwardPendingReminders() }
            else { self.renderNotice() }
        }
    }

    private nonisolated static func inspect(_ requests: [AppRemovalReview.Input], preferences: OrganizerPreferences,
                                            excluded: Set<FileIdentity>) -> [TrashReviewOffer] {
        guard !Task.isCancelled, let history = try? RemovalHistory.standard.load() else { return [] }
        let trashed = Dictionary(grouping: history.filter { !$0.restored }.compactMap(\.trashed), by: \.identity)
        let inputs = requests.filter { input in
            let target = input.target
            return !excluded.contains(target.identity) && target.isCurrent && preferences.mayRemove(target.url) &&
                input.original.map(preferences.mayRemove) != false && trashed[target.identity]?.contains {
                    $0.url.path == target.url.path && $0.parentIdentity == target.parentIdentity
                } != true
        }
        guard !inputs.isEmpty else { return [] }

        guard !Task.isCancelled else { return [] }
        let review = Scanner.shared.removalReview(for: inputs, origin: .trash, installed: [])
        return review.groups.compactMap { group in
            let items = group.items.filter { item in
                guard preferences.mayRemove(item.target.url) else { return false }
                if case .file(let target) = item.target { return target.isCurrent }
                return true
            }
            guard !items.isEmpty else { return nil }
            return TrashReviewOffer(input: group.input, name: group.app.name,
                                    bytes: items.reduce(0) { $0 + $1.size }, itemCount: items.count)
        }
    }

    private func discardWork() {
        pending.removeAll()
        inspection?.cancel()
        clearNotice()
    }

    private func clearNotice() {
        offers.removeAll()
        handoffFailed = false
        panel?.orderOut(nil)
    }

    private func pruneOffers() {
        let count = offers.count
        offers.removeAll { !watcher.canInspect($0.input.target) || !$0.input.target.isCurrent ||
            !preferences.mayRemove($0.input.target.url) || $0.input.original.map(preferences.mayRemove) == false }
        if offers.count != count { renderNotice() }
    }

    private func reviewOffers() {
        refresh()
        let inputs = offers.map(\.input).filter { $0.target.isCurrent }
        guard !handingOff, watching, !parentRunning, !isParentRunning(), !inputs.isEmpty else { return }
        handingOff = true
        handoffFailed = false
        renderNotice()
        Task { [weak self, parentURL] in
            do {
                try await TrashAssistantHandoff.open(inputs, in: parentURL)
                guard let self else { return }
                self.handingOff = false
                let handedOff = Set(inputs.map(\.target))
                self.offers.removeAll { handedOff.contains($0.input.target) }
                self.renderNotice()
            } catch {
                guard let self else { return }
                self.handingOff = false
                self.handoffFailed = true
                self.refresh()
                self.renderNotice()
            }
        }
    }

    private func renderNotice() {
        guard !offers.isEmpty else {
            clearNotice()
            return
        }
        guard !parentRunning, !isParentRunning() else {
            panel?.orderOut(nil)
            return
        }
        let size = NSSize(width: 370, height: 224)
        let notice = panel ?? NSPanel(contentRect: NSRect(origin: .zero, size: size),
                                     styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        if panel == nil {
            notice.title = "废纸篓提醒"
            notice.isFloatingPanel = true
            notice.level = .floating
            notice.becomesKeyOnlyIfNeeded = true
            notice.hidesOnDeactivate = false
            notice.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            panel = notice
        }
        notice.contentView = NSHostingView(rootView: TrashAssistantNotice(
            offers: offers, handoffFailed: handoffFailed, handingOff: handingOff,
            dismiss: { [weak self] in self?.clearNotice() }, review: { [weak self] in self?.reviewOffers() }
        ).frame(width: size.width, height: size.height).noFocusRing())
        guard !notice.isVisible else { return }
        let cursor = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(cursor) }) ?? NSScreen.main {
            let frame = screen.visibleFrame
            notice.setFrameTopLeftPoint(NSPoint(x: frame.maxX - notice.frame.width - 18, y: frame.maxY - 18))
        }
        notice.orderFrontRegardless()
    }
}

private struct TrashAssistantNotice: View {
    let offers: [TrashReviewOffer]
    let handoffFailed: Bool
    let handingOff: Bool
    let dismiss: () -> Void
    let review: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("\(offers.count) 个应用已移到废纸篓", systemImage: "trash").font(.headline)
            Text("这些应用仍有关联文件。").foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(offers) { offer in
                        HStack(spacing: 10) {
                            Text(offer.name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text("\(offer.itemCount) 项 · \(humanSize(offer.bytes))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.trailing, 4)
            }
            if handoffFailed {
                Text("Clero 未接收检查请求，请重试。").font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Spacer()
                Button("忽略", action: dismiss)
                Button("检查关联文件", action: review)
                    .buttonStyle(.borderedProminent)
                    .disabled(handingOff)
            }
        }
        .padding(16)
    }
}
