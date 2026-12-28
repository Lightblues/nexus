import Foundation
import AppKit
import Combine

/// DI container — owns the singleton-style services used across the app.
/// AppDelegate creates one instance, then passes it to view environments and the
/// status item / popover wiring code.
@MainActor
final class AppEnvironment: ObservableObject {
    let config: ConfigService
    let database: Database
    let pomodoroRepository: PomodoroRepository
    let pomodoro: PomodoroService
    let trackerRepository: TrackerRepository
    let tracker: TrackerService
    let uploaderRepository: UploaderRepository
    let uploader: UploaderService
    let memory: MemoryWatchService
    let notifier: NotificationService
    let mainWindow: MainWindowController
    let palette: PaletteController
    let sync: SyncCoordinator

    init() {
        let notifier = NotificationService.shared
        let database: Database
        do {
            try Paths.ensureDirectories()
            database = try Database(url: Paths.dbFile)
        } catch {
            fatalError("Failed to open nexus.db at \(Paths.dbFile.path): \(error)")
        }
        let config = ConfigService(database: database)
        let pomodoroRepository = PomodoroRepository(database: database)
        let trackerRepository = TrackerRepository(database: database)
        let uploaderRepository = UploaderRepository(database: database)
        self.config = config
        self.database = database
        self.notifier = notifier
        self.pomodoroRepository = pomodoroRepository
        self.trackerRepository = trackerRepository
        self.uploaderRepository = uploaderRepository
        self.pomodoro = PomodoroService(repository: pomodoroRepository, config: config, notifier: notifier)
        self.tracker = TrackerService(repository: trackerRepository, config: config, notifier: notifier)
        self.uploader = UploaderService(repository: uploaderRepository, config: config)
        self.memory = MemoryWatchService(config: config, notifier: notifier)
        self.mainWindow = MainWindowController()
        self.palette = PaletteController()
        self.sync = SyncCoordinator(database: database, config: config) {
            await pomodoroRepository.refresh()
            await trackerRepository.reload()
        }
    }

    /// Initial async work that needs `await` — called from AppDelegate.applicationDidFinishLaunching.
    func bootstrap() async {
        // Wire the singletons that own AppEnvironment-back-references FIRST,
        // before any `await`. SwiftUI may dispatch system-level commands
        // (e.g. macOS's "Show Settings" → SettingsTrampoline → mainWindow.show())
        // as soon as the app finishes launching — that can fire before the
        // bootstrap awaits return, so anything those code paths touch must
        // be ready synchronously up front.
        mainWindow.attach(environment: self)
        palette.attach(environment: self)

        config.bootstrap()
        if Paths.isLab {
            await pomodoroRepository.refresh()
            pomodoro.hydrate()
            Log.app.info("Lab ready without background services, sync, URL handler or global shortcut")
            return
        }
        notifier.setup()

        await pomodoroRepository.refresh()
        pomodoro.hydrate()

        await trackerRepository.bootstrap()
        await tracker.bootstrap()
        await uploader.bootstrap()
        memory.bootstrap()

        // Register palette + URL-scheme commands. Order doesn't matter; each
        // call is idempotent (registry replaces by id).
        PomodoroCommands.register(service: pomodoro)
        TrackerCommands.register(service: tracker, mainWindow: mainWindow)
        UploaderCommands.register(service: uploader, mainWindow: mainWindow)
        WindowCommands.register(mainWindow: mainWindow)
        AppCommands.register()

        // URL scheme handler — listens for `nexus://command/<id>` from
        // Shortcuts.app, terminal `open`, Raycast Quicklink, etc.
        URLSchemeHandler.shared.install()

        // Global hotkey for the palette. Re-bound below on config change.
        installHotkey(config.config.hotkey.palette)
        // Re-install on config.hotkey.palette change. `$config` emits before the
        // property is set, so use the emitted value, not `config.config`.
        config.$config
            .map(\.hotkey.palette)
            .removeDuplicates()
            .dropFirst()  // skip initial value (already installed above)
            .sink { [weak self] combo in self?.installHotkey(combo) }
            .store(in: &cancellables)

        sync.start()

        Log.app.info("Bootstrap complete")
    }

    private func installHotkey(_ combo: String) {
        HotKey.shared.set(combo: combo) { [weak self] in
            self?.palette.toggle()
        }
    }

    private var cancellables: Set<AnyCancellable> = []

    /// Final flush before terminate.
    func shutdown() async {
        // SQLite WAL is already durable on each commit; nothing to flush.
        await tracker.shutdown()
        memory.shutdown()
        Log.app.info("Shutdown complete")
    }
}
