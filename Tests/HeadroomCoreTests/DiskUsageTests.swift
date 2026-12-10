import Darwin
import Foundation
import Testing
@testable import HeadroomCore

@Suite struct DiskUsageTests {
    @Test func countsOnlyWhatDeletingWouldFree() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("headroom-du-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let inside = root.appendingPathComponent("inside")
        try FileManager.default.createDirectory(at: inside.appendingPathComponent("nested"), withIntermediateDirectories: true)
        let mb = 1_048_576
        let data = Data((0..<mb).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
        func path(_ relative: String) -> String { root.appendingPathComponent(relative).path }

        try data.write(to: URL(fileURLWithPath: path("inside/plain.bin")))
        // Both links inside: deleting the folder frees it, once.
        try data.write(to: URL(fileURLWithPath: path("inside/nested/twice.bin")))
        #expect(link(path("inside/nested/twice.bin"), path("inside/twice-link.bin")) == 0)
        // One link outside, like pnpm's store: the data survives.
        try data.write(to: URL(fileURLWithPath: path("outside.bin")))
        #expect(link(path("outside.bin"), path("inside/escaped.bin")) == 0)
        // A clone shares its blocks with the original outside.
        #expect(clonefile(path("outside.bin"), path("inside/clone.bin"), 0) == 0)
        #expect(symlink("/", path("inside/loop")) == 0)

        let size = DiskUsage.measure(inside.path)
        #expect(size.files == 6)
        #expect(size.allocated >= UInt64(4 * mb) && size.allocated < UInt64(4 * mb + 64 * 1_024))
        #expect(size.reclaimable >= UInt64(2 * mb) && size.reclaimable < UInt64(2 * mb + 64 * 1_024))
    }

    @Test func skipsPnpmStoreLinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("headroom-pnpm-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("node_modules/.pnpm/left-pad@1.0.0/node_modules/left-pad")
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 1_048_576).write(to: store.appendingPathComponent("index.js"))
        try Data(repeating: 7, count: 4_096).write(to: root.appendingPathComponent("node_modules/.modules.yaml"))
        // A `.pnpm` folder elsewhere is just a folder.
        let other = root.appendingPathComponent("src/.pnpm")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 1_048_576).write(to: other.appendingPathComponent("data.bin"))

        let modules = DiskUsage.measure(root.appendingPathComponent("node_modules").path)
        #expect(modules.files == 1)
        #expect(modules.reclaimable < 64 * 1_024)
        #expect(DiskUsage.measure(root.path).reclaimable >= 1_048_576)
    }

    @Test func missingFolderIsEmpty() {
        #expect(DiskUsage.measure("/nonexistent/headroom") == DiskUsage.Size())
    }
}
