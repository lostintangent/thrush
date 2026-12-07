import AppKit
import Thrush
import UserNotifications

/// How a terminal asks for attention as its program rings the bell, posts a notification or ends a long command: the
/// alert sound, its tab's mark, a notification and the Dock icon's badge. What happens depends on whether its split is
/// in front of a person, and for the bell, on whether Thrush is the active app.
@MainActor final class Notifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifications()

    /// How long a command runs before its end is worth a notification.
    static let longCommand = Duration.seconds(10)

    /// What a notification is about. A split's newer notification of a kind replaces the last.
    private enum Kind: String, CaseIterable {
        case bell, notification, command
    }

    /// The system's notification center, which only an app's bundle has, so tests never reach it.
    private let center: UNUserNotificationCenter? = Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil
    /// The workspace whose tabs name the splits, from launch.
    private var workspace: Workspace?
    /// The center's work so far. Each piece waits for the one before, so a notification that's replaced or removed never
    /// lands after the change.
    private var work: Task<Void, Never>?
    private var lastBeep: ContinuousClock.Instant?

    /// Takes the clicks on notifications and keeps the Dock icon's badge, from launch.
    func start() {
        workspace = Workspace.shared
        center?.delegate = self
        let restart = UNNotificationAction(identifier: Self.restart, title: "Restart")
        center?.setNotificationCategories([UNNotificationCategory(identifier: Self.update, actions: [restart],
                                                                  intentIdentifiers: [])])
        Task {
            let counts = Observations { Workspace.shared.windows.reduce(0) { $0 + $1.tabs.count { $0.mark != nil } } }
            for await count in counts { NSApp.dockTile.badgeLabel = count > 0 ? String(count) : nil }
        }
    }

    /// Hears a terminal's bell, its program's notifications and its commands.
    func listen(to split: Split) {
        guard case .terminal(let client) = split.content else { return }
        client.onBell = { [weak split] in if let split { self.ring(in: split) } }
        client.onNotification = { [weak split] notification in if let split { self.post(notification, from: split) } }
        client.onCommandStart = { [weak split] in if let split { split.command = (.now, split.title) } }
        client.onCommandEnd = { [weak split] status in if let split { self.endCommand(in: split, status: status) } }
    }

    func ring(in split: Split) {
        guard !split.isClosed else { return }
        let isActive = NSApplication.shared.isActive
        // The quick terminal's sheet is in front while another app is active.
        if isActive || split.isInFront { beep() }
        guard !split.isInFront else { return }
        split.mark = max(split.mark ?? .bell, .bell)
        if !isActive { send(.bell, from: split, title: tabTitle(of: split) ?? split.title, body: "Bell") }
    }

    func post(_ notification: TerminalNotification, from split: Split) {
        guard !split.isInFront, !split.isClosed else { return }
        split.mark = max(split.mark ?? .bell, .bell)
        let title = notification.title, name = tabTitle(of: split) ?? split.title
        send(.notification, from: split, title: title.isEmpty ? name : title, subtitle: title.isEmpty ? "" : name,
             body: notification.body)
    }

    /// A split's command ended. A client that attached while it ran never heard it start, so its length is unknown.
    func endCommand(in split: Split, status: Int32?, at now: ContinuousClock.Instant = .now) {
        let command = split.command
        split.command = nil
        let duration = command.map { now - $0.start }
        guard !split.isInFront, !split.isClosed,
              let mark = Self.mark(afterRunning: duration, status: status) else { return }
        split.mark = max(split.mark ?? mark, mark)
        guard let command, let duration, duration >= Self.longCommand else { return }
        send(.command, from: split, title: tabTitle(of: split) ?? command.title,
             body: Self.summary(afterRunning: duration, status: status))
    }

    /// The title a person gave a split's tab, which its notifications go by in place of the split's own.
    private func tabTitle(of split: Split) -> String? {
        workspace?.tab(of: split)?.title
    }

    /// Says an update is ready, once for each version, with a Restart button.
    func announce(update version: String) {
        guard UserDefaults.standard.string(forKey: Self.announced) != version else { return }
        UserDefaults.standard.set(version, forKey: Self.announced)
        perform { center in
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = "Thrush \(version) is ready"
            content.body = "It installs when you quit. Restart now and every terminal keeps running."
            content.categoryIdentifier = Self.update
            try? await center.add(UNNotificationRequest(identifier: Self.update, content: content, trigger: nil))
        }
    }

    /// Takes a split's notifications out of Notification Center as it comes in front or closes.
    func remove(from split: Split) {
        let identifiers = Kind.allCases.map { Self.identifier(of: split.id, $0) }
        perform { center in center.removeDeliveredNotifications(withIdentifiers: identifiers) }
    }

    // MARK: Rules

    /// Whether a command failed: it ended with a status other than 0, and other than the 130 of a ⌃C.
    static func fails(_ status: Int32?) -> Bool {
        guard let status else { return false }
        return status != 0 && status != 130
    }

    /// The mark a command leaves in a split nobody was looking at: Failed for any failure, and Finished for one that
    /// ran for 10 s or more.
    static func mark(afterRunning duration: Duration?, status: Int32?) -> Split.Mark? {
        if fails(status) { return .failed }
        if let duration, duration >= longCommand { return .finished }
        return nil
    }

    /// What a long command's notification says, such as "Finished in 2 min 14 s".
    static func summary(afterRunning duration: Duration, status: Int32?) -> String {
        guard let status, fails(status) else { return "Finished in \(text(duration))" }
        return "Failed with exit status \(status) after \(text(duration))"
    }

    /// A length of time as a person reads it: "14 s", "2 min 14 s" or "1 h 3 min".
    static func text(_ duration: Duration) -> String {
        let seconds = Int(duration.components.seconds)
        let (hours, minutes) = (seconds / 3600, seconds / 60 % 60)
        if hours > 0 { return minutes > 0 ? "\(hours) h \(minutes) min" : "\(hours) h" }
        if minutes > 0 { return seconds % 60 > 0 ? "\(minutes) min \(seconds % 60) s" : "\(minutes) min" }
        return "\(seconds) s"
    }

    // MARK: Effects

    /// The system's alert sound, at most once a second.
    private func beep() {
        let now = ContinuousClock.now
        if let lastBeep, now - lastBeep < .seconds(1) { return }
        lastBeep = now
        NSSound.beep()
    }

    private static func identifier(of split: UUID, _ kind: Kind) -> String { "\(split) \(kind.rawValue)" }

    /// An update's notification and its Restart button, and the default that keeps the last version announced.
    private static let update = "update"
    private static let restart = "restart"
    private static let announced = "announcedUpdate"

    /// Sends a notification in the split's thread. The first one asks for permission, and the rest hear the answer at
    /// once.
    private func send(_ kind: Kind, from split: Split, title: String, subtitle: String = "", body: String) {
        let identifier = Self.identifier(of: split.id, kind)
        let thread = split.id.uuidString
        perform { center in
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.subtitle = subtitle
            content.body = body
            content.sound = .default
            content.threadIdentifier = thread
            try? await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
        }
    }

    private func perform(_ next: @escaping @MainActor (UNUserNotificationCenter) async -> Void) {
        guard let center else { return }
        let previous = work
        work = Task {
            await previous?.value
            await next(center)
        }
    }

    // MARK: UNUserNotificationCenterDelegate

    /// Shows a notification while Thrush is active too, since its split is somewhere else.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    /// A click brings the split in front, and an update's Restart restarts to update.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let thread = response.notification.request.content.threadIdentifier
        let action = response.actionIdentifier
        await MainActor.run {
            if action == Self.restart { return Updater.shared.restart() }
            let workspace = Workspace.shared
            if let id = UUID(uuidString: thread), let split = workspace.split(id) {
                workspace.show(split)
            } else {
                NSApp.activate()
            }
        }
    }
}
