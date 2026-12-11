import AppKit
import CloudKit
import PuggleDocsKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MenuBuilder.makeMainMenu()
        UserDefaults.standard.register(defaults: ["NSFullScreenMenuItemEverywhere": false])
        CollaborationController.shared = CollaborationController(service: makeCollaborationService())
        // The splash screen and the update check, before any document opens.
        let updates = UpdateController.shared
        updates.onHandoff = { LaunchHandoff($0)?.perform() }
        updates.handoffsForOpenDocuments = { LaunchHandoff.forOpenSharedCopies() }
        updates.start()
    }

    // MARK: Opening documents, once the app has opened (see UpdateController)

    func application(_ application: NSApplication, open urls: [URL]) {
        UpdateController.shared.whenLaunched(opening: urls)
    }

    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        UpdateController.shared.whenLaunchedOpenUntitled()
        return true
    }

    /// Never while macOS's installer is changing the app.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        UpdateController.shared.isInstalling ? .terminateCancel : .terminateNow
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // AppKit opens no untitled document while the splash screen is up, so the update controller does, when this
        // launch is one that would have.
        UpdateController.shared.launchIsDefault = notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? false
        CollaborationController.shared.start()
        #if DEBUG
        DebugLaunchOptions.runIfRequested()
        SelfTest.runIfRequested()
        #endif
    }

    /// iCloud, where documents are shared; in debug runs that ask for it, a stand-in for it.
    private func makeCollaborationService() -> CollaborationService {
        #if DEBUG
        if StandInCloud.isRequested { return StandInCollaboration(me: StandInCloud.me, cloud: .shared) }
        #endif
        if CloudKitCollaboration.isEntitled { return CloudKitCollaboration() }
        return UnavailableCollaboration(reason: "Sharing goes through iCloud, which this copy of PuggleDocs isn’t signed to use.")
    }

    // MARK: Shared documents

    /// Joins a document someone shared, from the link they sent, and opens it.
    func application(_ application: NSApplication, userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) {
        UpdateController.shared.whenLaunched(handoff: metadata.share.url.map { LaunchHandoff.invitation($0).encoded }) {
            CollaborationController.shared.accept(metadata)
        }
    }

    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        CollaborationController.shared.receivedPush(userInfo)
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { true }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    @objc func showAboutWindow(_ sender: Any?) { AboutWindowController.show() }

    /// PuggleDocs ▸ Check for Updates…: what it finds shows on the window in front.
    @objc func checkForUpdates(_ sender: Any?) {
        // The document's window, not a panel or popover that has the keyboard just now.
        UpdateController.shared.checkForUpdates(in: NSApp.mainWindow ?? NSApp.keyWindow)
    }

    @objc func showSettings(_ sender: Any?) { SettingsWindowController.show() }
}

/// Something PuggleDocs was asked to open as it started, kept for the new version when it restarts to finish updating
/// first (documents with files are opened in the new version directly).
enum LaunchHandoff: Codable {
    /// An invitation link to a document someone shared.
    case invitation(URL)
    /// A document someone shares, open here or named by a notification.
    case shared(id: UUID, ownerID: String, title: String)

    var encoded: String { (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "" }

    init?(_ encoded: String) {
        guard let handoff = try? JSONDecoder().decode(LaunchHandoff.self, from: Data(encoded.utf8)) else { return nil }
        self = handoff
    }

    func perform() {
        guard let controller = CollaborationController.shared else { return }
        switch self {
        case let .invitation(url):
            controller.openInvitationLink(url) { error in
                guard let error else { return }
                let alert = NSAlert()
                alert.messageText = "The shared document couldn’t be opened."
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        case let .shared(id, ownerID, title):
            let entry = controller.sharedWithMe.first { $0.id == id } ?? SharedDocumentEntry(id: id, title: title, ownerName: "", ownerID: ownerID)
            controller.openShared(entry)
        }
    }

    /// The open documents someone else shares, which have no file of their own here.
    static func forOpenSharedCopies() -> [String] {
        NSDocumentController.shared.documents.compactMap { ($0 as? PuggleDocument)?.sharedCopy }.map {
            LaunchHandoff.shared(id: $0.id, ownerID: $0.ownerID, title: $0.title).encoded
        }
    }
}

#if DEBUG
/// `-PDComments sample|active|draft|history` adds example comment threads to the sample document.
@MainActor
func addSampleComments(_ controller: DocumentWindowController, mode: String) {
    let editor = controller.editor
    let string = editor.textStorage.string as NSString
    let now = Date()
    let samples: [(String, CommentThread)] = [
        ("familiar layout", CommentThread(author: "Ana Lopez", date: now.addingTimeInterval(-3_600), text: "Should we name the layout we mean here?",
                                          replies: [CommentReply(author: "Ben Carter", date: now.addingTimeInterval(-1_800), text: "Yes, let's say “like an online word processor”.")])),
        ("Look and feel familiar", CommentThread(author: "Ben Carter", date: now.addingTimeInterval(-90_000), text: "Love this goal.")),
        ("File formats", CommentThread(author: "Chen Wu", date: now.addingTimeInterval(-400_000), text: "Does this include EPUB and Markdown?")),
        ("Ship phase one", CommentThread(author: "Ana Lopez", date: now.addingTimeInterval(-500_000), text: "Done!", resolved: true)),
    ]
    var threads: [CommentThread] = []
    for (phrase, thread) in samples {
        let range = string.range(of: phrase)
        guard range.location != NSNotFound else { continue }
        CommentAnchors.add(thread.id, to: editor.textStorage, range: range)
        threads.append(thread)
    }
    editor.document?.comments = threads
    editor.comments.reload()
    switch mode {
    case "active":
        editor.comments.activate(threads.first?.id)
    case "draft":
        let range = string.range(of: "Milestones")
        editor.focus()
        editor.activeTextView.setSelectedRange(range)
        editor.comments.startDraft()
        editor.comments.model.draft?.text = "Can we add dates to these?"
    case "selection":
        editor.focus()
        editor.activeTextView.setSelectedRange(string.range(of: "lightweight word processor"))
    case "history":
        editor.comments.model.showsHistory = true
    case "suggestions":
        // A few edits made in Suggesting mode, with the first suggestion's card open.
        editor.focus()
        controller.pdSetMode(MenuBuilder.item("", nil, tag: EditingMode.allCases.firstIndex(of: .suggesting)!))
        let view = editor.activeTextView
        func find(_ phrase: String) -> NSRange { (editor.textStorage.string as NSString).range(of: phrase) }
        view.setSelectedRange(NSRange(location: find("word processor").location, length: 0))
        view.insertText("fast ", replacementRange: view.selectedRange())
        view.setSelectedRange(find(" and plain text too"))
        view.deleteBackward(nil)
        view.setSelectedRange(find("Ship"))
        view.insertText("Release", replacementRange: view.selectedRange())
        view.setSelectedRange(NSRange(location: find("fast").location + 1, length: 0))
    default:
        break
    }
}

/// Launch arguments used during development to verify rendering without manual interaction:
/// `-PDSampleDocument YES` fills new documents with sample content,
/// `-PDSnapshot <file name>` writes a PNG of the first window, with its sheet or popover, to the app's temporary folder
/// and quits (`-PDSnapshotPrint YES` prints it too, in base64, for when that folder can't be read from outside).
/// `-PDAppearance dark` (or `light`) runs the app as on a Mac set that way, and `-PDFrostedGlass YES` with the glass of
/// macOS 14 and 15.
enum DebugLaunchOptions {
    static var wantsSample: Bool { UserDefaults.standard.bool(forKey: "PDSampleDocument") }

    static func runIfRequested() {
        if let appearance = UserDefaults.standard.string(forKey: "PDAppearance") {
            NSApp.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
        }
        guard let name = UserDefaults.standard.string(forKey: "PDSnapshot") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            if UserDefaults.standard.bool(forKey: "PDOpenEditable"),
               let viewer = NSApp.windows.compactMap({ $0.windowController as? PDFWindowController }).first {
                viewer.openAsEditableDocument()
            }
            guard let controller = NSApp.windows.compactMap({ $0.windowController as? DocumentWindowController }).first else { return }
            // The picture shows the window as it looks in front.
            NSApp.activate()
            controller.window?.makeKeyAndOrderFront(nil)
            let width = UserDefaults.standard.double(forKey: "PDWindowWidth")
            if width > 0, let window = controller.window {
                window.setContentSize(NSSize(width: width, height: window.contentLayoutRect.height))
            }
            let zoom = UserDefaults.standard.double(forKey: "PDZoom")
            if zoom > 0 { controller.editor.setZoom(zoom) }
            if let color = UserDefaults.standard.string(forKey: "PDPageColor"), let document = controller.puggleDocument {
                document.pageSetup.pageColorHex = color
            }
            if UserDefaults.standard.bool(forKey: "PDHeaderFooter") {
                let editor = controller.editor
                let style = DocumentDefaults.paragraphStyle()
                var attributes = DocumentDefaults.typingAttributes
                attributes[.foregroundColor] = NSColor(hex: "666666")
                attributes[.paragraphStyle] = style
                editor.headerStorage.setAttributedString(NSAttributedString(string: "Project Puggle · Quarterly plan", attributes: attributes))
                editor.insertPageNumber(.footerCenter)
                editor.focus()
            }
            if UserDefaults.standard.bool(forKey: "PDInsertTestTable") {
                let editor = controller.editor
                let location = (editor.textStorage.string as NSString).range(of: "Milestones").location
                editor.activeTextView.setSelectedRange(NSRange(location: location == NSNotFound ? 0 : location, length: 0))
                editor.insertTable(rows: 3, columns: 3)
                for word in ["Task", "Owner", "Due", "Editor", "Ana", "Nov", "Formats", "Ben", "Dec"] {
                    editor.activeTextView.insertText(word, replacementRange: editor.activeTextView.selectedRange())
                    editor.activeTextView.doCommand(by: #selector(NSResponder.insertTab(_:)))
                }
            }
            if UserDefaults.standard.bool(forKey: "PDInsertTestImage") {
                let string = controller.editor.textStorage.string as NSString
                let location = string.range(of: "Goals").location
                controller.editor.activeTextView.setSelectedRange(NSRange(location: location == NSNotFound ? 0 : location, length: 0))
                _ = controller.editor.insertImage(data: SelfTest.samplePNG(width: 600, height: 240), type: .png)
                if let (range, _) = controller.editor.selectedImage {
                    controller.editor.setImageSize(NSSize(width: 300, height: 120), at: range)
                    controller.editor.activeTextView.setSelectedRange(range)
                    controller.editor.updateImageSelection()
                }
            }
            if let query = UserDefaults.standard.string(forKey: "PDFind") {
                controller.find.show(replace: UserDefaults.standard.bool(forKey: "PDFindReplace"))
                controller.find.state.query = query
                controller.find.search(preferring: 0)
            }
            if let name = UserDefaults.standard.string(forKey: "PDExportPDF") {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
                print("PDExportPDF: \(controller.editor.exportPDF(to: url)) \(url.path)")
            }
            switch UserDefaults.standard.string(forKey: "PDShowLink") {
            case "editor":
                controller.editor.activeTextView.setSelectedRange(NSRange(location: 8, length: 7))
                controller.showLinkEditor()
            case "preview":
                let index = (controller.editor.textStorage.string as NSString).range(of: "example.com").location
                if index != NSNotFound { controller.showLinkPreview(at: index) }
            default: break
            }
            if let mode = UserDefaults.standard.string(forKey: "PDComments") { addSampleComments(controller, mode: mode) }
            if UserDefaults.standard.bool(forKey: "PDCollaborationDemo") { CollaborationDemo.start(controller) }
            if UserDefaults.standard.bool(forKey: "PDShowTablePicker") { controller.pdInsertTable(nil) }
            switch UserDefaults.standard.string(forKey: "PDOpenSheet") {
            case "pageSetup": controller.pdPageSetup(nil)
            case "wordCount": controller.pdWordCount(nil)
            case "customSpacing": controller.pdCustomSpacing(nil)
            case "tableProperties": controller.pdTableProperties(nil)
            case "shortcuts": controller.pdShowShortcuts(nil)
            case "settings": SettingsWindowController.show()
            case "collaborate":
                DispatchQueue.main.asyncAfter(deadline: .now() + (UserDefaults.standard.bool(forKey: "PDCollaborationDemo") ? 1.6 : 0)) {
                    controller.showCollaborate()
                }
            default: break
            }
            // Through the menu item itself, so the snapshot also checks the menu's wiring.
            if UserDefaults.standard.bool(forKey: "PDShowAbout"), let appMenu = NSApp.mainMenu?.items.first?.submenu {
                appMenu.performActionForItem(at: appMenu.indexOfItem(withTitle: "About PuggleDocs"))
            }
            if UserDefaults.standard.bool(forKey: "PDCheckForUpdates"), let appMenu = NSApp.mainMenu?.items.first?.submenu {
                // Once the app is in front, so the window is there for the answer to show on.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    appMenu.performActionForItem(at: appMenu.indexOfItem(withTitle: "Check for Updates…"))
                }
            }
        }
        let settle = UserDefaults.standard.bool(forKey: "PDCollaborationDemo") ? 5.0 : (UserDefaults.standard.string(forKey: "PDComments") == nil ? 2.5 : 3.5)
        DispatchQueue.main.asyncAfter(deadline: .now() + settle) { snapshot(name) }
    }

    private static func snapshot(_ name: String) {
        let windows = NSApp.windows.filter { $0.isVisible && $0.frame.width > 1 }
        let documentWindow = NSApp.windows.first(where: { $0.windowController is DocumentWindowController })
            ?? NSApp.windows.first(where: { $0.windowController is PDFWindowController })
        // The splash screen or an update's progress (`-UpdateDemo`), Settings and About are drawn on their own.
        let update = windows.first { $0.windowController is UpdateWindowController }
        let about = windows.first { $0.windowController is AboutWindowController }
        guard let base = update ?? SettingsWindowController.visibleWindow ?? about ?? documentWindow else {
            print("PDSnapshot: no document window")
            NSApp.terminate(nil)
            return
        }
        if let controller = documentWindow?.windowController as? DocumentWindowController {
            let editor = controller.editor
            print("PDSnapshot: pages=\(editor.pages.count) zoom=\(controller.state.zoom) window=\(controller.window?.frame.size ?? .zero)")
        }
        // The window, then every window over it (sheets, popovers, alerts).
        let others = base === documentWindow ? windows.filter { $0 !== base && $0.frame.intersects(base.frame) } : []
        let shown = [base] + others.sorted(by: { $0.level.rawValue < $1.level.rawValue })
        let png = windowsImage(shown).flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
        guard let png else {
            print("PDSnapshot: no picture")
            exit(1)
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try? png.write(to: url)
        print("PDSnapshot: \(url.path)")
        if UserDefaults.standard.bool(forKey: "PDSnapshotPrint") { print("PDSnapshotData: " + png.base64EncodedString()) }
        // Exit directly: quitting normally would wait on any open sheet or unsaved-changes prompt.
        fflush(stdout)
        exit(0)
    }

    /// The windows, back to front, as the window server draws them together, their glass showing what's under it,
    /// whatever else is on screen (through `CGWindowListCreateImageFromArray`, looked up at run time: it's deprecated,
    /// but a debug build may still use it).
    private static func windowsImage(_ windows: [NSWindow]) -> CGImage? {
        typealias Create = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray") else { return nil }
        let create = unsafeBitCast(symbol, to: Create.self)
        // The array holds the window numbers themselves, not objects, the frontmost first.
        var numbers = windows.reversed().map { UnsafeRawPointer(bitPattern: $0.windowNumber) }
        guard let array = CFArrayCreate(nil, &numbers, numbers.count, nil) else { return nil }
        // Unframed (without the windows' shadows), at full resolution.
        return create(.null, array, 1 << 0 | 1 << 3)?.takeRetainedValue()
    }
}
/// `-PDCollaborationDemo YES` (with `-PDStandInCloud YES`) shares the window's document on the stand-in "iCloud" with
/// two people, who open it, type and comment, for screenshots of a shared document. `-PDDemoOffline YES` then takes
/// this Mac offline, to show a shared document while iCloud can't be reached.
enum CollaborationDemo {
    static let ana = StandInPerson(Collaborator(id: "ana@example.com", name: "Ana Lopez", address: "ana@example.com"))
    static let ben = StandInPerson(Collaborator(id: "ben@example.com", name: "Ben Carter", address: "ben@example.com"))

    static func start(_ controller: DocumentWindowController) {
        guard let document = controller.puggleDocument else { return }
        DocumentCollaboration.noticeDelay = 3
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Project Puggle plan.docx")
        document.save(to: url, ofType: DocumentFormat.docx.typeIdentifier, for: .saveAsOperation) { _ in
            MainActor.assumeIsolated {
                CollaborationController.shared.share(document, in: controller, access: .invited, permission: .edit) { _ in
                    guard let id = document.collaboration?.id else { return }
                    let service = CollaborationController.shared.service
                    service.invite("ana@example.com", permission: .edit, to: id) { result in
                        if case let .success(sharing) = result { document.collaboration?.sharingUpdated(sharing) }
                    }
                    service.invite("ben@example.com", permission: .comment, to: id) { result in
                        if case let .success(sharing) = result { document.collaboration?.sharingUpdated(sharing) }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        ana.join(id)
                        ben.join(id)
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        ana.type("Updated by Ana: ", at: 0)
                        ben.comment("Can we add a date for each milestone?", on: "Milestones")
                    }
                    if UserDefaults.standard.bool(forKey: "PDDemoOffline") {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { StandInCloud.shared.isReachable = false }
                    }
                }
            }
        }
    }
}
#endif
