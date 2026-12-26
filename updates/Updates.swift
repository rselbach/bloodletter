import AppKit

@objc(BloodletterUpdates)
final class Updates: NSObject, BLUpdates {
    private enum Status {
        case idle, checking, current, downloading(Int), ready, manual, incompatible, failed
    }
    private let buttons = NSHashTable<NSButton>.weakObjects()
    private let popover = NSPopover()
    private let app = Bundle.main.bundleURL
    private let production = Bundle.main.infoDictionary?["BLRelease"] as? Bool == true
    private let build = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
    private var restart: (() -> Void)?
    private var release: Release?
    private var staged: StagedUpdate?
    private var deferred = false
    private var manualCheck = false
    private let accent = NSColor(srgbRed: 1, green: 0.63, blue: 0.55, alpha: 1)
    private var status = Status.idle { didSet { refresh() } }
    private var badge: String {
        switch status {
        case .idle: return ""
        case .checking: return manualCheck ? "Checking…" : ""
        case .current: return manualCheck ? "Up to date" : ""
        case .downloading(let percent): return "Downloading \(percent)%"
        case .ready: return deferred ? "Installs on quit" : "Update ready"
        case .manual: return "Update available"
        case .incompatible: return "Newer macOS needed"
        case .failed: return "Update failed"
        }
    }

    func start(_ restart: @escaping () -> Void) {
        self.restart = restart
        guard production else { return }
        let timer = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in self?.begin(manual: false) }
        timer.fireDate = Date().addingTimeInterval(10)
        RunLoop.main.add(timer, forMode: .common)
    }

    func button() -> NSButton {
        let image = NSImage(systemSymbolName: "arrow.up.circle", accessibilityDescription: nil)!
        let button = NSButton(title: "", image: image, target: self, action: #selector(toggle(_:)))
        button.isBordered = false
        button.font = .systemFont(ofSize: 12, weight: .semibold)
        button.contentTintColor = accent
        button.imagePosition = .imageLeading
        button.imageScaling = .scaleProportionallyDown
        button.alignment = .left
        buttons.add(button)
        update(button)
        return button
    }

    private func update(_ button: NSButton) {
        button.isHidden = badge.isEmpty
        button.title = badge
        button.toolTip = "Blood Letter updates"
        button.frame = NSRect(x: 84, y: 4, width: ceil(button.intrinsicContentSize.width), height: 23)
    }

    private func refresh() {
        for button in buttons.allObjects { update(button) }
        if popover.isShown {
            if badge.isEmpty { popover.close() }
            else { showContent() }
        }
    }

    func check(_ sender: Any) { begin(manual: true) }

    private func begin(manual: Bool) {
        if manual { manualCheck = true }
        switch status {
        case .checking, .downloading, .ready:
            refresh()
            if manual, !popover.isShown,
               let button = buttons.allObjects.first(where: { $0.window?.isMainWindow == true }) {
                toggle(button)
            }
            return
        default: break
        }
        manualCheck = manual
        release = nil
        status = .checking
        Task { @MainActor [self] in
            do {
                let feed = try await Transfer(limit: Feed.limit).fetch(Feed.url)
                let release = try Feed.open(feed)
                let os = ProcessInfo.processInfo.operatingSystemVersion
                let version = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
                let writable = production && StagedUpdate.writable(app)
                guard let item = try release.candidate(build: build, os: version, writable: writable)
                else { status = .current; return }
                self.release = release
                guard item.kind == "app-zip" else { status = .manual; return }
                status = .downloading(0)
                let transfer = Transfer(limit: item.size) { [weak self] percent in
                    DispatchQueue.main.async {
                        guard let self, case .downloading = self.status else { return }
                        self.status = .downloading(percent)
                    }
                }
                let archive = try await transfer.fetch(item.url)
                let installed = app
                staged = try await Task.detached {
                    try StagedUpdate(app: installed, release: release, archive: archive)
                }.value
                status = .ready
            } catch UpdateError.incompatible {
                status = .incompatible
            } catch {
                status = manualCheck || release != nil ? .failed : .idle
            }
        }
    }

    @objc private func toggle(_ sender: NSButton) {
        if popover.isShown { popover.close(); return }
        popover.behavior = .transient
        popover.appearance = sender.effectiveAppearance
        showContent()
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
    }

    private func showContent() {
        let row = NSStackView()
        row.spacing = 8
        let title = NSTextField(labelWithString: badge)
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        let message = NSTextField(wrappingLabelWithString: "")
        message.font = .systemFont(ofSize: 12)
        message.textColor = .secondaryLabelColor
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 44).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 44).isActive = true
        let labels = NSStackView(views: [title, message])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 4
        let header = NSStackView(views: [icon, labels])
        let body = NSStackView(views: [header])
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 5
        body.translatesAutoresizingMaskIntoConstraints = false
        func action(_ label: String, _ selector: Selector, primary: Bool = false) {
            let button = NSButton(title: label, target: self, action: selector)
            button.isBordered = false
            button.font = .systemFont(ofSize: 12, weight: .semibold)
            button.wantsLayer = true
            button.layer?.cornerRadius = 7
            button.layer?.backgroundColor = (primary ? accent : NSColor.white.withAlphaComponent(0.1)).cgColor
            button.contentTintColor = primary ? NSColor(srgbRed: 0.19, green: 0.1, blue: 0.07, alpha: 1) : .labelColor
            button.heightAnchor.constraint(equalToConstant: 28).isActive = true
            button.widthAnchor.constraint(equalToConstant: button.intrinsicContentSize.width + 22).isActive = true
            row.addArrangedSubview(button)
        }
        switch status {
        case .ready, .manual:
            guard let release else { return }
            let ready = staged != nil
            title.stringValue = "Blood Letter \(release.version) is " + (ready ? "ready" : "available")
            if ready {
                let dirty = NSApp.windows.contains { $0.isDocumentEdited }
                message.stringValue = dirty ? "Review unsaved changes before restarting." :
                    (deferred ? "The update will install when you quit." : "Restart now or keep working until you quit.")
                action(deferred ? "Close" : "Install on Quit", #selector(later))
                action(dirty ? "Review & Restart…" : "Restart & Update", #selector(relaunch), primary: true)
            } else {
                message.stringValue = "This copy can’t update in place."
                action("Later", #selector(close))
                action("Download DMG…", #selector(download), primary: true)
            }
            let notes = NSButton(title: "What’s new ↗", target: self, action: #selector(openNotes))
            notes.isBordered = false
            notes.contentTintColor = accent
            labels.addArrangedSubview(notes)
        case .failed:
            message.stringValue = "Blood Letter couldn’t complete the update. Your copy is unchanged."
            action("Try Again", #selector(check(_:)), primary: true)
        case .downloading(let percent):
            message.stringValue = "Blood Letter \(release?.version ?? "")"
            let progress = NSProgressIndicator()
            progress.isIndeterminate = false
            progress.doubleValue = Double(percent)
            progress.widthAnchor.constraint(equalToConstant: 246).isActive = true
            body.addArrangedSubview(progress)
        case .incompatible:
            message.stringValue = "This update requires a newer version of macOS."
        case .current:
            message.stringValue = "You have the latest version of Blood Letter."
            action("Done", #selector(done))
        case .checking, .idle:
            message.stringValue = "Looking for a new version of Blood Letter."
        }
        if !row.arrangedSubviews.isEmpty {
            body.setCustomSpacing(12, after: body.arrangedSubviews.last!)
            body.addArrangedSubview(row)
        }
        let controller = NSViewController()
        let view = NSView()
        controller.view = view
        view.addSubview(body)
        NSLayoutConstraint.activate([
            body.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            body.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            body.topAnchor.constraint(equalTo: view.topAnchor, constant: 16),
            body.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16),
            body.widthAnchor.constraint(greaterThanOrEqualToConstant: 275),
            message.widthAnchor.constraint(lessThanOrEqualToConstant: 245)
        ])
        view.setFrameSize(view.fittingSize)
        popover.contentViewController = controller
        popover.contentSize = view.frame.size
    }

    @objc private func openNotes() { if let release { NSWorkspace.shared.open(release.notes_url) } }
    @objc private func download() {
        if let release { NSWorkspace.shared.open(Release.download(release.version, "dmg")) }
        close()
    }
    @objc private func close() { popover.close() }
    @objc private func done() { close(); status = .idle }
    @objc private func later() { close(); deferred = true; refresh() }
    @objc private func relaunch() { close(); restart?() }

    // Called only after Blood approves closing every document.
    func install(_ reopen: [String]?) -> Bool {
        guard let staged else { return reopen == nil }
        do {
            try staged.install(currentBuild: build, reopen: reopen)
            self.staged = nil
            return true
        } catch {
            self.staged = nil
            deferred = false
            status = .failed
            return reopen == nil
        }
    }
}
