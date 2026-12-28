import Foundation
import Synchronization

public protocol CommandRunner: Sendable {
    func run(_ executable: String, _ arguments: [String]) async throws -> Data
}

public enum ProcessRunnerError: LocalizedError, Equatable {
    case launchFailed(command: String, reason: String)
    /// `stdout` is kept for tools that print a usable result and still exit non-zero (du).
    case nonZeroExit(command: String, code: Int32, stderr: String, stdout: Data = Data())
    case timedOut(command: String, seconds: Double)

    public var errorDescription: String? {
        switch self {
        case let .launchFailed(command, reason):
            return "Could not launch `\(command)`: \(reason)"
        case let .nonZeroExit(command, code, stderr, _):
            let detail = stderr.isEmpty ? "no stderr output" : stderr
            return "`\(command)` exited with code \(code): \(detail)"
        case let .timedOut(command, seconds):
            let limit = String(format: "%g", seconds)
            return "`\(command)` did not finish within \(limit)s and was stopped"
        }
    }
}

public struct ProcessRunner: CommandRunner {
    static let searchPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"

    private let timeout: Duration
    private let qualityOfService: QualityOfService

    public init() {
        self.init(timeout: .seconds(30))
    }

    /// `qualityOfService` applies to the child process; a Task priority does not reach it.
    public init(timeout: Duration, qualityOfService: QualityOfService = .default) {
        self.timeout = timeout
        self.qualityOfService = qualityOfService
    }

    public func run(_ executable: String, _ arguments: [String]) async throws -> Data {
        let command = ([executable] + arguments).joined(separator: " ")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = Self.environment(base: ProcessInfo.processInfo.environment)
        process.standardInput = FileHandle.nullDevice
        // A GUI app starts in `/`, which is read-only; pnpm writes a probe file to its working
        // directory and fails with EROFS there.
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.qualityOfService = qualityOfService
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        let run = RunState()
        let group = DispatchGroup()
        group.enter()
        process.terminationHandler = { finished in
            run.status.withLock { $0 = finished.terminationStatus }
            group.leave()
        }
        do {
            try process.run()
        } catch {
            let reason = error.localizedDescription
            throw ProcessRunnerError.launchFailed(command: command, reason: reason)
        }
        run.adopt(process)
        // Both pipes are drained on their own GCD threads so a child writing more than the 64 KiB
        // pipe buffer to either stream never stalls, and the cooperative pool is never blocked.
        Self.drain(stdout, group: group) { data in run.stdout.withLock { $0 = data } }
        Self.drain(stderr, group: group) { data in run.stderr.withLock { $0 = data } }
        group.notify(queue: .global()) { run.complete(Self.result(of: run, command: command)) }
        // A stalled gh (network, or a grandchild holding the pipe open) must not block the poller
        // forever, so the deadline and cancellation both stop the child and resume at once.
        let parts = timeout.components
        let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
            run.abort(with: ProcessRunnerError.timedOut(command: command, seconds: seconds))
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                run.install(continuation)
            }
        } onCancel: {
            run.abort(with: CancellationError())
        }
    }

    private static func result(of run: RunState, command: String) -> Result<Data, any Error> {
        let code = run.status.withLock { $0 } ?? -1
        guard code == 0 else {
            let message = String(decoding: run.stderr.withLock { $0 }, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(ProcessRunnerError.nonZeroExit(
                command: command, code: code, stderr: message,
                stdout: run.stdout.withLock { $0 }))
        }
        return .success(run.stdout.withLock { $0 })
    }

    static func environment(base: [String: String]) -> [String: String] {
        var environment = base
        let inherited = base["PATH"].map { ":" + $0 } ?? ""
        environment["PATH"] = searchPath + inherited
        // A prompt or pager would keep the pipes open and hang the read forever.
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["GH_PAGER"] = "cat"
        return environment
    }

    private static func drain(
        _ pipe: Pipe, group: DispatchGroup, store: @escaping @Sendable (Data) -> Void
    ) {
        group.enter()
        let handle = pipe.fileHandleForReading
        DispatchQueue.global().async {
            store(handle.readDataToEndOfFile())
            group.leave()
        }
    }
}

/// Resumes the caller exactly once, whichever of exit, timeout or cancellation comes first; the
/// result may arrive before the continuation is installed (e.g. the task was already cancelled).
private final class RunState: Sendable {
    private enum Phase {
        case waiting(CheckedContinuation<Data, any Error>?)
        case resolved(Result<Data, any Error>)
        case done
    }

    let stdout = Mutex(Data())
    let stderr = Mutex(Data())
    let status = Mutex<Int32?>(nil)
    private let phase = Mutex<Phase>(.waiting(nil))
    private let process = Mutex<Process?>(nil)

    func adopt(_ launched: sending Process) {
        process.withLock { $0 = launched }
    }

    func install(_ continuation: CheckedContinuation<Data, any Error>) {
        let pending: Result<Data, any Error>? = phase.withLock { phase in
            guard case let .resolved(result) = phase else {
                phase = .waiting(continuation)
                return nil
            }
            phase = .done
            return result
        }
        if let pending { continuation.resume(with: pending) }
    }

    func complete(_ result: Result<Data, any Error>) {
        let continuation: CheckedContinuation<Data, any Error>? = phase.withLock { phase in
            guard case let .waiting(continuation) = phase else { return nil }
            phase = continuation == nil ? .resolved(result) : .done
            return continuation
        }
        continuation?.resume(with: result)
    }

    func abort(with error: any Error) {
        process.withLock { process in
            if let process, process.isRunning { process.terminate() }
        }
        complete(.failure(error))
    }
}

public struct PRFetchFailure: Sendable, Equatable {
    /// `owner/name` of a watched repo, or the step that failed (e.g. "review-requested search").
    public let source: String
    public let message: String

    public init(source: String, message: String) {
        self.source = source
        self.message = message
    }
}

public enum PRServiceError: LocalizedError, Equatable, CustomStringConvertible {
    /// The authored search is the canary for gh being installed and logged in, so it is fatal.
    case authoredSearchFailed(String)
    /// Some sources failed; `pullRequests` still holds everything that did load.
    case partial(pullRequests: [PullRequest], failures: [PRFetchFailure])

    public var errorDescription: String? {
        switch self {
        case let .authoredSearchFailed(message):
            return "GitHub PR search failed (try `gh auth login`): \(message)"
        case let .partial(_, failures):
            let lines = failures.map { "\($0.source): \($0.message)" }
            return "Some PR sources failed:\n" + lines.joined(separator: "\n")
        }
    }

    /// Keeps `"\(error)"` short: the synthesized form would dump every loaded PR.
    public var description: String { errorDescription ?? "PR fetch failed" }
}

public struct PRService: Sendable {
    static let searchFields = "id,number,title,url,repository,isDraft,updatedAt"
    static let repoFields =
        "number,title,url,isDraft,updatedAt,reviewDecision,mergeStateStatus,statusCheckRollup,"
        + "headRefName"
    // Filtered by GitHub, not here, so drafts and shiba's own PRs never use up the 30 slots.
    static let watchedRepoSearch = "draft:false -author:@me"
    static let ghCandidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]
    static let nodesPerQuery = 100
    // `gh api` sends no preview headers of its own; `mergeStateStatus` sits behind this one.
    static let mergeInfoPreview = "Accept: application/vnd.github.merge-info-preview+json"

    private let runner: any CommandRunner
    private let ghPath: String

    public init(runner: any CommandRunner, ghPath: String) {
        self.runner = runner
        self.ghPath = ghPath
    }

    /// Finder-launched apps get no shell PATH, so look in the usual install spots.
    public static func locateGH() -> String? {
        locateGH(candidates: ghCandidates)
    }

    static func locateGH(candidates: [String]) -> String? {
        candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Open PRs I authored, PRs waiting on my review, and other people's ready PRs in
    /// `watchedRepos`, deduplicated.
    ///
    /// Throws `.authoredSearchFailed` when gh itself is unusable, and `.partial` (carrying every PR
    /// that did load) when any other source fails, so a broken repo is never silently dropped.
    public func fetch(watchedRepos: [String]) async throws -> [PullRequest] {
        async let authoredResult = capture { try await search(qualifier: "--author=@me") }
        async let reviewResult = capture { try await search(qualifier: "--review-requested=@me") }
        async let reviewedResult = capture { try await search(qualifier: "--reviewed-by=@me") }
        async let watchedResults = fetchWatched(watchedRepos)

        let authored: [SearchHit]
        switch await authoredResult {
        case let .success(hits): authored = hits
        case let .failure(error): throw PRServiceError.authoredSearchFailed(Self.describe(error))
        }

        var failures: [PRFetchFailure] = []
        var candidates = authored.map { $0.pullRequest(role: .authored) }
        var nodeIDs = Dictionary(authored.map { ($0.key, $0.nodeID) }) { first, _ in first }
        switch await reviewResult {
        case let .success(hits):
            candidates += hits.map { $0.pullRequest(role: .reviewRequested) }
            nodeIDs.merge(hits.map { ($0.key, $0.nodeID) }) { first, _ in first }
        case let .failure(error):
            failures.append(PRFetchFailure(
                source: "review-requested search", message: Self.describe(error)))
        }
        var reviewed: [SearchHit] = []
        switch await reviewedResult {
        case let .success(hits):
            reviewed = hits
            nodeIDs.merge(hits.map { ($0.key, $0.nodeID) }) { first, _ in first }
        case let .failure(error):
            failures.append(PRFetchFailure(
                source: "reviewed-by search", message: Self.describe(error)))
        }
        for (repo, result) in await watchedResults {
            switch result {
            case let .success(prs): candidates += prs
            case let .failure(error):
                failures.append(PRFetchFailure(source: repo, message: Self.describe(error)))
            }
        }

        var merged = Self.deduplicate(candidates)
        do {
            merged = try await enrich(merged, reviewed: reviewed, nodeIDs: nodeIDs)
        } catch {
            failures.append(PRFetchFailure(source: "CI status", message: Self.describe(error)))
        }
        let sorted = Self.sort(merged)
        guard failures.isEmpty else {
            throw PRServiceError.partial(pullRequests: sorted, failures: failures)
        }
        return sorted
    }

    private func capture<T: Sendable>(
        _ body: @Sendable () async throws -> T
    ) async -> Result<T, any Error> {
        do {
            return .success(try await body())
        } catch {
            return .failure(error)
        }
    }

    private func search(qualifier: String) async throws -> [SearchHit] {
        let data = try await runner.run(ghPath, [
            "search", "prs", qualifier, "--state=open",
            "--json", Self.searchFields, "--limit", "50",
        ])
        return try Self.decoder.decode([SearchHit].self, from: data)
    }

    private func fetchWatched(
        _ repos: [String]
    ) async -> [(String, Result<[PullRequest], any Error>)] {
        await withTaskGroup(of: (String, Result<[PullRequest], any Error>).self) { group in
            for repo in repos {
                group.addTask { (repo, await capture { try await listRepo(repo) }) }
            }
            var results: [(String, Result<[PullRequest], any Error>)] = []
            for await result in group {
                results.append(result)
            }
            return results.sorted { $0.0 < $1.0 }
        }
    }

    private func listRepo(_ repo: String) async throws -> [PullRequest] {
        guard Self.isValidRepo(repo) else {
            throw PRSourceError(message: "`\(repo)` is not an `owner/name` repo")
        }
        let data = try await runner.run(ghPath, [
            "pr", "list", "-R", repo, "--state", "open", "--search", Self.watchedRepoSearch,
            "--json", Self.repoFields, "--limit", "30",
        ])
        let items = try Self.decoder.decode([RepoListItem].self, from: data)
        return items.map { item in
            var pr = item.pullRequest(repo: repo)
            pr.headRefName = item.headRefName ?? ""
            return pr
        }
    }

    // One GraphQL round trip covers up to 100 PRs, versus one gh process per PR.
    private func enrich(
        _ listed: [PullRequest], reviewed: [SearchHit], nodeIDs: [String: String]
    ) async throws -> [PullRequest] {
        let listedIDs = Set(listed.map(\.id))
        let unlisted = reviewed.filter { !listedIDs.contains($0.key) }
        let ids = (listed.map(\.id) + unlisted.map(\.key)).compactMap { nodeIDs[$0] }
        var statuses: [String: NodeStatus] = [:]
        var reviews: [String: ReviewInfo] = [:]
        for start in stride(from: 0, to: ids.count, by: Self.nodesPerQuery) {
            let chunk = Array(ids[start..<min(start + Self.nodesPerQuery, ids.count)])
            let data = try await runner.run(ghPath, [
                "api", "graphql", "-H", Self.mergeInfoPreview,
                "-f", "query=\(Self.enrichmentQuery(nodeIDs: chunk))",
            ])
            for status in try Self.parseEnrichment(data) { statuses[status.id] = status }
            reviews.merge(try Self.parseReviewInfo(data)) { _, new in new }
        }
        let enrichedListed: [PullRequest] = listed.compactMap { pr in
            guard let nodeID = nodeIDs[pr.id] else { return pr }
            return Self.enriched(pr, status: statuses[nodeID], review: reviews[nodeID])
        }
        let dismissed: [PullRequest] = unlisted.compactMap { hit in
            guard reviews[hit.nodeID]?.myReviewState == "DISMISSED" else { return nil }
            return Self.enriched(
                hit.pullRequest(role: .reviewRequested),
                status: statuses[hit.nodeID], review: reviews[hit.nodeID])
        }
        return enrichedListed + dismissed
    }
}

struct PRSourceError: LocalizedError {
    let message: String

    var errorDescription: String? { message }
}

extension PRService {
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    static func describe(_ error: any Error) -> String {
        if let decoding = error as? DecodingError {
            return "unexpected gh output: \(decoding)"
        }
        return error.localizedDescription
    }

    static func isValidRepo(_ repo: String) -> Bool {
        let parts = repo.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        return parts.allSatisfy { part in
            !part.isEmpty && !part.hasPrefix("-")
                && part.unicodeScalars.allSatisfy { allowed.contains($0) }
        }
    }

    static func rank(_ role: PRRole) -> Int {
        switch role {
        case .reviewRequested: return 0
        case .authored: return 1
        case .watchedRepo: return 2
        }
    }

    static func specificity(_ role: PRRole) -> Int {
        switch role {
        case .authored: return 0
        case .reviewRequested: return 1
        case .watchedRepo: return 2
        }
    }

    static func resolvedRole(_ role: PRRole, myReview: String?) -> PRRole? {
        switch (role, myReview) {
        case (.authored, _), (.reviewRequested, _): role
        case (.watchedRepo, "APPROVED"): nil
        case (.watchedRepo, "DISMISSED"): .reviewRequested
        case (.watchedRepo, _): .watchedRepo
        }
    }

    static func enriched(
        _ pr: PullRequest, status: NodeStatus?, review: ReviewInfo?
    ) -> PullRequest? {
        guard let role = resolvedRole(pr.role, myReview: review?.myReviewState) else { return nil }
        var enriched = pr
        enriched.role = role
        guard pr.role != .watchedRepo, let status else { return enriched }
        enriched.ciState = status.checks.ciState
        enriched.checksPassed = status.checks.passed
        enriched.checksTotal = status.checks.total
        enriched.reviewDecision = status.reviewDecision
        enriched.mergeStateStatus = status.mergeStateStatus
        enriched.headSha = status.headSha
        if let review {
            enriched.headRefName = review.headRefName
            enriched.unresolvedThreads = review.unresolvedThreads
        }
        return enriched
    }

    /// Gives PRs whose GraphQL status did not arrive the last one known, so one failed refresh
    /// does not read as "no CI". Watched-repo listings never carry a SHA and stay as they are.
    public static func keepingKnownStatus(
        in fetched: [PullRequest], from previous: [PullRequest]
    ) -> [PullRequest] {
        let known = Dictionary(previous.filter { $0.headSha != nil }.map { ($0.id, $0) }) {
            first, _ in first
        }
        return fetched.map { pr in
            guard pr.headSha == nil, pr.role != .watchedRepo, let last = known[pr.id] else {
                return pr
            }
            var kept = pr
            kept.ciState = last.ciState
            kept.checksPassed = last.checksPassed
            kept.checksTotal = last.checksTotal
            kept.reviewDecision = last.reviewDecision
            kept.mergeStateStatus = last.mergeStateStatus
            kept.headRefName = last.headRefName
            kept.unresolvedThreads = last.unresolvedThreads
            kept.headSha = last.headSha
            return kept
        }
    }

    static func deduplicate(_ prs: [PullRequest]) -> [PullRequest] {
        var byID: [String: PullRequest] = [:]
        for pr in prs {
            if let existing = byID[pr.id], specificity(existing.role) <= specificity(pr.role) {
                continue
            }
            byID[pr.id] = pr
        }
        return Array(byID.values)
    }

    static func sort(_ prs: [PullRequest]) -> [PullRequest] {
        prs.sorted { lhs, rhs in
            if rank(lhs.role) != rank(rhs.role) { return rank(lhs.role) < rank(rhs.role) }
            switch (lhs.updatedAt, rhs.updatedAt) {
            case let (left?, right?) where left != right: return left > right
            case (.some, nil): return true
            case (nil, .some): return false
            default: return lhs.id < rhs.id
            }
        }
    }

    static func enrichmentQuery(nodeIDs: [String]) -> String {
        let literals = nodeIDs.map { id -> String in
            let escaped = id.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\""
        }
        return """
            query { nodes(ids: [\(literals.joined(separator: ","))]) { ... on PullRequest { id \
            headRefName viewerLatestReview { state } \
            reviewThreads(first: 100) { nodes { isResolved } } \
            reviewDecision mergeStateStatus commits(last: 1) { nodes { commit { oid statusCheckRollup { state \
            contexts(first: 100) { totalCount nodes { __typename \
            ... on CheckRun { status conclusion } ... on StatusContext { state } } } } } } } } } }
            """
    }

    static func parseEnrichment(_ data: Data) throws -> [NodeStatus] {
        let response = try decoder.decode(GraphQLResponse.self, from: data)
        guard let nodes = response.data?.nodes else {
            let messages = response.errors?.map(\.message).joined(separator: "; ")
            let reason = messages ?? "response had no data"
            throw PRSourceError(message: "gh api graphql: \(reason)")
        }
        return nodes.compactMap { node in
            guard let node else { return nil }
            let rollup = node.commits?.nodes.last?.commit.statusCheckRollup
            let checks = summarize(
                rollup?.contexts.nodes, rollupState: rollup?.state,
                totalCount: rollup?.contexts.totalCount)
            return NodeStatus(
                id: node.id, checks: checks, reviewDecision: node.reviewDecision.nonEmpty,
                mergeStateStatus: node.mergeStateStatus.nonEmpty,
                headSha: node.commits?.nodes.last?.commit.oid)
        }
    }

    /// Only the first 100 contexts are fetched, so `totalCount` (every check GitHub reports)
    /// sets the total; checks past the first page count as not passed.
    static func summarize(
        _ contexts: [CheckContext]?, rollupState: String? = nil, totalCount: Int? = nil
    ) -> CheckSummary {
        let fetched = contexts ?? []
        let passed = fetched.filter { classify($0) == .passing }.count
        return CheckSummary(
            ciState: ciState(for: contexts, rollupState: rollupState),
            passed: passed,
            total: max(totalCount ?? fetched.count, fetched.count))
    }

    static func ciState(for contexts: [CheckContext]?) -> CIState {
        guard let contexts, !contexts.isEmpty else { return .none }
        var anyPending = false
        for context in contexts {
            switch classify(context) {
            case .failing: return .failing
            case .pending: anyPending = true
            case .passing, .none: break
            }
        }
        return anyPending ? .pending : .passing
    }

    /// `contexts(first: 100)` misses checks past the 100th, so GitHub's aggregate rollup state,
    /// computed over every check, can only make the result worse, never greener.
    static func ciState(for contexts: [CheckContext]?, rollupState: String?) -> CIState {
        let fromContexts = ciState(for: contexts)
        guard let aggregate = rollupState.nonEmpty?.uppercased() else { return fromContexts }
        let fromAggregate = classifyStatusContext(state: aggregate)
        return severity(fromAggregate) > severity(fromContexts) ? fromAggregate : fromContexts
    }

    static func severity(_ state: CIState) -> Int {
        switch state {
        case .none: return 0
        case .passing: return 1
        case .pending: return 2
        case .failing: return 3
        }
    }

    static func classify(_ context: CheckContext) -> CIState {
        if let state = context.state.nonEmpty?.uppercased() {
            return classifyStatusContext(state: state)
        }
        return classifyCheckRun(
            status: context.status.nonEmpty?.uppercased(),
            conclusion: context.conclusion.nonEmpty?.uppercased())
    }

    static func classifyStatusContext(state: String) -> CIState {
        switch state {
        case "FAILURE", "ERROR": return .failing
        case "SUCCESS": return .passing
        default: return .pending
        }
    }

    static func classifyCheckRun(status: String?, conclusion: String?) -> CIState {
        switch conclusion {
        case "FAILURE", "ERROR", "CANCELLED", "TIMED_OUT", "ACTION_REQUIRED", "STARTUP_FAILURE":
            return .failing
        default: break
        }
        if let status, status != "COMPLETED" { return .pending }
        switch conclusion {
        case "SUCCESS", "SKIPPED", "NEUTRAL", "STALE": return .passing
        default: return .pending
        }
    }
}

struct CheckSummary: Equatable {
    let ciState: CIState
    let passed: Int
    let total: Int
}

struct NodeStatus: Equatable {
    let id: String
    let checks: CheckSummary
    let reviewDecision: String?
    var mergeStateStatus: String?
    var headSha: String?
}

/// A `statusCheckRollup` entry: CheckRun has status + conclusion, StatusContext has state.
struct CheckContext: Decodable {
    let status: String?
    let conclusion: String?
    let state: String?
}

struct SearchHit: Decodable {
    struct Repository: Decodable {
        let nameWithOwner: String
    }

    let nodeID: String
    let number: Int
    let title: String
    let url: URL
    let repository: Repository
    let isDraft: Bool
    let updatedAt: Date?

    enum CodingKeys: String, CodingKey {
        case nodeID = "id"
        case number, title, url, repository, isDraft, updatedAt
    }

    var key: String { "\(repository.nameWithOwner)#\(number)" }

    func pullRequest(role: PRRole) -> PullRequest {
        PullRequest(
            repo: repository.nameWithOwner, number: number, title: title, url: url,
            isDraft: isDraft, role: role, updatedAt: updatedAt)
    }
}

struct RepoListItem: Decodable {
    let number: Int
    let title: String
    let url: URL
    let isDraft: Bool
    let updatedAt: Date?
    let reviewDecision: String?
    let mergeStateStatus: String?
    let statusCheckRollup: [CheckContext]?
    let headRefName: String?

    func pullRequest(repo configured: String) -> PullRequest {
        let checks = PRService.summarize(statusCheckRollup)
        return PullRequest(
            repo: canonicalRepo(fallback: configured), number: number, title: title, url: url,
            isDraft: isDraft, role: .watchedRepo, ciState: checks.ciState,
            checksPassed: checks.passed, checksTotal: checks.total,
            reviewDecision: reviewDecision.nonEmpty, mergeStateStatus: mergeStateStatus.nonEmpty,
            updatedAt: updatedAt)
    }

    /// Config repos may differ in case from GitHub's `nameWithOwner`; the URL holds the canonical
    /// spelling, so dedup against search results matches.
    private func canonicalRepo(fallback: String) -> String {
        let parts = url.pathComponents
        guard parts.count >= 3 else { return fallback }
        return "\(parts[1])/\(parts[2])"
    }
}

struct GraphQLResponse: Decodable {
    struct Payload: Decodable {
        let nodes: [Node?]
    }

    struct Node: Decodable {
        let id: String
        let reviewDecision: String?
        let mergeStateStatus: String?
        let commits: Commits?
    }

    struct Commits: Decodable {
        let nodes: [CommitNode]
    }

    struct CommitNode: Decodable {
        let commit: Commit
    }

    struct Commit: Decodable {
        let oid: String?
        let statusCheckRollup: Rollup?
    }

    struct Rollup: Decodable {
        let state: String?
        let contexts: Contexts
    }

    struct Contexts: Decodable {
        let totalCount: Int?
        let nodes: [CheckContext]
    }

    struct GraphQLError: Decodable {
        let message: String
    }

    let data: Payload?
    let errors: [GraphQLError]?
}

extension Optional where Wrapped == String {
    /// gh emits `""` rather than null for an unset conclusion or review decision.
    fileprivate var nonEmpty: String? {
        guard let value = self, !value.isEmpty else { return nil }
        return value
    }
}

extension PRService {
    /// Head branch and open review threads, decoded in a pass separate from the CI parsing.
    static func parseReviewInfo(_ data: Data) throws -> [String: ReviewInfo] {
        let response = try decoder.decode(ReviewInfoResponse.self, from: data)
        var byID: [String: ReviewInfo] = [:]
        for node in response.data?.nodes ?? [] {
            guard let node else { continue }
            let threads = node.reviewThreads?.nodes.filter { !$0.isResolved }.count
            byID[node.id] = ReviewInfo(
                headRefName: node.headRefName ?? "", unresolvedThreads: threads,
                myReviewState: node.viewerLatestReview?.state)
        }
        return byID
    }
}

struct ReviewInfo: Equatable {
    let headRefName: String
    let unresolvedThreads: Int?
    var myReviewState: String?
}

struct ReviewInfoResponse: Decodable {
    struct Payload: Decodable {
        let nodes: [Node?]
    }

    struct Node: Decodable {
        let id: String
        let headRefName: String?
        let reviewThreads: Threads?
        let viewerLatestReview: Review?
    }

    struct Review: Decodable {
        let state: String
    }

    struct Threads: Decodable {
        let nodes: [Thread]
    }

    struct Thread: Decodable {
        let isResolved: Bool
    }

    let data: Payload?
}
