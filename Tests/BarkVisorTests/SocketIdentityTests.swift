import Foundation
import Testing
@testable import BarkVisorCore

struct SocketIdentityTests {
    private static let first = "11111111-1111-4111-8111-111111111111"
    private static let second = "11111111-1111-4222-8222-222222222222"

    @Test func `equal prefixes still get distinct endpoints`() {
        let left = VMSockets(vmID: Self.first)
        let right = VMSockets(vmID: Self.second)
        #expect(left.qmp.path != right.qmp.path)
        #expect(left.owned(by: Self.first))
        #expect(!left.owned(by: Self.second))
        #expect(right.owned(by: Self.second))
        let reconstructed = VMSockets(qmpSocketPath: left.qmp.path)
        #expect(reconstructed?.qmp.path == left.qmp.path)
        #expect(reconstructed?.owned(by: Self.first) == true)
        #expect(reconstructed?.owned(by: Self.second) == false)
    }

    @Test func `IDs that differ by case or punctuation get distinct endpoints`() {
        let ids = [
            "app-a", "appa", "AppA", "app_a", "app.a",
            Self.first, Self.first.replacingOccurrences(of: "-", with: ""),
            "abcdefab-1111-4111-8111-111111111111", "ABCDEFAB-1111-4111-8111-111111111111",
        ]
        #expect(Set(ids.map(VMSockets.endpointToken(vmID:))).count == ids.count)
    }

    @Test func `endpoint names keep a fixed length and safe characters`() {
        for id in [Self.first, "a", "web.server_01", String(repeating: "é", count: 128)] {
            let token = VMSockets.endpointToken(vmID: id)
            #expect(token.count == 32)
            #expect(token.allSatisfy { $0.isASCII && $0.isHexDigit })
        }
    }

    @Test func `sockets of a process started by an older release still belong to it`() throws {
        for id in [Self.first, "web", "a-much-longer-name"] {
            let path = Config.socketDir.appendingPathComponent("\(id.prefix(12))-qmp.sock").path
            let legacy = try #require(VMSockets(qmpSocketPath: path))
            #expect(legacy.isManaged)
            #expect(legacy.owned(by: id))
            #expect(!legacy.owned(by: "another-workload"))
        }
    }

    @Test func `only names BarkVisor chose are held to the scheme`() throws {
        let outside = try #require(VMSockets(qmpSocketPath: "/somewhere/else/chosen-by-hand-qmp.sock"))
        #expect(!outside.isManaged)
        #expect(VMSockets(vmID: "web").isManaged)
    }
}
