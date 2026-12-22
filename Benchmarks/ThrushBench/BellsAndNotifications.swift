import ThrushCore

extension StreamTiming {
    /// A build streams its log, rings the bell after every eighth step and posts a notification after every 64th, with
    /// OSC 9 and OSC 777 by turns. The client reads what each write rang and posted before the next. Every bell and
    /// notification must reach the app in order.
    static func bellsAndNotifications() throws -> StreamTiming {
        var log = "", bells = 0, expected: [TerminalNotification] = []
        for step in 1...20_000 {
            log += "\u{1b}[1;32m   Compiling\u{1b}[0m module\(step) v0.\(step % 10).0 (/work/build/module\(step))\r\n"
            if step % 8 == 0 {
                log += "\u{7}"
                bells += 1
            }
            if step % 64 == 0 {
                let notification = TerminalNotification(title: step % 128 == 0 ? "" : "Build", body: "Built module\(step)")
                log += notification.title.isEmpty ? "\u{1b}]9;\(notification.body)\u{7}"
                    : "\u{1b}]777;notify;\(notification.title);\(notification.body)\u{1b}\\"
                expected.append(notification)
            }
        }
        return try StreamTiming("Bell, notification", output: Array(log.utf8),
                                reads: (bells: 0, notifications: [TerminalNotification]())) {
            $1.bells += $0.events.bells
            $1.notifications += $0.events.notifications
        } check: { terminal, reads in
            guard reads.bells == bells, reads.notifications.count == expected.count,
                  zip(reads.notifications, expected).allSatisfy({ $0.title == $1.title && $0.body == $1.body }),
                  terminal.text(inRow: terminal.size.rows - 2).hasSuffix("(/work/build/module20000)") else {
                throw BenchmarkError("Every bell and notification in the build log must reach the app in order.")
            }
        }
    }
}
