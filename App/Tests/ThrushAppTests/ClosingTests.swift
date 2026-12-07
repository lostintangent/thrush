import Testing
@testable import ThrushApp

@MainActor struct ClosingTests {
    @Test func theSheetNamesUpToThreeProgramsAndCountsTheRest() {
        #expect(WindowController.running(["vim"]) == "vim is still running.")
        #expect(WindowController.running(["vim", "vite"]) == "vim and vite are still running.")
        #expect(WindowController.running(["vim", "npm", "node"]) == "vim, npm and node are still running.")
        #expect(WindowController.running(["vim", "npm", "node", "codex"])
                    == "vim, npm and 2 other programs are still running.")
    }
}
