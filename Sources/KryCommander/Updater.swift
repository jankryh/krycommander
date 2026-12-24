import AppKit
import KryCommanderCore

/// Check for Updates: schedule, GitHub feed, dialog. The decisions are Core's (`UpdateCheck`, `UpdateSchedule`,
/// `UpdatePipeline`); this class only does network, timers and windows.
@MainActor final class Updater {
    private unowned let wc: MainWindowController
    private let launchedAt = Date()
    private var timer: Task<Void, Never>?
    private var busy = false

    init(_ wc: MainWindowController) { self.wc = wc }

    func start() {
        UpdateInstaller.removeStaleStaging()
        schedule()
    }

    /// (Re)arms the automatic check; called at launch and when the Settings toggle changes.
    func schedule() {
        timer?.cancel()
        let u = wc.workspace.updates
        guard let due = UpdateSchedule.nextCheck(enabled: u.autoCheck, launchedAt: launchedAt, lastCheck: u.lastCheck, now: Date()) else { return }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, due.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self else { return }
            await self.check(manual: false)
            self.schedule()
        }
    }

    private var current: AppVersion { AppVersion(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") ?? AppVersion("0")! }

    func check(manual: Bool) async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        wc.workspace.updates.lastCheck = Date(); wc.persist()
        let feed = UpdateCheck.feed(override: UserDefaults.standard.string(forKey: "updateFeedURL"))
        do {
            let release = try await fetchRelease(feed.url)
            switch UpdateCheck.decide(current: current, release: release, skipped: wc.workspace.updates.skippedVersion.flatMap(AppVersion.init),
                                      manual: manual, testFeed: feed.isTest) {
            case .upToDate: if manual { info(L("update.upToDate", current.description)) }
            case .skipped: break
            case .refused(let r): if manual { info(L("update.failed"), L(r.localizationKey)) } else { NSLog("update check refused: \(r)") }
            case .available(let offer): if let release { await prompt(offer, release) }
            }
        } catch {
            if manual { info(L("update.failed"), error.localizedDescription) } else { NSLog("update check failed: \(error)") }
        }
    }

    /// GET with a 15 s timeout and no credentials; reads at most `GitHubRelease.maxBytes` + 1 bytes.
    private func fetchRelease(_ url: URL) async throws -> GitHubRelease? {
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (bytes, resp) = try await URLSession(configuration: .ephemeral).bytes(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await b in bytes {
            data.append(b)
            if data.count > GitHubRelease.maxBytes { throw UpdateFeedError.tooLarge }
        }
        return try GitHubRelease.decode(data)
    }

    private func info(_ text: String, _ detail: String = "") {
        let a = NSAlert(); a.messageText = text; a.informativeText = detail
        a.runModal()
    }

    private func prompt(_ offer: UpdateOffer, _ release: GitHubRelease) async {
        let blocked = UpdateInstaller.preflight()
        let a = NSAlert()
        a.messageText = L("update.available", offer.version.description)
        var text = L("update.availableText", current.description)
        if let b = blocked { text += "\n" + L("update.installDisabled") + " " + L(b.localizationKey) }
        if UpdateInstaller.isHomebrewManaged { text += "\n" + L("update.brew") }
        a.informativeText = text
        let notes = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 160))
        notes.string = String(release.notes.prefix(4000)); notes.isEditable = false; notes.drawsBackground = false   // plain text only
        let scroll = NSScrollView(frame: notes.frame); scroll.documentView = notes; scroll.hasVerticalScroller = true
        a.accessoryView = scroll
        a.addButton(withTitle: L(blocked == nil ? "update.install" : "update.openPage"))
        a.addButton(withTitle: L("update.later"))
        a.addButton(withTitle: L("update.skip"))
        switch a.runModal() {
        case .alertFirstButtonReturn:
            if blocked == nil { await install(offer) } else { NSWorkspace.shared.open(release.pageURL) }
        case .alertThirdButtonReturn:
            wc.workspace.updates.skippedVersion = offer.version.description; wc.persist()
        default: break
        }
    }

    private func install(_ offer: UpdateOffer) async {
        let installer = UpdateInstaller(offer: offer)
        wc.window?.subtitle = L("update.installing")
        defer { wc.window?.subtitle = "" }
        switch await UpdatePipeline.run(installer, running: UpdateInstaller.running, releaseVersion: offer.version) {
        case .failure(let r): info(L("update.installFailed"), L(r.localizationKey))
        case .success(let staged):
            do { try installer.launchHelper(staged: staged) } catch {
                await installer.removeStaging(); info(L("update.installFailed"), L(UpdateRefusal.helper.localizationKey)); return
            }
            NSApp.terminate(nil)   // cancelled quit (e.g. unsaved editor): the helper gives up after 120 s and touches nothing
        }
    }
}
