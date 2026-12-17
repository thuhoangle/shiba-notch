import Darwin
import Foundation
import Network
import Synchronization

public enum HookServerError: Error, Equatable, CustomStringConvertible {
    case anotherInstanceRunning(path: String)
    case notASocket(path: String)
    case pathTooLong(path: String)
    case fileSystem(operation: String, path: String, reason: String)
    case listenerFailed(path: String, reason: String)

    static func posix(_ operation: String, path: String) -> HookServerError {
        .fileSystem(operation: operation, path: path, reason: String(cString: strerror(errno)))
    }

    public var description: String {
        switch self {
        case .anotherInstanceRunning(let path):
            "Another ShibaNotch is already running and listening on \(path). Quit it first."
        case .notASocket(let path):
            "\(path) exists and is not a socket. Move or delete it, then relaunch ShibaNotch."
        case .pathTooLong(let path):
            "Socket path is longer than the 103-byte Unix limit: \(path)"
        case .fileSystem(let operation, let path, let reason):
            "\(operation) failed for \(path): \(reason)"
        case .listenerFailed(let path, let reason):
            "Could not listen on \(path): \(reason)"
        }
    }
}

/// Minimal HTTP/1.1 server on a Unix domain socket for `hooks/notch-hook.sh`.
/// Routes: POST /event, POST /approval, POST /statusline, GET /state.
public final class HookServer: Sendable {
    public typealias EventHandler = @Sendable (HookEvent) async -> Void
    public typealias StatuslineHandler = @Sendable (PlanLimits) async -> Void
    public typealias SnapshotProvider = @Sendable () async -> Data
    typealias Summarizer = @Sendable (String, JSONValue?) -> String

    private let socketURL: URL
    private let broker: ApprovalBroker
    private let approvalWindow: Duration
    private let onEvent: EventHandler
    private let onStatusline: StatuslineHandler
    private let snapshot: SnapshotProvider
    private let summarize: Summarizer
    private let queue = DispatchQueue(label: "ShibaNotch.HookServer")
    private let listener = Mutex<NWListener?>(nil)
    private let connections = Mutex<[ObjectIdentifier: NWConnection]>([:])
    static let stopGracePeriod: DispatchTimeInterval = .seconds(1)

    public convenience init(
        socketURL: URL,
        broker: ApprovalBroker,
        approvalWindow: Duration,
        onEvent: @escaping EventHandler,
        onStatusline: @escaping StatuslineHandler = { _ in },
        snapshot: @escaping SnapshotProvider
    ) {
        self.init(
            socketURL: socketURL,
            broker: broker,
            approvalWindow: approvalWindow,
            onEvent: onEvent,
            onStatusline: onStatusline,
            snapshot: snapshot,
            summarize: ApprovalFormatter.summary(toolName:toolInput:)
        )
    }

    init(
        socketURL: URL,
        broker: ApprovalBroker,
        approvalWindow: Duration,
        onEvent: @escaping EventHandler,
        onStatusline: @escaping StatuslineHandler = { _ in },
        snapshot: @escaping SnapshotProvider,
        summarize: @escaping Summarizer
    ) {
        self.socketURL = socketURL
        self.broker = broker
        self.approvalWindow = approvalWindow
        self.onEvent = onEvent
        self.onStatusline = onStatusline
        self.snapshot = snapshot
        self.summarize = summarize
    }

    /// Binds the socket and returns once it accepts connections.
    public func start() throws {
        let path = socketURL.path
        try UnixSocketFile.prepare(path: path)
        let newListener = try makeListener(path: path)
        try waitUntilReady(newListener, path: path)
        guard chmod(path, 0o600) == 0 else {
            newListener.cancel()
            throw HookServerError.posix("chmod 0600", path: path)
        }
        listener.withLock { $0 = newListener }
    }

    /// Stops accepting connections and removes the socket file. Waiting approvals are not
    /// answered here: run `ApprovalBroker.cancelAll()` first so their replies (`{}`) are sent
    /// within `stopGracePeriod`. Connections still open after that are closed without a reply,
    /// which `notch-hook.sh` also maps to `{}`.
    public func stop() {
        guard
            let running = listener.withLock({ current in
                defer { current = nil }
                return current
            })
        else { return }
        running.cancel()
        let open = connections.withLock { current in
            defer { current = [:] }
            return Array(current.values)
        }
        unlink(socketURL.path)
        // Replies unblocked by a preceding cancelAll() are still on their way out.
        queue.asyncAfter(deadline: .now() + Self.stopGracePeriod) {
            for connection in open {
                connection.cancel()
            }
        }
    }

    /// The exact stdout JSON Claude Code expects from a PermissionRequest hook.
    public static func hookResponse(for decision: ApprovalDecision) -> Data {
        let prefix = #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":"#
        switch decision {
        case .allow:
            return Data((prefix + #"{"behavior":"allow"}}}"#).utf8)
        case .deny:
            let body = #"{"behavior":"deny","message":"Denied from ShibaNotch"}}}"#
            return Data((prefix + body).utf8)
        case .passthrough:
            return Data("{}".utf8)
        }
    }

    private func makeListener(path: String) throws -> NWListener {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .unix(path: path)
        let newListener: NWListener
        do {
            newListener = try NWListener(using: parameters)
        } catch {
            throw HookServerError.listenerFailed(path: path, reason: "\(error)")
        }
        newListener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        return newListener
    }

    /// `start()` is synchronous, so block until the listener has bound (or failed) before chmod.
    private func waitUntilReady(_ newListener: NWListener, path: String) throws {
        let outcome = Mutex<NWListener.State?>(nil)
        let semaphore = DispatchSemaphore(value: 0)
        newListener.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed, .cancelled:
                let first = outcome.withLock { current in
                    defer { if current == nil { current = state } }
                    return current == nil
                }
                if first { semaphore.signal() }
            default:
                break
            }
        }
        newListener.start(queue: queue)
        guard semaphore.wait(timeout: .now() + 5) == .success else {
            newListener.cancel()
            throw HookServerError.listenerFailed(path: path, reason: "not ready after 5 seconds")
        }
        let state = outcome.withLock { $0 }
        guard case .ready = state else {
            newListener.cancel()
            throw HookServerError.listenerFailed(path: path, reason: "\(String(describing: state))")
        }
    }

    private func accept(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        connections.withLock { $0[key] = connection }
        connection.start(queue: queue)
        Task {
            await self.serve(connection)
            connection.cancel()
            _ = self.connections.withLock { $0.removeValue(forKey: key) }
        }
    }

    private func serve(_ connection: NWConnection) async {
        let response: HTTPResponse
        do {
            let request = try await readRequest(connection)
            let work = Task { await self.route(request) }
            // A hook killed by its timeout closes the socket; cancelling frees its approval early.
            // NWConnection reports a write-side half-close as the same EOF, so clients must keep
            // their write side open until the reply arrives (curl does).
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1) {
                data,
                _,
                done,
                error in
                if error != nil || (done && (data?.isEmpty ?? true)) { work.cancel() }
            }
            response = await work.value
        } catch let error as HTTPParseError {
            response = .error(error.status, error.message)
        } catch {
            // The receive itself failed: the peer is gone, so there is nobody to answer.
            return
        }
        await send(response.serialized(), on: connection)
    }

    private func readRequest(_ connection: NWConnection) async throws -> HTTPRequest {
        var buffer = Data()
        while true {
            let (chunk, done) = try await receive(on: connection)
            buffer.append(chunk)
            if case .complete(let request) = try HTTPRequestParser.parse(buffer) {
                return request
            }
            if done {
                throw HTTPParseError(status: 400, message: "connection closed before request ended")
            }
        }
    }

    private func receive(on connection: NWConnection) async throws -> (Data, Bool) {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
                data,
                _,
                done,
                error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: (data ?? Data(), done))
                }
            }
        }
    }

    private func send(_ data: Data, on connection: NWConnection) async {
        await withCheckedContinuation { continuation in
            connection.send(
                content: data,
                isComplete: true,
                completion: .contentProcessed { _ in
                    // The peer may already be gone (hook timed out); there is no one left to tell.
                    continuation.resume()
                }
            )
        }
    }

    func route(_ request: HTTPRequest) async -> HTTPResponse {
        switch (request.method, request.path) {
        case ("POST", "/event"):
            return await handleEvent(request.body)
        case ("POST", "/approval"):
            return await handleApproval(request.body)
        case ("POST", "/statusline"):
            return await handleStatusline(request.body)
        case ("GET", "/state"):
            return .json(200, await snapshot())
        default:
            return .error(404, "no route for \(request.method) \(request.path)")
        }
    }

    private func handleEvent(_ body: Data) async -> HTTPResponse {
        let event: HookEvent
        do {
            event = try HookEvent.decode(body)
        } catch {
            return .error(400, "invalid hook event JSON: \(error)")
        }
        await onEvent(event)
        return .json(200, Data("{}".utf8))
    }

    private func handleApproval(_ body: Data) async -> HTTPResponse {
        let event: HookEvent
        do {
            event = try HookEvent.decode(body)
        } catch {
            return .error(400, "invalid hook event JSON: \(error)")
        }
        guard let toolName = event.toolName else {
            return .error(400, "approval event has no tool_name")
        }
        await onEvent(event)
        let now = Date()
        let window =
            TimeInterval(approvalWindow.components.seconds)
            + TimeInterval(approvalWindow.components.attoseconds) / 1e18
        let approval = PendingApproval(
            id: UUID(),
            sessionId: event.sessionId,
            cwd: event.cwd,
            toolName: toolName,
            summary: summarize(toolName, event.toolInput),
            createdAt: now,
            deadline: now.addingTimeInterval(window)
        )
        let decision = await broker.request(approval)
        return .json(200, Self.hookResponse(for: decision))
    }

    /// `hooks/statusline-tee.sh` posts Claude Code's statusLine input here. Input without
    /// `rate_limits` (API-key users, before the first response) is accepted and ignored.
    private func handleStatusline(_ body: Data) async -> HTTPResponse {
        let limits: PlanLimits?
        do {
            limits = try ClaudeStatusline.planLimits(from: body, now: Date())
        } catch {
            return .error(400, "invalid statusLine JSON: \(error)")
        }
        if let limits { await onStatusline(limits) }
        return .json(200, Data("{}".utf8))
    }
}

/// Clears the way for `bind`: a socket path must not exist, but only a dead socket may be removed.
enum UnixSocketFile {
    static let maxPathBytes = 103

    static func prepare(path: String) throws {
        guard path.utf8.count <= maxPathBytes else {
            throw HookServerError.pathTooLong(path: path)
        }
        let directory = (path as NSString).deletingLastPathComponent
        do {
            try FileManager.default.createDirectory(
                atPath: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? Error
            throw HookServerError.fileSystem(
                operation: "mkdir",
                path: directory,
                reason: (underlying ?? error).localizedDescription
            )
        }
        // createDirectory applies the mode only to directories it creates.
        guard chmod(directory, 0o700) == 0 else {
            throw HookServerError.posix("chmod 0700", path: directory)
        }
        var info = stat()
        guard lstat(path, &info) == 0 else {
            if errno == ENOENT { return }
            throw HookServerError.posix("lstat", path: path)
        }
        guard info.st_mode & S_IFMT == S_IFSOCK else {
            throw HookServerError.notASocket(path: path)
        }
        if try isLive(path: path) {
            throw HookServerError.anotherInstanceRunning(path: path)
        }
        guard unlink(path) == 0 else {
            throw HookServerError.posix("unlink stale socket", path: path)
        }
    }

    /// A socket file with no listener behind it refuses connections; that is the "stale" signal.
    static func isLive(path: String) throws -> Bool {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            throw HookServerError.posix("socket", path: path)
        }
        defer { close(descriptor) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: path.utf8)
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, size)
            }
        }
        if result == 0 { return true }
        if errno == ECONNREFUSED || errno == ENOENT { return false }
        throw HookServerError.posix("connect probe", path: path)
    }
}
