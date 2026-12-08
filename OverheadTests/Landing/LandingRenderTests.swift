import AppKit
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Overhead

/// Renders the states the landing page's feature videos animate between, on synthetic
/// fixtures only. Each PNG is the section's content with the 16 pt black margin the other
/// renders use, at 2x. Runs only when `OVERHEAD_RENDER_DIR` is set
/// (`TEST_RUNNER_OVERHEAD_RENDER_DIR=<dir>` on xcodebuild); writes nowhere else.
@MainActor
struct LandingRenderTests {
    nonisolated static let folder = ProcessInfo.processInfo.environment["OVERHEAD_RENDER_DIR"]

    // MARK: - Downloads: a copied link, its choices, the card at 0, 35, 70 and 100 %, the file on
    // the shelf; then a playlist link, its card, Transcript chosen, the transcripts started

    @Test(.enabled(if: folder != nil))
    func renderADownloadFromALink() async throws {
        let temp = try TempDir()
        let downloads = temp.url.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let downloader = FakeDownloaders()
        let links = FakeLinks()
        let playlists = FakePlaylistProbers()
        let module = ShelfModule(
            store: ShelfStore(root: temp.url.appendingPathComponent("Shelf-\(UUID().uuidString)")),
            drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: downloader.make, makeProber: FakeProbers().make, makePlaylistProber: playlists.make,
            downloadsFolder: downloads, links: links, opener: FakeOpener(), options: DownloadOptionsStore()
        )
        module.attach(ContextRecorder().context)
        // Something already on the shelf, as on a working day.
        module.dropOnShelf([try temp.file("Quarterly report.pdf", bytes: 2_000, in: "Desktop")])
        await module.settle()

        // The link card offered for the copied link.
        links.peekResult = .text("https://youtu.be/Ov3rh3adDem")
        links.text = "https://youtu.be/Ov3rh3adDem"
        links.changeCount = 1
        module.visibilityChanged(.full)
        await module.settle()
        #expect(module.linkOffer != nil)
        try shelf(module, "landing-download-0-link.png")

        // Its download button: the choosing card, Video at Auto (the longer labels overflow the shelf's width).
        module.downloadOffer()
        let card = try #require(module.downloads.cards.first)
        module.setOptions(card.id, DownloadOptions(kind: .video, quality: .auto))
        try shelf(module, "landing-download-1-choose.png")

        // Started: the card runs, its bar at 0, 35, 70 and 100 %.
        module.startCard(card.id)
        downloader.send(.info(VideoInfo(id: "Ov3rh3adDem", title: "A walk through the old town at dusk", thumbnail: nil)))
        downloader.send(.progress(0, size: 84_000_000))
        #expect(module.downloads.runningCards.count == 1)
        try shelf(module, "landing-download-2-at-0.png")
        downloader.send(.progress(0.35, size: 84_000_000))
        try shelf(module, "landing-download-3-at-35.png")
        downloader.send(.progress(0.70, size: 84_000_000))
        try shelf(module, "landing-download-4-at-70.png")
        downloader.send(.progress(1, size: 84_000_000))
        try shelf(module, "landing-download-5-at-100.png")

        // Finished: the card says where it went, and the video sits on the shelf.
        let file = try temp.file("A walk through the old town at dusk.mp4", bytes: 2_000, in: "Downloads")
        downloader.send(.finished(file))
        await module.settle()
        #expect(module.downloads.runningCards.isEmpty)
        #expect(module.items.contains { $0.name.hasSuffix(".mp4") })
        try shelf(module, "landing-download-6-done.png")

        // A playlist link: its card reads the list, then Transcript is chosen and started.
        let list = "https://www.youtube.com/playlist?list=PLlanding"
        links.peekResult = .text(list)
        links.text = list
        links.changeCount = 2
        module.visibilityChanged(.hidden)
        module.visibilityChanged(.full)
        await module.settle()
        #expect(module.linkOffer != nil)
        try shelf(module, "landing-download-6b-playlist-link.png")
        module.downloadOffer()
        let playlist = try #require(module.downloads.cards.first { $0.link.absoluteString == list })
        // Audio first: the video row's quality menu is wider than the shelf for a playlist.
        module.setOptions(playlist.id, DownloadOptions(kind: .audio))
        let info = PlaylistInfo(
            id: "PLlanding", title: "Evening talks on city design, season two", thumbnail: nil,
            entries: (1...12).map { PlaylistEntry(id: "vid-\($0)", title: "Talk \($0): streets and squares") },
            unavailable: 0
        )
        try #require(playlists.made.last).finish(.ready(info))
        try shelf(module, "landing-download-7-playlist.png")
        module.setOptions(playlist.id, DownloadOptions(kind: .transcript))
        try shelf(module, "landing-download-8-playlist-transcript.png")
        module.startCard(playlist.id)
        #expect(downloader.startedOptions.last?.kind == .transcript)
        try shelf(module, "landing-download-9-transcripts-started.png")
    }

    // MARK: - Paste: Cmd-V on the shelf makes a text file, then a picture

    @Test(.enabled(if: folder != nil))
    func renderPastingIntoTheShelf() async throws {
        let temp = try TempDir()
        let module = makeShelf(temp)
        module.visibilityChanged(.full)
        module.dropOnShelf([try temp.file("Quarterly report.pdf", bytes: 2_000, in: "Desktop")])
        await module.settle()
        try shelf(module, "landing-paste-0-one-file.png")
        #expect(module.paste(from: TestPasteboard().text("Meeting notes for Friday\n- budget\n- hiring").board))
        await module.settle()
        try shelf(module, "landing-paste-1-text.png")
        #expect(module.paste(from: TestPasteboard().data(PasteFixtures.bitmap(width: 320, height: 200).tiffRepresentation!, .tiff).board))
        await module.settle()
        #expect(module.items.count == 3)
        try shelf(module, "landing-paste-2-picture.png")
    }


    // MARK: - Convert: a photo dropped on Convert, the picker, Make a PDF, the result

    @Test(.enabled(if: folder != nil))
    func renderConvertingAPhotoToPDF() async throws {
        let temp = try TempDir()
        let photo = temp.url.appendingPathComponent("Holiday photo.png")
        let bitmap = try #require(PasteFixtures.bitmap(width: 320, height: 200).representation(using: .png, properties: [:]))
        try bitmap.write(to: photo)
        try FileManager.default.createDirectory(at: temp.url.appendingPathComponent("Downloads", isDirectory: true),
                                                withIntermediateDirectories: true)
        let drags = FakeDragWatcher()
        drags.payloadURLs = [photo]
        // A PDF of a plausible size, so the shelf header reads like a real one.
        // Photos were made into PDFs before: the picker offers that again as its one primary button.
        let catalogue = ConvertCatalogue()
        catalogue.remember(.imagesToPDF, for: [photo])
        let pdf = FakePDFTool()
        pdf.output = Data(repeating: 7, count: 184_000)
        let module = ShelfModule(
            store: ShelfStore(root: temp.url.appendingPathComponent("Shelf")),
            drags: drags, sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: FakeDownloaders().make, makeProber: FakeProbers().make,
            makePlaylistProber: FakePlaylistProbers().make,
            downloadsFolder: temp.url.appendingPathComponent("Downloads", isDirectory: true), links: FakeLinks(),
            opener: FakeOpener(),
            convert: ConvertSetup(
                catalogue: catalogue,
                backends: ConversionBackends(
                    image: FakeImageConverter(), pdf: pdf, media: FakeMediaConverter(), archive: FakeArchiver(),
                    office: FakeOfficeExporter()
                ),
                ledger: temp.url.appendingPathComponent("Convert", isDirectory: true)
            )
        )
        module.attach(ContextRecorder().context)
        module.visibilityChanged(.full)
        drags.send(.started)
        #expect(module.drop([photo], on: .convert))
        #expect(module.pendingConvertHighlight == .imagesToPDF)
        try shelf(module, "landing-convert-0-picker.png")
        module.choosePendingConvert(.imagesToPDF)
        #expect(module.conversions.board.jobs.count == 1)
        try shelf(module, "landing-convert-1-working.png")
        await module.settle()
        #expect(module.conversions.board.jobs.first?.result?.pathExtension == "pdf")
        try shelf(module, "landing-convert-2-done.png")
    }

    // MARK: - Connection: a service on, its apps; hover one, drop it, it leaves the list

    @Test(.enabled(if: folder != nil))
    func renderDroppingOneAppsConnections() async throws {
        let rig = await LandingConnection.on()
        let brave = "/Applications/Brave Browser.app"
        #expect(rig.module.connections.rows?.contains { $0.id == brave } == true)
        try connection(rig, "landing-connection-0-list.png")
        try connection(rig, "landing-connection-1-hover.png", hovered: brave)
        let row = try #require(rig.module.connections.rows?.first { $0.id == brave })
        rig.module.drop(row)
        // Two samples after the drop, so every row has its rate again.
        for step in UInt64(2)...3 {
            let after = LandingConnection.sample(step: step, without: "Brave Browser")
            await rig.connections.update { $0.result = after }
            await rig.sampleConnections(after: 2)
        }
        #expect(rig.module.connections.rows?.contains { $0.id == brave } == false)
        try connection(rig, "landing-connection-2-dropped.png")
    }

    private func connection(_ rig: VPNModuleRig, _ name: String, hovered: String? = nil) throws {
        let content = VPNLayout.content()
        try LandingRender.hosted(
            // The list scrolls inside the tab as in the app (a static list would stretch the tab).
            VPNTab(module: rig.module, revealDelay: .zero, staticMenu: true, hoveredRowID: hovered),
            width: content.width, height: content.height, name: name
        )
    }


    // MARK: - Pocket: opened by a shake, holding the dragged files, folded into its pill

    @Test(.enabled(if: folder != nil))
    func renderThePocketHoldingThenFolded() throws {
        let temp = try TempDir()
        let names = ["Quarterly report.pdf", "Beach at dusk.png", "notes.txt", "Invoice 2026-11.pdf"]
        let files = try names.map { try temp.file($0, in: "Desktop") }
        let model = PocketModel(actions: PocketActions(
            keep: { _ in [:] }, airDrop: { _ in }, convert: { _ in true }, canConvert: { _ in true },
            dropOnTile: { _, _ in true }
        ))
        model.open()
        model.add(files)
        #expect(model.entries.count == 4)
        try pocket(model, "landing-pocket-1-holding.png")
        model.collapse()
        try pocket(model, "landing-pocket-2-pill.png")
    }

    /// The pocket as PocketRenderTests draws it: on a desktop-grey backdrop with 20 pt around.
    private func pocket(_ model: PocketModel, _ name: String) throws {
        let state = PocketWindowState()
        state.arrangement = .standard
        let content = PocketView(model: model, state: state, isLive: false)
            .padding(20)
            .background(Color(white: 0.32))
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        let url = URL(fileURLWithPath: try #require(Self.folder), isDirectory: true).appendingPathComponent(name)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    // MARK: - Agents: twelve sessions in three made-up projects, one asks, Allow, its detail

    @Test(.enabled(if: folder != nil))
    func renderAgentsAtWorkThenAnApproval() throws {
        let clock = LandingClock()
        let server = AgentFakeServer()
        let module = AgentsModule(server: server, isAlive: { _ in true }, usage: AgentFakeUsageSource())
        module.attach(ModuleContext(now: { clock.now }, changed: {}, peek: { _ in }, showSection: { _ in }, holdOpen: { _, _ in }))
        let agents = LandingAgents()
        agents.fill(server, clock: clock)
        #expect(module.sessions.sessions.count == LandingAgents.sessions.count)
        #expect(module.offersOverview)
        // Every project fills a whole row of the grid: no empty column on the right.
        for project in Set(LandingAgents.sessions.map(\.project)) {
            #expect(LandingAgents.sessions.filter { $0.project == project }.count % AgentsOverview.columns == 0)
        }
        // Two sessions side by side, each with its tool log.
        module.select(AgentSessions.SessionID(agent: .claude, sessionId: "a1"))
        module.isSplit = true
        try agentsRender(module, "landing-agents-0-split")
        module.isSplit = false
        module.toggleOverview()
        try agentsRender(module, "landing-agents-0-grid")

        // The API session asks to run its migration test.
        let asking = LandingAgents.sessions[6]
        server.send(agentHook("PermissionRequest", mode: .permission, agent: .claude, id: "ask", session: asking.id,
                              cwd: agents.place(asking), tool: "Bash", summary: "npm run test -- src/limiter --coverage"))
        #expect(module.sessions.approvals.count == 1)
        try agentsRender(module, "landing-agents-1-approval")
        // The same request as the notch first shows it, closed: the approval peek.
        let peek = try #require(module.liveItems.first?.peek)
        #expect(peek.text.hasPrefix("Claude in api-gateway"))
        #expect(peek.symbol == "hand.raised.fill")
        #expect(peek.section == .agents)
        let peekImage = try LandingRender.hosted(
            PeekContent(item: peek).padding(.horizontal, ShellLook.earRadius + 16),
            width: ShellLook.peekWidth, height: 44, name: "landing-agents-1-peek.png", side: 0, vertical: 0)
        #expect(peekImage.width == Int(ShellLook.peekWidth * 2))

        // Allowed: the command runs, then passes; the session's detail shows its log and subagents.
        module.answer("ask", .allow)
        #expect(module.sessions.approvals.isEmpty)
        #expect(server.answered.first?.1 == .allow)
        let cwd = agents.place(asking)
        server.send(agentHook("PreToolUse", session: asking.id, cwd: cwd, tool: "Bash", summary: "npm run test -- src/limiter --coverage", toolUseId: "t-run"))
        clock.now += 14
        server.send(agentHook("PostToolUse", session: asking.id, cwd: cwd, tool: "Bash", summary: "npm run test -- src/limiter --coverage", toolUseId: "t-run"))
        server.send(agentHook("PreToolUse", session: asking.id, cwd: cwd, tool: "Edit", summary: "src/limiter/window.ts", toolUseId: "t-edit"))
        clock.now += 3
        try agentsRender(module, "landing-agents-2-allowed")
        module.openDetail(AgentSessions.SessionID(agent: .claude, sessionId: asking.id))
        #expect(module.overviewDetail?.subagents.isEmpty == false)
        try agentsRender(module, "landing-agents-3-detail")
    }

    private func agentsRender(_ module: AgentsModule, _ name: String) throws {
        let view = AgentsSectionView(module: module)
            .environment(\.agentsOverviewEager, true)
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
            .frame(width: module.sectionSize.width, height: module.sectionSize.height)
            .background(.black)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        let url = URL(fileURLWithPath: try #require(Self.folder), isDirectory: true).appendingPathComponent("\(name).png")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    // MARK: - System: the overview and two details over four minutes of uneven, believable load

    @Test(.enabled(if: folder != nil))
    func renderTheSystemTabWithBelievableHistory() throws {
        let size = SystemBody.content(section: SystemBody.section)
        let module = SystemModule(readers: FakeReaders.make(log: ReadLog()), runsSampler: false)
        let snapshot = LandingSystem.snapshot()
        // Every series is uneven: no two neighbouring steps alike, as a real machine's are.
        for series in [HistorySeries.cpu, .gpu, .networkIn, .diskRead] {
            let values = try #require(snapshot.history[series])
            #expect(values.count == 120)
            #expect(zip(values, values.dropFirst()).filter { $0 == $1 }.count < 4)
        }
        module.apply(snapshot)
        for (name, detail) in [("landing-system-0-overview", nil), ("landing-system-1-cpu", SystemDetail.cpu),
                               ("landing-system-2-network", SystemDetail.network)] as [(String, SystemDetail?)] {
            module.detail = detail
            let view = SystemTab(module: module)
                .frame(width: size.width, height: size.height)
                .padding(EdgeInsets(top: 8, leading: 16, bottom: 12, trailing: 16))
                .background(.black)
                .environment(\.colorScheme, .dark)
                .environment(\.staticListRender, true)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            let url = URL(fileURLWithPath: try #require(Self.folder), isDirectory: true).appendingPathComponent("\(name).png")
            let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            #expect(CGImageDestinationFinalize(destination))
        }
    }

    // MARK: - Home and the Timer: the row of widgets; Start Timer; the ring on the shoulders

    @Test(.enabled(if: folder != nil))
    func renderHomeAndTheTimer() async throws {
        let clock = LandingTimerClock()
        let defaults = UserDefaults(suiteName: "landing-timer-\(UUID().uuidString)")!
        let ticker = LandingTicker()
        let timer = TimerModule(defaults: defaults, wallClock: { clock.now }, ticker: ticker, sound: LandingAlarm())
        timer.attach(ModuleContext(now: { clock.now.timeIntervalSince1970 }, settings: SettingsStore(backend: defaults),
                                   changed: {}, peek: { _ in }, showSection: { _ in }, holdOpen: { _, _ in }))
        timer.setMinutes(25)

        let source = await CalendarFixture.source(eventList: [
            CalendarFixture.event("e1", "Team standup", hour: 9, url: URL(string: "https://meet.example.com/standup")),
            CalendarFixture.event("e2", "Design review", hour: 11),
            CalendarFixture.event("e3", "Dentist", hour: 17),
        ], taskList: [
            CalendarFixture.task("t1", "Send the invoice"),
            CalendarFixture.task("t2", "Book train tickets", hour: 16),
        ])
        let (calendar, _) = CalendarFixture.module(source)
        calendar.visibilityChanged(.glance)
        await calendar.settle()
        let weather = await LandingWeather.module()
        let system = SystemModule(readers: FakeReaders.make(log: ReadLog()), runsSampler: false)
        system.apply(LandingSystem.snapshot())

        let widgets = [
            try #require(calendar.widgets.first), try #require(weather.widgets.first),
            try #require(timer.widgets.first), try #require(system.widgets.first),
        ]
        let placed = HomeLayout.place(offers: widgets.map { (id: $0.id, width: $0.width) }, order: widgets.map(\.id),
                                      maxWidth: HomeLayout.maxWidth)
        #expect(placed.ids == widgets.map(\.id))
        let items = widgets.map { HomeSection.Item(id: $0.id, widget: $0, section: nil) }
        let height = HomeLayout.bodyHeight - 32 - 8 - 16
        let width = placed.width - 2 * HomeLayout.sidePadding
        try LandingRender.hosted(HomeSection(items: items), width: width, height: height, name: "landing-home-0-idle.png",
                                 side: HomeLayout.sidePadding)

        // Start Timer: the widget counts down from 25:00.
        timer.start()
        clock.now += 1
        ticker.fire()
        #expect(timer.displayedText == "24:59")
        #expect(timer.isRunning)
        try LandingRender.hosted(HomeSection(items: items), width: width, height: height, name: "landing-home-1-timer-running.png",
                                 side: HomeLayout.sidePadding)

        // The panel closed: the ring and the time on the shoulders, a minute in.
        clock.now += 60
        ticker.fire()
        try shoulders(timer, "landing-timer-shoulders-0.png")
        clock.now += 6 * 60
        ticker.fire()
        try shoulders(timer, "landing-timer-shoulders-1.png")
        // A task sent to the timer shows its name on the shoulder first.
        timer.close()
        _ = timer.startTimer(minutes: 25, label: "Send the invoice", origin: TimerOrigin(moduleID: "calendar", sectionID: "calendar", id: "t1"))
        try shoulders(timer, "landing-timer-shoulders-2-task.png")
    }

    /// The closed notch with the timer on both shoulders: lead, the hardware notch, trail, on black.
    private func shoulders(_ timer: TimerModule, _ name: String) throws {
        let content = try #require(timer.liveItems.first?.shoulder)
        let width = ShellLook.shoulderWidth
        let view = HStack(spacing: 0) {
            ShoulderItem(content: content, part: .lead, outerEdge: .leading).frame(width: width, height: 32)
            Color.black.frame(width: 185, height: 32)
            ShoulderItem(content: content, part: .trail, outerEdge: .trailing).frame(width: width, height: 32)
        }
        try LandingRender.hosted(view, width: 185 + 2 * width, height: 32, name: name, side: 0, vertical: 0)
    }

    // MARK: - Settings: Notch & Notices, the volume strip switched off

    @Test(.enabled(if: folder != nil))
    func renderNotchAndNoticesWithTheVolumeTurnedOff() throws {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        let module = { (id: String, tab: SectionID?, notices: [Notice]) -> SettingsModule in
            let look = ModuleAppearance.of(id)
            return SettingsModule(id: id, name: look.name, symbol: look.symbol, hue: look.hue, tab: tab, notices: notices, content: nil)
        }
        let catalogue = FakeSettingsCatalogue([
            module("agents", .agents, [AgentsModule.approvalNotice, AgentsModule.finishedNotice]),
            module("level", nil, [LevelModule.volumeNotice, LevelModule.brightnessNotice]),
            module("music", .music, [MusicModule.nowPlayingNotice, MusicModule.trackChangedNotice]),
            module("timer", .timer, [TimerModule.liveNotice, TimerModule.finishedNotice]),
            module("shelf", .shelf, [ShelfModule.downloadNotice, ShelfModule.downloadedNotice]),
            module("calendar", .calendar, [CalendarModule.meetingSoonNotice]),
        ])
        let model = SettingsModel(store: settings, catalogue: catalogue,
                                  launchAtLogin: LaunchAtLogin(service: FakeLoginItemService(status: .requiresApproval)),
                                  permissions: PermissionsModel(probes: [.calendars: FakePermissionProbe(.granted)]))
        model.page = .notices
        let size = CGSize(width: 820, height: 1_100)
        #expect(settings.isOn(LevelModule.volumeNotice))
        try LandingRender.hosted(SettingsView(model: model), width: size.width, height: size.height,
                                 name: "landing-settings-0-notices.png", side: 0, vertical: 0)
        settings.setNotice(LevelModule.volumeNotice.id, on: false)
        #expect(!settings.isOn(LevelModule.volumeNotice))
        try LandingRender.hosted(SettingsView(model: model), width: size.width, height: size.height,
                                 name: "landing-settings-1-volume-off.png", side: 0, vertical: 0)
    }

    // MARK: - Helpers

    private func makeShelf(_ temp: TempDir, downloader: FakeDownloaders = FakeDownloaders(), links: FakeLinks = FakeLinks()) -> ShelfModule {
        let module = ShelfModule(
            store: ShelfStore(root: temp.url.appendingPathComponent("Shelf-\(UUID().uuidString)")),
            drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: downloader.make, makeProber: FakeProbers().make, links: links, opener: FakeOpener()
        )
        module.attach(ContextRecorder().context)
        return module
    }

    /// The whole Shelf tab at the module's size, drawn through a hosting view so its drop
    /// destination and menus draw for real (ImageRenderer leaves placeholders).
    private func shelf(_ module: ShelfModule, _ name: String) throws {
        let size = module.size
        try LandingRender.hosted(ShelfView(module: module), width: size.width - 32, height: size.height - 56, name: name)
    }
}

@MainActor
enum LandingRender {
    /// Draws `view` at 2x through an NSHostingView on black with a 16 pt margin, dark, and
    /// writes it as `name` into `OVERHEAD_RENDER_DIR`. Returns the image.
    @discardableResult
    static func hosted(_ view: some View, width: CGFloat, height: CGFloat, name: String,
                       side: CGFloat = 16, vertical: CGFloat = 16) throws -> CGImage {
        let framed = view
            .frame(width: width, height: height)
            .padding(.horizontal, side)
            .padding(.vertical, vertical)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: framed)
        host.appearance = NSAppearance(named: .darkAqua)
        let bounds = CGRect(x: 0, y: 0, width: width + 2 * side, height: height + 2 * vertical)
        host.frame = bounds
        // An offscreen window on a 2x screen gives the hosting view a 2x backing store.
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // Lists and symbols draw their rows after a turn of the run loop.
        host.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: bounds))
        host.cacheDisplay(in: bounds, to: rep)
        let image = try #require(rep.cgImage)
        #expect(image.width == Int(bounds.width * 2))
        if let folder = LandingRenderTests.folder {
            let dir = URL(fileURLWithPath: folder, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(name)
            let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            #expect(CGImageDestinationFinalize(destination))
        }
        return image
    }
}

/// A made-up service and app list for the Connection renders: no real client or project names.
enum LandingConnection {
    /// The client's name on the page comes in at render time (`OVERHEAD_LANDING_SERVICE`,
    /// `TEST_RUNNER_OVERHEAD_LANDING_SERVICE` on xcodebuild); the repo keeps a neutral one.
    nonisolated static let serviceName = ProcessInfo.processInfo.environment["OVERHEAD_LANDING_SERVICE"] ?? "Studio"
    static let service = VPNService(id: "S-STUDIO", name: serviceName, provider: "com.example.studio", enabled: true)

    static func sample(step: UInt64, without: String? = nil) -> ConnectionsReadResult {
        var processes: [NettopProcess] = []
        var identities: [Int32: ProcessIdentity] = [:]
        for (index, app) in VPNRenderConnections.apps.enumerated() where app.name != without {
            let pid = VPNRenderConnections.pid(index)
            let sockets = (0..<app.sockets).map { socket in
                let bytes = 10_000 + step * 2 * app.rate / UInt64(app.sockets)
                return NettopSocket(endpoint: "tcp4 192.0.2.10:\(40_000 + index * 100 + socket)<->203.0.113.\(index + 1):443",
                                    state: "Established", bytesIn: bytes, bytesOut: bytes / 12)
            }
            processes.append(NettopProcess(name: String(app.name.prefix(15)), pid: pid, sockets: sockets))
            identities[pid] = ProcessIdentity(uid: NettopFixture.me, path: app.path,
                                              cwd: app.path.contains("/claude/") ? "/Users/x/Projects/notes-app" : nil,
                                              start: NettopFixture.started(pid))
        }
        return .sample(processes, identities)
    }

    /// The service on for two minutes with traffic that swells and settles, the list sampled twice.
    @MainActor
    static func on() async -> VPNModuleRig {
        let rig = VPNModuleRig()
        let services = VPNServicesResult.services([service])
        await rig.source.update { $0.list = services }
        rig.module.visibilityChanged(.full)
        var down: UInt64 = 1_200_000_000
        var up: UInt64 = 376_000_000
        // Browsing: a ragged trickle, page loads in short bursts, one longer download.
        var seed: UInt64 = 0xC0FF_EE42
        func noise() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seed >> 11) / Double(1 << 53)
        }
        var level = 300_000.0
        for second in 0..<121 {
            let download = (78..<101).contains(second) ? 1_300_000 * (0.75 + 0.25 * noise()) : 0
            let pageLoad = noise() > 0.86 ? 900_000 * noise() : 0
            level = 0.55 * level + 0.45 * (120_000 + 420_000 * noise() * noise())
            down += UInt64(level + pageLoad + download)
            up += UInt64(40_000 + 140_000 * noise() * noise() + pageLoad * 0.08)
            await rig.set(service.id, VPNFixture.connected(since: VPNRenderStates.since), traffic: (down, up))
            await rig.poll()
        }
        let first = sample(step: 0), second = sample(step: 1)
        await rig.connections.update { $0.result = first }
        await rig.sampleConnections(after: 0)
        await rig.connections.update { $0.result = second }
        await rig.sampleConnections(after: 2)
        if case .sample(_, let identities) = sample(step: 1) { rig.processes.identities = identities }
        return rig
    }
}

/// The shell clock for a render, moved by hand.
final class LandingClock: @unchecked Sendable {
    var now: TimeInterval = 10_000
}

/// Twelve invented sessions in three invented projects, four each to fill the grid's rows, with the
/// tool logs such sessions write.
@MainActor
struct LandingAgents {
    struct Session {
        var id: String
        var project: String
        var branch: String?
        var agent: AgentKind = .claude
        var prompt: String
        var steps: [(tool: String, summary: String)]
        var done: String? = nil
        var minutes: Double
        var subagents: [(type: String, task: String)] = []
    }

    static let sessions: [Session] = [
        Session(id: "p1", project: "photo-sorter", branch: nil, prompt: "Group the imports by the day they were taken",
                steps: [("Read", "src/exif/reader.py"), ("Bash", "pytest tests/test_exif.py -q"), ("Edit", "src/exif/reader.py")], minutes: 6.2,
                subagents: [("Explore", "Find where dates are parsed")]),
        Session(id: "p2", project: "photo-sorter", branch: "dedupe", agent: .codex, prompt: "Skip duplicates by their hash",
                steps: [("Bash", "rg -n 'sha1' src"), ("Edit", "src/library/dedupe.py")], minutes: 3.4),
        Session(id: "p3", project: "photo-sorter", branch: "heic-thumbs", prompt: "Make HEIC thumbnails",
                steps: [("Bash", "python -m pip install pillow-heif"), ("Bash", "pytest -q")],
                done: "Thumbnails for HEIC work now; 48 tests pass.", minutes: 11.0),
        Session(id: "l1", project: "landing-site", branch: nil, prompt: "Make the hero load faster",
                steps: [("Bash", "npm run build"), ("Read", "src/pages/index.astro"), ("Edit", "src/components/Hero.astro")], minutes: 8.7),
        Session(id: "l2", project: "landing-site", branch: "pricing", agent: .codex, prompt: "Add the yearly toggle to pricing",
                steps: [("Edit", "src/components/Pricing.tsx"), ("Bash", "npx playwright test pricing")], minutes: 4.9),
        Session(id: "l3", project: "landing-site", branch: "og-images", prompt: "Generate the social cards",
                steps: [("Write", "scripts/og.ts"), ("Bash", "node scripts/og.ts")],
                done: "Twelve cards written to public/og.", minutes: 2.3),
        Session(id: "a1", project: "api-gateway", branch: "rate-limits", prompt: "Rate-limit the public endpoints per key",
                steps: [("Read", "src/limiter/window.ts"), ("Edit", "src/limiter/window.ts"), ("Bash", "npm run lint")], minutes: 14.5,
                subagents: [("code-reviewer", "Review the sliding window"), ("Explore", "List the public routes")]),
        Session(id: "a2", project: "api-gateway", branch: nil, agent: .codex, prompt: "Why is the auth test flaky?",
                steps: [("Bash", "go test ./auth -run TestRefresh -count=20"), ("Read", "auth/refresh.go")], minutes: 7.1),
        Session(id: "a3", project: "api-gateway", branch: "otel", prompt: "Trace requests with OpenTelemetry",
                steps: [("Bash", "go get go.opentelemetry.io/otel"), ("Edit", "cmd/server/main.go"), ("Bash", "go test ./...")],
                done: "Spans reach the collector; all packages pass.", minutes: 19.0),
        // A fourth per project, so each row fills the grid's four columns as a busy day does.
        Session(id: "p4", project: "photo-sorter", branch: "map-view", prompt: "Show where each photo was taken",
                steps: [("Read", "src/geo/gps.py"), ("Edit", "src/geo/gps.py")], minutes: 1.8),
        Session(id: "l4", project: "landing-site", branch: "contrast", agent: .codex, prompt: "Fix the low-contrast text",
                steps: [("Bash", "npx pa11y http://localhost:4321"), ("Edit", "src/styles/tokens.css")], minutes: 5.6),
        Session(id: "a4", project: "api-gateway", branch: "openapi", prompt: "Write the OpenAPI spec for v2",
                steps: [("Read", "src/routes/v2.ts"), ("Write", "docs/openapi-v2.yaml"), ("Bash", "npx redocly lint docs/openapi-v2.yaml")],
                done: "The spec lints clean; 31 routes documented.", minutes: 9.3),
    ]

    let roots: [String: String]

    init() {
        var roots: [String: String] = [:]
        for project in Set(Self.sessions.map(\.project)) {
            roots[project] = Self.repo(project, worktrees: Self.sessions.filter { $0.project == project }.compactMap(\.branch))
        }
        self.roots = roots
    }

    func place(_ session: Session) -> String {
        let root = roots[session.project]!
        return session.branch.map { root + "/.worktrees/\($0)" } ?? root
    }

    func fill(_ server: AgentFakeServer, clock: LandingClock) {
        let end = clock.now
        for session in Self.sessions {
            let cwd = place(session)
            let agent = session.agent
            clock.now = end - session.minutes * 60
            server.send(agentHook("UserPromptSubmit", agent: agent, session: session.id, cwd: cwd, prompt: session.prompt))
            for (index, sub) in session.subagents.enumerated() {
                var spawn = agentHook("PreToolUse", agent: agent, session: session.id, cwd: cwd, tool: "Agent", summary: sub.task, toolUseId: "\(session.id)-g\(index)")
                spawn.toolSubagentType = sub.type
                server.send(spawn)
                server.send(agentHook("SubagentStart", agent: agent, session: session.id, cwd: cwd, subagentId: "\(session.id)-s\(index)", subagentType: sub.type))
            }
            for (index, step) in session.steps.enumerated() {
                clock.now += 20
                let use = "\(session.id)-\(index)"
                server.send(agentHook("PreToolUse", agent: agent, session: session.id, cwd: cwd, tool: step.tool, summary: step.summary, toolUseId: use))
                if index < session.steps.count - 1 || session.done != nil {
                    server.send(agentHook("PostToolUse", agent: agent, session: session.id, cwd: cwd, tool: step.tool, summary: step.summary, toolUseId: use))
                }
            }
            if let done = session.done {
                server.send(agentHook("Stop", agent: agent, session: session.id, cwd: cwd, lastReply: done))
            }
        }
        clock.now = end
    }

    private static func repo(_ project: String, worktrees: [String]) -> String {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("landing-agents-render/\(project)")
        try? fm.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try? "ref: refs/heads/main\n".write(to: root.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
        for name in worktrees {
            let gitdir = root.appendingPathComponent(".git/worktrees/\(name)")
            let folder = root.appendingPathComponent(".worktrees/\(name)")
            try? fm.createDirectory(at: gitdir, withIntermediateDirectories: true)
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try? "ref: refs/heads/\(name)\n".write(to: gitdir.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
            try? "gitdir: \(gitdir.path)\n".write(to: folder.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        }
        return root.path
    }
}

/// Four minutes of a working laptop: a build burst on the CPU, downloads in bursts, disk writes
/// in spikes, memory creeping up, the die warming with the build. Seeded noise, the same every run.
@MainActor
enum LandingSystem {
    static func snapshot() -> StatsSnapshot {
        var s = SystemRenderTests.sampleSnapshot()
        // The agent among the processes works in an invented project.
        let named: [(String, String?)] = [
            ("WindowServer", "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/Resources/WindowServer"),
            ("Safari", "/Applications/Safari.app/Contents/MacOS/Safari"),
            ("node", "/usr/local/bin/node"),
            ("2.1.337", "/Users/x/.local/share/claude/versions/2.1.337"),
            ("Safari Web Content", "/Applications/Safari.app/Contents/Frameworks/Helper.app/Contents/MacOS/Safari Web Content"),
            ("Music", "/System/Applications/Music.app/Contents/MacOS/Music"),
            ("Finder", "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"),
        ]
        let processes = named.enumerated().map { index, entry in
            ProcessUsage(pid: Int32(100 + index), name: entry.0, cpu: 0.3 / Double(index + 1), memoryBytes: UInt64(900_000_000 / (index + 1)),
                         display: ProcessNaming.display(path: entry.1, processName: entry.0, cwd: "/Users/x/Projects/api-gateway", scope: .process))
        }
        s.processes = ProcessList(byCPU: processes, byMemory: processes)
        s.appNetwork = [
            AppNetworkUsage(pid: 101, name: "Safari", inPerSecond: 1_100_000, outPerSecond: 40_000,
                            display: ProcessNaming.display(path: "/Applications/Safari.app/Contents/MacOS/Safari", processName: "Safari", cwd: nil, scope: .process)),
            AppNetworkUsage(pid: 103, name: "2.1.337", inPerSecond: 12_000, outPerSecond: 3_000,
                            display: ProcessNaming.display(path: "/Users/x/.local/share/claude/versions/2.1.337", processName: "2.1.337",
                                                           cwd: "/Users/x/Projects/api-gateway", scope: .process)),
        ]
        var seed: UInt64 = 0x5EED_1234
        func noise() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seed >> 11) / Double(1 << 53)
        }
        func series(_ value: (Int) -> Double) -> [Double] { (0..<120).map(value) }
        // CPU: idle around 12 %, a build from 40 to 70 pulls it to 80 %, then it settles.
        var smooth = 0.0
        let user = series { i in
            let build = (40..<72).contains(i) ? 0.55 + 0.12 * noise() : 0
            smooth = 0.6 * smooth + 0.4 * (0.09 + 0.07 * noise() + build)
            return min(smooth, 0.95)
        }
        let system = series { i in 0.03 + 0.03 * noise() + ((40..<72).contains(i) ? 0.08 : 0) }
        // Network: a quiet trickle with three downloads.
        let bursts: [(Range<Int>, Double)] = [(12..<20, 2_400_000), (58..<66, 1_100_000), (94..<110, 3_600_000)]
        let netIn = series { i in
            let burst = bursts.first { $0.0.contains(i) }.map { $0.1 * (0.7 + 0.3 * noise()) } ?? 0
            return 25_000 + 60_000 * noise() * noise() + burst
        }
        let netOut = series { _ in 6_000 + 30_000 * noise() * noise() }
        // Disk: near idle, spikes as the build writes and a file lands.
        let diskRead = series { i in noise() > 0.88 ? 30_000_000 * noise() : 400_000 * noise() + ((40..<72).contains(i) ? 9_000_000 * noise() : 0) }
        let diskWrite = series { i in noise() > 0.9 ? 12_000_000 * noise() : 200_000 * noise() + ((96..<110).contains(i) ? 6_000_000 : 0) }
        var mem = 0.64
        let memory = series { i in
            mem += (40..<72).contains(i) ? 0.002 * noise() : -0.0004 * noise() + 0.0003 * noise()
            return mem
        }
        var gpuLevel = 0.2
        let gpu = series { _ in
            gpuLevel = min(max(gpuLevel + 0.12 * (noise() - 0.5), 0.05), 0.7)
            return gpuLevel
        }
        var heat = 38.0
        let temperature = series { i in
            heat += (40..<72).contains(i) ? 0.35 * noise() : -0.12 * noise() + 0.05
            return heat + 0.6 * noise()
        }
        s.history = [
            .cpu: zip(user, system).map(+), .cpuUser: user, .cpuSystem: system,
            .memory: memory, .gpu: gpu, .networkIn: netIn, .networkOut: netOut,
            .diskRead: diskRead, .diskWrite: diskWrite,
            .battery: series { 0.81 - Double($0) * 0.0005 },
            .temperature: temperature,
        ]
        s.historyCounts = s.history.mapValues(\.count)
        return s
    }
}

final class LandingTimerClock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 2_000_000)
}

@MainActor
final class LandingTicker: TimerTicking {
    private var action: (@MainActor () -> Void)?
    func start(_ action: @escaping @MainActor () -> Void) { self.action = action }
    func stop() { action = nil }
    func fire() { action?() }
}

@MainActor
final class LandingAlarm: TimerSoundPlaying {
    func startAlarm() {}
    func stopAlarm() {}
}

/// The Weather widget as WeatherRenderTests draws it: rain stopping soon.
@MainActor
enum LandingWeather {
    static func module() async -> WeatherModule {
        let http = FakeWeatherHTTP()
        http.forecast = WeatherFixture.forecastJSON()
        let locator = FakeWeatherLocator()
        locator.result = .located(WeatherFixture.berlin)
        let namer = FakeWeatherPlaceNamer()
        namer.name = "Mitte"
        let now = WeatherFixture.start
        let module = WeatherModule(http: http, locator: locator, namer: namer, events: FakeWeatherEvents(),
                                   defaults: UserDefaults(suiteName: "landing-weather-\(UUID().uuidString)")!,
                                   wallClock: { now })
        module.attach(ModuleContext(now: { 0 }, settings: SettingsStore(backend: InMemorySettingsBackend()), changed: {},
                                    peek: { _ in }, showSection: { _ in }, holdOpen: { _, _ in }))
        module.usageChanged(true)
        await module.settle()
        return module
    }
}
