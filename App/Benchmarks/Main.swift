import ThrushApp
import ThrushServer

/// The app with its benchmark runs as the app does, and plays the motion or launch run its arguments ask for.
@main
enum Main {
    @MainActor static func main() {
        TerminalServer.runShellIfLaunched()
        if CommandLine.arguments.contains(Server.argument) {
            Server.serve()
        } else {
            MotionRun.installIfRequested()
            ThrushApp.main()
        }
    }
}
