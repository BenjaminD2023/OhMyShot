import AppKit
import OMSCore

@MainActor
final class OverlayPanelLifecycle {
    typealias Sleep = @MainActor (Duration) async throws -> Void
    typealias CurrentDisplays = @MainActor () -> [DisplayInfo]
    typealias IsActive = @MainActor () -> Bool
    typealias RefreshPanels = @MainActor (Set<CGDirectDisplayID>) -> Void
    typealias ActiveSpaceChange = @MainActor () -> Void

    private let notificationCenter: NotificationCenter
    private let delay: Duration
    private let sleep: Sleep
    private let currentDisplays: CurrentDisplays
    private let isActive: IsActive
    private let refreshPanels: RefreshPanels
    private let activeSpaceChange: ActiveSpaceChange
    private var spaceObserver: (any NSObjectProtocol)?
    private var refreshTask: Task<Void, Never>?
    private var scheduledRefreshID: UUID?
    private(set) var invalidatedDisplayIDs: Set<CGDirectDisplayID> = []
    private(set) var revision: UInt64 = 0
    #if DEBUG
    private(set) var completedRefreshTaskCount = 0
    #endif

    var hasScheduledRefresh: Bool { refreshTask != nil }

    init(
        notificationCenter: NotificationCenter,
        delay: Duration,
        sleep: @escaping Sleep,
        currentDisplays: @escaping CurrentDisplays,
        isActive: @escaping IsActive,
        refreshPanels: @escaping RefreshPanels,
        activeSpaceChange: @escaping ActiveSpaceChange
    ) {
        self.notificationCenter = notificationCenter
        self.delay = delay
        self.sleep = sleep
        self.currentDisplays = currentDisplays
        self.isActive = isActive
        self.refreshPanels = refreshPanels
        self.activeSpaceChange = activeSpaceChange
        spaceObserver = notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.activeSpaceDidChange() }
        }
    }

    isolated deinit {
        refreshTask?.cancel()
        if let spaceObserver { notificationCenter.removeObserver(spaceObserver) }
    }

    func prepare() {
        cancelScheduledRefresh()
        let displayIDs = currentDisplays().map(\.id)
        guard !isActive() else {
            invalidate(displays: displayIDs)
            return
        }
        refreshPanels(invalidatedDisplayIDs, revision: revision)
    }

    func invalidate(displays: [CGDirectDisplayID]) {
        revision &+= 1
        invalidatedDisplayIDs.formUnion(displays)
    }

    private func didRefresh(revision refreshedRevision: UInt64) {
        guard revision == refreshedRevision else { return }
        invalidatedDisplayIDs.removeAll()
    }

    private func cancelScheduledRefresh() {
        refreshTask?.cancel()
        refreshTask = nil
        scheduledRefreshID = nil
    }

    private func activeSpaceDidChange() {
        invalidate(displays: currentDisplays().map(\.id))
        guard !isActive() else {
            activeSpaceChange()
            return
        }
        scheduleRefresh()
    }

    func sessionDidEnd() {
        scheduleRefresh()
    }

    private func refreshPanels(_ displayIDs: Set<CGDirectDisplayID>, revision: UInt64) {
        refreshPanels(displayIDs)
        didRefresh(revision: revision)
    }

    private func scheduleRefresh() {
        guard !isActive(), !invalidatedDisplayIDs.isEmpty else { return }
        cancelScheduledRefresh()
        let refreshID = UUID()
        scheduledRefreshID = refreshID
        let delay = delay
        let sleep = sleep
        refreshTask = Task { @MainActor [weak self] in
            defer {
                #if DEBUG
                self?.completedRefreshTaskCount += 1
                #endif
            }
            do {
                try await sleep(delay)
            } catch {
                return
            }
            guard !Task.isCancelled, let self, self.scheduledRefreshID == refreshID else { return }
            self.refreshTask = nil
            self.scheduledRefreshID = nil
            guard !self.isActive() else { return }
            self.refreshPanels(self.invalidatedDisplayIDs, revision: self.revision)
        }
    }
}
