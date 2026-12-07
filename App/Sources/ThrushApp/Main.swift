import ThrushHost

/// The app's executable runs as the app, as its server, or as the supervisor of one of the server's shells.
@main
enum Main {
    @MainActor static func main() {
        TerminalHost.runShellIfLaunched()
        if CommandLine.arguments.contains(Server.argument) {
            Server.serve()
        } else {
            MotionRun.installIfRequested()
            ThrushApp.main()
        }
    }
}
