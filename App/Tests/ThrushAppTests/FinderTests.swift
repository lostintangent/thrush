import Foundation
import Testing
@testable import ThrushApp

/// What Finder and the Dock hand Thrush opens a tab only when it's a folder a person opens.
@MainActor struct FinderTests {
    @Test func onlyAFolderOrALinkToOneOpensATab() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "thrush-folders-\(UUID().uuidString)",
                                                      directoryHint: .isDirectory)
        defer { try? files.removeItem(at: root) }
        let folder = root.appending(path: "project", directoryHint: .isDirectory)
        let package = root.appending(path: "Tool.app", directoryHint: .isDirectory)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try files.createDirectory(at: package.appending(path: "Contents"), withIntermediateDirectories: true)
        let script = root.appending(path: "run-me.command")
        try "#!/bin/sh\n".write(to: script, atomically: true, encoding: .utf8)
        let linkedFolder = root.appending(path: "linked")
        try files.createSymbolicLink(at: linkedFolder, withDestinationURL: folder)
        let linkedScript = root.appending(path: "linked.command")
        try files.createSymbolicLink(at: linkedScript, withDestinationURL: script)

        #expect(AppDelegate.isFolder(folder) && AppDelegate.isFolder(linkedFolder))
        #expect(!AppDelegate.isFolder(script) && !AppDelegate.isFolder(linkedScript), "A script is never opened.")
        #expect(!AppDelegate.isFolder(package), "A package is a file to a person.")
        #expect(!AppDelegate.isFolder(root.appending(path: "missing")))
    }
}
