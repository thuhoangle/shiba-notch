import Foundation
import Synchronization
import Testing

@testable import NotchCore

private let input = #"""
    {"session_id":"abc","rate_limits":{"five_hour":{"used_percentage":12,"resets_at":1900000000}}}
    """#

private enum TeeScript {
    static let url = HookScript.url.deletingLastPathComponent()
        .appendingPathComponent("statusline-tee.sh")

    static func run(_ arguments: [String], stdin: String, home: URL) async throws
        -> HookScript.Result
    {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(with: Result {
                    let process = Process()
                    process.executableURL = url
                    process.arguments = arguments
                    process.currentDirectoryURL = home
                    process.environment = ["HOME": ".", "PATH": "/usr/bin:/bin"]
                    let stdinPipe = Pipe()
                    let stdoutPipe = Pipe()
                    process.standardInput = stdinPipe
                    process.standardOutput = stdoutPipe
                    try process.run()
                    stdinPipe.fileHandleForWriting.write(Data(stdin.utf8))
                    try stdinPipe.fileHandleForWriting.close()
                    let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    return HookScript.Result(
                        status: process.terminationStatus,
                        stdout: String(decoding: data, as: UTF8.self)
                    )
                })
            }
        }
    }

    /// A stand-in for shiba's statusLine command: prints its arguments, then its stdin.
    static func fakeOriginal(in directory: URL) throws -> URL {
        let script = directory.appendingPathComponent("original.sh")
        try Data("#!/bin/sh\nprintf '[%s]' \"$@\"\ncat\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }
}

@Suite struct StatuslineTeeTests {
    @Test func forwardsTheInputAndPrintsTheOriginalOutputUnchanged() async throws {
        let directory = RolloutFixtures.temporaryDirectory()
        let socket = directory.appendingPathComponent("n.sock")
        let received = Mutex<[PlanLimits]>([])
        let server = HookServer(
            socketURL: socket,
            broker: ApprovalBroker(),
            approvalWindow: .seconds(30),
            onEvent: { _ in },
            onStatusline: { limits in received.withLock { $0.append(limits) } },
            snapshot: { Data() }
        )
        try server.start()
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: directory)
        }
        let home = try HookScript.home(linkingTo: socket.path, in: directory)
        let original = try TeeScript.fakeOriginal(in: directory)

        let result = try await TeeScript.run(
            [original.path, "a b", "c"],
            stdin: input + "\n",
            home: home
        )

        #expect(result == HookScript.Result(status: 0, stdout: "[a b][c]" + input + "\n"))
        try await HookFixtures.waitUntil { received.withLock { !$0.isEmpty } }
        let limits = try #require(received.withLock { $0.first })
        #expect(limits.fiveHour?.usedPercent == 12)
        #expect(limits.fiveHour?.resetsAt == Date(timeIntervalSince1970: 1_900_000_000))
    }

    @Test func closedAppLeavesTheStatusLineAsIs() async throws {
        let directory = RolloutFixtures.temporaryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = try TeeScript.fakeOriginal(in: directory)

        let result = try await TeeScript.run([original.path], stdin: input, home: directory)

        #expect(result == HookScript.Result(status: 0, stdout: "[]" + input))
    }

    @Test func originalExitStatusPassesThrough() async throws {
        let directory = RolloutFixtures.temporaryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let result = try await TeeScript.run(["/usr/bin/false"], stdin: input, home: directory)
        #expect(result.status == 1)
    }

    @Test func withoutAnOriginalCommandItPrintsNothing() async throws {
        let directory = RolloutFixtures.temporaryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let result = try await TeeScript.run([], stdin: input, home: directory)
        #expect(result == HookScript.Result(status: 0, stdout: ""))
    }
}

final class StatuslineReceived: Sendable {
    let items = Mutex<[PlanLimits]>([])
}

@Suite struct StatuslineRouteTests {
    func server(_ received: StatuslineReceived) -> HookServer {
        HookServer(
            socketURL: URL(fileURLWithPath: "/unused"),
            broker: ApprovalBroker(),
            approvalWindow: .seconds(30),
            onEvent: { _ in },
            onStatusline: { limits in received.items.withLock { $0.append(limits) } },
            snapshot: { Data() }
        )
    }

    func post(_ body: String) -> HTTPRequest {
        HTTPRequest(method: "POST", path: "/statusline", headers: [:], body: Data(body.utf8))
    }

    @Test func validInputReachesTheHandler() async {
        let received = StatuslineReceived()
        let response = await server(received).route(post(input))
        #expect(response.status == 200)
        #expect(received.items.withLock { $0.count } == 1)
    }

    @Test func inputWithoutLimitsIsAcceptedAndIgnored() async {
        let received = StatuslineReceived()
        let response = await server(received).route(post(#"{"session_id":"a"}"#))
        #expect(response.status == 200)
        #expect(received.items.withLock { $0.isEmpty })
    }

    @Test func invalidJSONIsABadRequest() async {
        let received = StatuslineReceived()
        let response = await server(received).route(post("nope"))
        #expect(response.status == 400)
        #expect(received.items.withLock { $0.isEmpty })
    }
}
