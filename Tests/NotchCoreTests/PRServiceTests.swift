import Foundation
import Synchronization
import Testing
@testable import NotchCore

private struct FakeGH: CommandRunner {
    let respond: @Sendable ([String]) throws -> String

    func run(_ executable: String, _ arguments: [String]) async throws -> Data {
        #expect(executable == "/fake/gh")
        return Data(try respond(arguments).utf8)
    }
}

private struct Routes: Sendable {
    var authored: Result<String, ProcessRunnerError> = .success("[]")
    var reviewRequested: Result<String, ProcessRunnerError> = .success("[]")
    var reviewed: Result<String, ProcessRunnerError> = .success("[]")
    var repos: [String: Result<String, ProcessRunnerError>] = [:]
    var graphql: Result<String, ProcessRunnerError> = .success(#"{"data":{"nodes":[]}}"#)

    func service() -> PRService {
        PRService(runner: FakeGH(respond: respond), ghPath: "/fake/gh")
    }

    func respond(_ arguments: [String]) throws -> String {
        if arguments.contains("--author=@me") { return try authored.get() }
        if arguments.contains("--review-requested=@me") { return try reviewRequested.get() }
        if arguments.contains("--reviewed-by=@me") { return try reviewed.get() }
        if arguments.starts(with: ["api", "graphql"]) { return try graphql.get() }
        if let flag = arguments.firstIndex(of: "-R"), let route = repos[arguments[flag + 1]] {
            return try route.get()
        }
        throw ProcessRunnerError.nonZeroExit(
            command: arguments.joined(separator: " "), code: 99, stderr: "unrouted")
    }
}

private func searchJSON(
    _ items: [(id: String, repo: String, number: Int, updated: String)]
) -> String {
    let objects = items.map { item in
        """
        {"id":"\(item.id)","number":\(item.number),"title":"PR \(item.number)",
         "url":"https://github.com/\(item.repo)/pull/\(item.number)",
         "repository":{"name":"x","nameWithOwner":"\(item.repo)"},
         "isDraft":false,"updatedAt":"\(item.updated)"}
        """
    }
    return "[" + objects.joined(separator: ",") + "]"
}

private func repoJSON(
    repo: String = "o/w", number: Int, updated: String, rollup: String = "[]"
) -> String {
    """
    [{"number":\(number),"title":"Watched \(number)",
      "url":"https://github.com/\(repo)/pull/\(number)","isDraft":true,
      "updatedAt":"\(updated)","reviewDecision":"","mergeStateStatus":"DRAFT",
      "statusCheckRollup":\(rollup)}]
    """
}

private func checkRun(_ status: String, _ conclusion: String) -> String {
    #"{"__typename":"CheckRun","name":"ci","status":"\#(status)","conclusion":"\#(conclusion)"}"#
}

private func statusContext(_ state: String) -> String {
    #"{"__typename":"StatusContext","context":"ci/legacy","state":"\#(state)"}"#
}

private func contexts(_ json: [String]) throws -> [CheckContext] {
    let array = "[" + json.joined(separator: ",") + "]"
    return try JSONDecoder().decode([CheckContext].self, from: Data(array.utf8))
}

private func rollupState(_ json: [String]) throws -> CIState {
    PRService.ciState(for: try contexts(json))
}

private func checkSummary(_ json: [String]) throws -> CheckSummary {
    PRService.summarize(try contexts(json))
}

@Suite struct PRServiceTests {
    @Test func parsesSearchAndRepoListings() async throws {
        var routes = Routes()
        routes.authored = .success(searchJSON([("N1", "me/app", 7, "2026-12-01T10:00:00Z")]))
        routes.repos["o/w"] = .success(repoJSON(
            number: 3, updated: "2026-11-01T00:00:00Z", rollup: "[\(statusContext("SUCCESS"))]"))

        let prs = try await routes.service().fetch(watchedRepos: ["o/w"])

        #expect(prs.map(\.id) == ["me/app#7", "o/w#3"])
        let authored = try #require(prs.first)
        #expect(authored.title == "PR 7")
        #expect(authored.url.absoluteString == "https://github.com/me/app/pull/7")
        #expect(authored.role == .authored)
        #expect(authored.updatedAt == ISO8601DateFormatter().date(from: "2026-12-01T10:00:00Z"))
        let watched = try #require(prs.last)
        #expect(watched.isDraft)
        #expect(watched.ciState == .passing)
        #expect(watched.reviewDecision == nil)
        #expect(watched.mergeStateStatus == "DRAFT")
    }

    @Test func checkRunRollups() throws {
        #expect(try rollupState([]) == CIState.none)
        #expect(try rollupState([checkRun("COMPLETED", "SUCCESS")]) == .passing)
        #expect(try rollupState([
            checkRun("COMPLETED", "SKIPPED"), checkRun("COMPLETED", "NEUTRAL"),
        ]) == .passing)
        #expect(try rollupState([checkRun("IN_PROGRESS", "")]) == .pending)
        #expect(try rollupState([checkRun("QUEUED", "")]) == .pending)
        for conclusion in ["FAILURE", "ERROR", "CANCELLED", "TIMED_OUT", "ACTION_REQUIRED"] {
            #expect(try rollupState([checkRun("COMPLETED", conclusion)]) == .failing)
        }
    }

    @Test func checkRunEdgeConclusions() throws {
        #expect(try rollupState([checkRun("COMPLETED", "STARTUP_FAILURE")]) == .failing)
        #expect(try rollupState([checkRun("COMPLETED", "STALE")]) == .passing)
        #expect(try rollupState([checkRun("IN_PROGRESS", "SUCCESS")]) == .pending)
        #expect(try rollupState([checkRun("COMPLETED", "")]) == .pending)
        #expect(try rollupState([checkRun("in_progress", "")]) == .pending)
    }

    @Test func aggregateRollupStateCanOnlyMakeCIWorse() throws {
        let green = try JSONDecoder().decode(
            [CheckContext].self, from: Data("[\(checkRun("COMPLETED", "SUCCESS"))]".utf8))
        #expect(PRService.ciState(for: green, rollupState: "FAILURE") == .failing)
        #expect(PRService.ciState(for: green, rollupState: "PENDING") == .pending)
        #expect(PRService.ciState(for: green, rollupState: "SUCCESS") == .passing)
        #expect(PRService.ciState(for: green, rollupState: nil) == .passing)
        let red = try JSONDecoder().decode(
            [CheckContext].self, from: Data("[\(checkRun("COMPLETED", "FAILURE"))]".utf8))
        #expect(PRService.ciState(for: red, rollupState: "SUCCESS") == .failing)
        #expect(PRService.ciState(for: [], rollupState: "") == CIState.none)
    }

    @Test func statusContextRollups() throws {
        #expect(try rollupState([statusContext("SUCCESS")]) == .passing)
        #expect(try rollupState([statusContext("PENDING")]) == .pending)
        #expect(try rollupState([statusContext("EXPECTED")]) == .pending)
        #expect(try rollupState([statusContext("FAILURE")]) == .failing)
        #expect(try rollupState([statusContext("ERROR")]) == .failing)
        #expect(try rollupState([statusContext("WEIRD")]) == .pending)
    }

    @Test func mixedRollupFailureBeatsPendingBeatsPassing() throws {
        #expect(try rollupState([
            checkRun("COMPLETED", "SUCCESS"), statusContext("PENDING"),
        ]) == .pending)
        #expect(try rollupState([
            checkRun("IN_PROGRESS", ""), statusContext("ERROR"), checkRun("COMPLETED", "SUCCESS"),
        ]) == .failing)
        #expect(PRService.ciState(for: nil) == CIState.none)
    }

    @Test func enrichesAuthoredAndReviewPRsFromGraphQL() async throws {
        var routes = Routes()
        routes.authored = .success(searchJSON([("NA", "me/app", 1, "2026-12-01T00:00:00Z")]))
        routes.reviewRequested = .success(searchJSON([("NR", "t/lib", 2, "2026-12-02T00:00:00Z")]))
        let contexts = "[\(checkRun("COMPLETED", "FAILURE"))]"
        routes.graphql = .success("""
            {"data":{"nodes":[
              {"id":"NA","reviewDecision":"APPROVED","mergeStateStatus":"DIRTY",
                "commits":{"nodes":[{"commit":{"oid":"abc123","statusCheckRollup":{"contexts":{"nodes":\(contexts)}}}}]}},
              {"id":"NR","reviewDecision":"","commits":{"nodes":[{"commit":
                {"statusCheckRollup":null}}]}},
              null
            ]}}
            """)

        let prs = try await routes.service().fetch(watchedRepos: [])

        let authored = try #require(prs.first { $0.id == "me/app#1" })
        #expect(authored.ciState == .failing)
        #expect(authored.reviewDecision == "APPROVED")
        #expect(authored.headSha == "abc123")
        #expect(authored.mergeStateStatus == "DIRTY")
        let review = try #require(prs.first { $0.id == "t/lib#2" })
        #expect(review.ciState == CIState.none)
        #expect(review.reviewDecision == nil)
        #expect(review.mergeStateStatus == nil)
    }

    @Test func graphQLCallSendsTheMergeInfoPreview() async throws {
        let runner = ScriptedRunner { arguments in
            arguments.contains("--author=@me")
                ? searchJSON([("NA", "me/app", 1, "2026-12-01T00:00:00Z")])
                : arguments.starts(with: ["api", "graphql"]) ? #"{"data":{"nodes":[]}}"# : "[]"
        }

        _ = try await PRService(runner: runner, ghPath: "/gh").fetch(watchedRepos: [])

        let call = try #require(runner.calls.withLock { $0.first { $0.contains("graphql") } })
        let header = try #require(call.firstIndex(of: "-H"))
        #expect(call[header + 1] == "Accept: application/vnd.github.merge-info-preview+json")
        #expect(PRService.repoFields.split(separator: ",").contains("mergeStateStatus"))
    }

    @Test func enrichmentUsesAggregateWhenChecksExceedFirstPage() async throws {
        var routes = Routes()
        routes.authored = .success(searchJSON([("NA", "me/app", 1, "2026-12-01T00:00:00Z")]))
        let contexts = "[\(checkRun("COMPLETED", "SUCCESS"))]"
        routes.graphql = .success("""
            {"data":{"nodes":[{"id":"NA","reviewDecision":"","commits":{"nodes":[{"commit":
              {"statusCheckRollup":{"state":"FAILURE","contexts":{"nodes":\(contexts)}}}}]}}]}}
            """)

        let prs = try await routes.service().fetch(watchedRepos: [])

        #expect(prs.first?.ciState == .failing)
    }

    @Test func enrichmentLeavesWatchedRepoPRsUnchanged() async throws {
        var routes = Routes()
        routes.authored = .success(searchJSON([("NA", "me/app", 1, "2026-12-01T00:00:00Z")]))
        routes.repos["o/w"] = .success(repoJSON(
            number: 3, updated: "2026-11-01T00:00:00Z", rollup: "[\(statusContext("PENDING"))]"))
        let failing = "[\(checkRun("COMPLETED", "FAILURE"))]"
        routes.graphql = .success("""
            {"data":{"nodes":[{"id":"NA","reviewDecision":"APPROVED","commits":{"nodes":[{"commit":
              {"statusCheckRollup":{"contexts":{"nodes":\(failing)}}}}]}}]}}
            """)

        let prs = try await routes.service().fetch(watchedRepos: ["o/w"])

        let watched = try #require(prs.first { $0.id == "o/w#3" })
        #expect(watched.ciState == .pending)
        #expect(watched.reviewDecision == nil)
        #expect(prs.first { $0.id == "me/app#1" }?.ciState == .failing)
    }

    private func reviewNode(_ id: String, myReview: String?) -> String {
        let review = myReview.map { #"{"state":"\#($0)"}"# } ?? "null"
        return """
            {"id":"\(id)","reviewDecision":"","viewerLatestReview":\(review),
             "commits":{"nodes":[{"commit":{"statusCheckRollup":null}}]}}
            """
    }

    private func graphQL(_ nodes: [String]) -> String {
        #"{"data":{"nodes":["# + nodes.joined(separator: ",") + "]}}"
    }

    @Test func onlyADismissedApprovalBringsAReviewedPRBack() async throws {
        var routes = Routes()
        routes.reviewed = .success(searchJSON([
            ("NA", "t/lib", 1, "2026-12-03T00:00:00Z"),
            ("ND", "t/lib", 2, "2026-12-02T00:00:00Z"),
            ("NC", "t/lib", 3, "2026-12-01T00:00:00Z"),
        ]))
        routes.graphql = .success(graphQL([
            reviewNode("NA", myReview: "APPROVED"),
            reviewNode("ND", myReview: "DISMISSED"),
            reviewNode("NC", myReview: "COMMENTED"),
        ]))

        let prs = try await routes.service().fetch(watchedRepos: [])

        #expect(prs.map(\.id) == ["t/lib#2"])
        #expect(prs.map(\.role) == [.reviewRequested])
    }

    @Test func reRequestedReviewStaysInReviewAfterAnApproval() async throws {
        var routes = Routes()
        let shared = ("N1", "t/lib", 1, "2026-12-01T00:00:00Z")
        routes.reviewRequested = .success(searchJSON([shared]))
        routes.reviewed = .success(searchJSON([shared]))
        routes.graphql = .success(graphQL([reviewNode("N1", myReview: "APPROVED")]))

        let prs = try await routes.service().fetch(watchedRepos: [])

        #expect(prs.map(\.role) == [.reviewRequested])
    }

    @Test func approvedWatchedRepoPRLeavesTheReviewList() async throws {
        var routes = Routes()
        routes.reviewed = .success(searchJSON([("N3", "o/w", 3, "2026-11-01T00:00:00Z")]))
        routes.repos["o/w"] = .success(repoJSON(
            number: 3, updated: "2026-11-01T00:00:00Z", rollup: "[\(statusContext("PENDING"))]"))
        routes.graphql = .success(graphQL([reviewNode("N3", myReview: "APPROVED")]))

        let prs = try await routes.service().fetch(watchedRepos: ["o/w"])

        #expect(prs.isEmpty)
    }

    @Test func dismissedApprovalOnAWatchedRepoPRAsksForReviewAndKeepsItsCI() async throws {
        var routes = Routes()
        routes.reviewed = .success(searchJSON([("N3", "o/w", 3, "2026-11-01T00:00:00Z")]))
        routes.repos["o/w"] = .success(repoJSON(
            number: 3, updated: "2026-11-01T00:00:00Z", rollup: "[\(statusContext("PENDING"))]"))
        routes.graphql = .success(graphQL([reviewNode("N3", myReview: "DISMISSED")]))

        let prs = try await routes.service().fetch(watchedRepos: ["o/w"])

        #expect(prs.map(\.role) == [.reviewRequested])
        #expect(prs.first?.ciState == .pending)
    }

    @Test func reviewedPRsStayOutWhenMyReviewCannotBeRead() async throws {
        var routes = Routes()
        routes.reviewed = .success(searchJSON([("NA", "t/lib", 1, "2026-12-03T00:00:00Z")]))
        routes.graphql = .success(#"{"errors":[{"message":"Bad credentials"}]}"#)

        let error = try await #require(throws: PRServiceError.self) {
            try await routes.service().fetch(watchedRepos: [])
        }

        guard case let .partial(prs, _) = error else {
            Issue.record("expected .partial, got \(error)")
            return
        }
        #expect(prs.isEmpty)
    }

    @Test func reviewedSearchFailureIsPartial() async throws {
        var routes = Routes()
        routes.authored = .success(searchJSON([("A1", "me/a", 1, "2026-12-01T00:00:00Z")]))
        routes.reviewed = .failure(.nonZeroExit(command: "gh", code: 1, stderr: "rate limited"))

        let error = try await #require(throws: PRServiceError.self) {
            try await routes.service().fetch(watchedRepos: [])
        }

        guard case let .partial(prs, failures) = error else {
            Issue.record("expected .partial, got \(error)")
            return
        }
        #expect(prs.map(\.id) == ["me/a#1"])
        #expect(failures.map(\.source) == ["reviewed-by search"])
    }

    @Test func enrichmentSplitsNodeIDsIntoQueriesOfAHundred() async throws {
        let hits = (1...130).map { ("N\($0)", "me/app", $0, "2026-12-01T00:00:00Z") }
        let queries = Mutex<[String]>([])
        let service = PRService(
            runner: FakeGH { arguments in
                if arguments.contains("--author=@me") { return searchJSON(hits) }
                if arguments.starts(with: ["api", "graphql"]) {
                    queries.withLock { $0.append(arguments.last ?? "") }
                    return #"{"data":{"nodes":[]}}"#
                }
                return "[]"
            }, ghPath: "/fake/gh")

        _ = try await service.fetch(watchedRepos: [])

        let sizes = queries.withLock { $0 }.map { $0.components(separatedBy: #""N"#).count - 1 }
        #expect(sizes == [100, 30])
    }

    @Test func countsMixedCheckRunsAndStatusContexts() throws {
        let summary = try checkSummary([
            checkRun("COMPLETED", "SUCCESS"), checkRun("COMPLETED", "NEUTRAL"),
            checkRun("IN_PROGRESS", ""), statusContext("SUCCESS"), statusContext("PENDING"),
        ])
        #expect(summary == CheckSummary(ciState: .pending, passed: 3, total: 5))
        let failing = try checkSummary([
            checkRun("COMPLETED", "FAILURE"), statusContext("ERROR"), statusContext("SUCCESS"),
        ])
        #expect(failing == CheckSummary(ciState: .failing, passed: 1, total: 3))
    }

    @Test func countsZeroAndAllSkippedChecks() throws {
        #expect(try checkSummary([]) == CheckSummary(ciState: .none, passed: 0, total: 0))
        #expect(PRService.summarize(nil) == CheckSummary(ciState: .none, passed: 0, total: 0))
        let skipped = try checkSummary([
            checkRun("COMPLETED", "SKIPPED"), checkRun("COMPLETED", "SKIPPED"),
        ])
        #expect(skipped == CheckSummary(ciState: .passing, passed: 2, total: 2))
    }

    @Test func totalCountCoversChecksPastTheFirstPage() throws {
        let decoded = try contexts([checkRun("COMPLETED", "SUCCESS")])
        let summary = PRService.summarize(decoded, rollupState: "FAILURE", totalCount: 140)
        #expect(summary == CheckSummary(ciState: .failing, passed: 1, total: 140))
    }

    @Test func enrichmentFillsCheckCounts() async throws {
        var routes = Routes()
        routes.authored = .success(searchJSON([("NA", "me/app", 1, "2026-12-01T00:00:00Z")]))
        routes.reviewRequested = .success(searchJSON([("NR", "t/lib", 2, "2026-12-02T00:00:00Z")]))
        let mixed = "[\(checkRun("COMPLETED", "SUCCESS")),\(checkRun("COMPLETED", "SKIPPED")),"
            + "\(statusContext("FAILURE"))]"
        routes.graphql = .success("""
            {"data":{"nodes":[
              {"id":"NA","reviewDecision":"","commits":{"nodes":[{"commit":
                {"statusCheckRollup":{"state":"FAILURE",
                  "contexts":{"totalCount":3,"nodes":\(mixed)}}}}]}},
              {"id":"NR","reviewDecision":"","commits":{"nodes":[{"commit":
                {"statusCheckRollup":null}}]}}
            ]}}
            """)

        let prs = try await routes.service().fetch(watchedRepos: [])

        let authored = try #require(prs.first { $0.id == "me/app#1" })
        #expect(authored.ciState == .failing)
        #expect((authored.checksPassed, authored.checksTotal) == (2, 3))
        let review = try #require(prs.first { $0.id == "t/lib#2" })
        #expect((review.checksPassed, review.checksTotal) == (0, 0))
    }

    @Test func watchedRepoListingFillsCheckCounts() async throws {
        var routes = Routes()
        let rollup = "[\(checkRun("COMPLETED", "SUCCESS")),\(checkRun("QUEUED", "")),"
            + "\(statusContext("SUCCESS"))]"
        routes.repos["o/w"] = .success(repoJSON(
            number: 3, updated: "2026-11-01T00:00:00Z", rollup: rollup))

        let prs = try await routes.service().fetch(watchedRepos: ["o/w"])

        let watched = try #require(prs.first)
        #expect(watched.ciState == .pending)
        #expect((watched.checksPassed, watched.checksTotal) == (2, 3))
    }

    @Test func watchedRepoListingAsksGitHubForOthersReadyPRs() async throws {
        let runner = ScriptedRunner { arguments in
            arguments.contains("-R") ? repoJSON(number: 3, updated: "2026-11-01T00:00:00Z") : "[]"
        }

        _ = try await PRService(runner: runner, ghPath: "/gh").fetch(watchedRepos: ["o/w"])

        let list = try #require(runner.calls.withLock { $0.first { $0.contains("-R") } })
        let search = try #require(list.firstIndex(of: "--search"))
        #expect(list[search + 1] == "draft:false -author:@me")
    }

    @Test func graphQLQueryCarriesEveryNodeID() {
        let query = PRService.enrichmentQuery(nodeIDs: ["PR_a", #"we"ird"#])
        #expect(query.contains(#"nodes(ids: ["PR_a","we\"ird"])"#))
        #expect(query.contains("statusCheckRollup { state"))
        #expect(query.contains("mergeStateStatus"))
        #expect(query.contains("contexts(first: 100) { totalCount nodes"))
    }

    @Test func dedupKeepsMostSpecificRole() async throws {
        var routes = Routes()
        let shared = ("N1", "o/w", 5, "2026-12-01T00:00:00Z")
        routes.authored = .success(searchJSON([shared]))
        routes.reviewRequested = .success(searchJSON([shared]))
        routes.repos["o/w"] = .success(repoJSON(number: 5, updated: "2026-12-01T00:00:00Z"))

        let prs = try await routes.service().fetch(watchedRepos: ["o/w"])

        #expect(prs.count == 1)
        #expect(prs.first?.role == .authored)
    }

    @Test func dedupMatchesWatchedRepoTypedInDifferentCase() async throws {
        var routes = Routes()
        routes.authored = .success(searchJSON([("N1", "Org/Repo", 5, "2026-12-01T00:00:00Z")]))
        routes.repos["org/repo"] = .success(repoJSON(
            repo: "Org/Repo", number: 5, updated: "2026-12-01T00:00:00Z"))

        let prs = try await routes.service().fetch(watchedRepos: ["org/repo"])

        #expect(prs.map(\.id) == ["Org/Repo#5"])
        #expect(prs.first?.role == .authored)
    }

    @Test func dedupPrefersReviewRequestedOverWatched() {
        let url = URL(string: "https://github.com/o/w/pull/1")!
        let watched = PullRequest(
            repo: "o/w", number: 1, title: "t", url: url, isDraft: false, role: .watchedRepo)
        let review = PullRequest(
            repo: "o/w", number: 1, title: "t", url: url, isDraft: false, role: .reviewRequested)
        #expect(PRService.deduplicate([watched, review]).map(\.role) == [.reviewRequested])
        #expect(PRService.deduplicate([review, watched]).map(\.role) == [.reviewRequested])
    }

    @Test func sortsByRoleThenNewestFirst() async throws {
        var routes = Routes()
        routes.authored = .success(searchJSON([
            ("A1", "me/a", 1, "2026-12-01T00:00:00Z"), ("A2", "me/a", 2, "2026-12-05T00:00:00Z"),
        ]))
        routes.reviewRequested = .success(searchJSON([
            ("R1", "t/b", 1, "2026-01-01T00:00:00Z"), ("R2", "t/b", 2, "2026-02-01T00:00:00Z"),
        ]))
        routes.repos["o/w"] = .success(repoJSON(number: 9, updated: "2026-12-31T00:00:00Z"))

        let prs = try await routes.service().fetch(watchedRepos: ["o/w"])

        #expect(prs.map(\.id) == ["t/b#2", "t/b#1", "me/a#2", "me/a#1", "o/w#9"])
    }

    @Test func missingUpdatedAtSortsLast() {
        let url = URL(string: "https://github.com/o/w/pull/1")!
        let undated = PullRequest(
            repo: "o/w", number: 1, title: "t", url: url, isDraft: false, role: .authored)
        let dated = PullRequest(
            repo: "o/w", number: 2, title: "t", url: url, isDraft: false, role: .authored,
            updatedAt: Date(timeIntervalSince1970: 0))
        #expect(PRService.sort([undated, dated]).map(\.number) == [2, 1])
    }

    @Test func authoredFailureThrowsWithGHStderr() async {
        var routes = Routes()
        routes.authored = .failure(.nonZeroExit(
            command: "gh search prs", code: 4, stderr: "To get started, run gh auth login"))

        await #expect {
            _ = try await routes.service().fetch(watchedRepos: [])
        } throws: { error in
            guard case let .authoredSearchFailed(message)? = error as? PRServiceError else {
                return false
            }
            return message.contains("gh auth") && message.contains("code 4")
        }
    }

    @Test func oneFailingWatchedRepoKeepsTheOthers() async throws {
        var routes = Routes()
        routes.authored = .success(searchJSON([("A1", "me/a", 1, "2026-12-01T00:00:00Z")]))
        routes.repos["o/good"] = .success(repoJSON(
            repo: "o/good", number: 3, updated: "2026-12-01T00:00:00Z"))
        routes.repos["o/gone"] = .failure(.nonZeroExit(
            command: "gh pr list", code: 1, stderr: "Could not resolve to a Repository"))

        let error = try await #require(throws: PRServiceError.self) {
            try await routes.service().fetch(watchedRepos: ["o/gone", "o/good", "-bad/flag"])
        }

        guard case let .partial(prs, failures) = error else {
            Issue.record("expected .partial, got \(error)")
            return
        }
        #expect(prs.map(\.id) == ["me/a#1", "o/good#3"])
        #expect(failures.map(\.source) == ["-bad/flag", "o/gone"])
        #expect(failures.last?.message.contains("Could not resolve") == true)
        #expect(error.localizedDescription.contains("o/gone"))
        #expect("\(error)" == error.localizedDescription)
        #expect(!"\(error)".contains("PullRequest("))
    }

    @Test func reviewSearchFailureIsPartial() async throws {
        var routes = Routes()
        routes.authored = .success(searchJSON([("A1", "me/a", 1, "2026-12-01T00:00:00Z")]))
        routes.reviewRequested = .failure(.nonZeroExit(command: "gh", code: 1, stderr: "rate"))

        let error = try await #require(throws: PRServiceError.self) {
            try await routes.service().fetch(watchedRepos: [])
        }

        guard case let .partial(prs, failures) = error else {
            Issue.record("expected .partial, got \(error)")
            return
        }
        #expect(prs.map(\.id) == ["me/a#1"])
        #expect(failures.map(\.source) == ["review-requested search"])
        #expect(failures.first?.message.contains("rate") == true)
    }

    @Test func malformedAuthoredJSONIsFatal() async {
        var routes = Routes()
        routes.authored = .success(#"{"not":"an array"}"#)

        await #expect {
            _ = try await routes.service().fetch(watchedRepos: [])
        } throws: { error in
            guard case let .authoredSearchFailed(message)? = error as? PRServiceError else {
                return false
            }
            return message.contains("unexpected gh output")
        }
    }

    @Test func malformedGraphQLKeepsPRsWithoutCI() async throws {
        var routes = Routes()
        routes.authored = .success(searchJSON([("A1", "me/a", 1, "2026-12-01T00:00:00Z")]))
        routes.graphql = .success(#"{"errors":[{"message":"Bad credentials"}]}"#)

        let error = try await #require(throws: PRServiceError.self) {
            try await routes.service().fetch(watchedRepos: [])
        }

        guard case let .partial(prs, failures) = error else {
            Issue.record("expected .partial, got \(error)")
            return
        }
        #expect(prs.map(\.id) == ["me/a#1"])
        #expect(prs.first?.ciState == CIState.none)
        #expect(failures == [PRFetchFailure(
            source: "CI status", message: "gh api graphql: Bad credentials")])
    }

    @Test func malformedWatchedRepoJSONIsPartial() async throws {
        var routes = Routes()
        routes.repos["o/w"] = .success("<html>")

        let error = try await #require(throws: PRServiceError.self) {
            try await routes.service().fetch(watchedRepos: ["o/w"])
        }

        guard case let .partial(prs, failures) = error else {
            Issue.record("expected .partial, got \(error)")
            return
        }
        #expect(prs.isEmpty)
        #expect(failures.first?.message.contains("unexpected gh output") == true)
    }

    @Test func repoValidation() {
        #expect(PRService.isValidRepo("acme/webapp"))
        #expect(PRService.isValidRepo("a.b/c_d"))
        #expect(!PRService.isValidRepo("noslash"))
        #expect(!PRService.isValidRepo("a/b/c"))
        #expect(!PRService.isValidRepo("-R/x"))
        #expect(!PRService.isValidRepo("o/ w"))
        #expect(!PRService.isValidRepo("/b"))
    }

    @Test func locateGHPicksFirstExecutable() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prservice-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let plain = dir.appendingPathComponent("plain").path
        let exec = dir.appendingPathComponent("exec").path
        FileManager.default.createFile(atPath: plain, contents: Data())
        FileManager.default.createFile(
            atPath: exec, contents: Data(), attributes: [.posixPermissions: 0o755])

        #expect(PRService.locateGH(candidates: ["/missing/gh", plain, exec]) == exec)
        #expect(PRService.locateGH(candidates: ["/missing/gh", plain]) == nil)
    }
}

@Suite struct ProcessRunnerTests {
    @Test(.timeLimit(.minutes(1)))
    func drainsLargeStdoutAndStderrWithoutDeadlock() async throws {
        let script = "head -c 300000 /dev/zero | tr '\\0' a; head -c 300000 /dev/zero >&2"
        let data = try await ProcessRunner().run("/bin/sh", ["-c", script])
        #expect(data.count == 300_000)
    }

    @Test func runsInTheHomeDirectory() async throws {
        let data = try await ProcessRunner().run("/bin/pwd", [])
        let directory = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(directory == FileManager.default.homeDirectoryForCurrentUser.path)
    }

    @Test func nonZeroExitCarriesCodeAndTrimmedStderr() async {
        await #expect(throws: ProcessRunnerError.nonZeroExit(
            command: "/bin/sh -c echo '  boom  ' >&2; exit 3", code: 3, stderr: "boom")) {
            _ = try await ProcessRunner().run("/bin/sh", ["-c", "echo '  boom  ' >&2; exit 3"])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellationStopsTheChildPromptly() async throws {
        let clock = ContinuousClock()
        let start = clock.now
        let task = Task { try await ProcessRunner().run("/bin/sleep", ["5"]) }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(clock.now - start < .seconds(1))
    }

    @Test(.timeLimit(.minutes(1)))
    func alreadyCancelledTaskDoesNotWaitForTheChild() async throws {
        let clock = ContinuousClock()
        let start = clock.now
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ProcessRunner().run("/bin/sleep", ["5"])
        }

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(clock.now - start < .seconds(1))
    }

    @Test(.timeLimit(.minutes(1)))
    func deadlineStopsAStalledChildAndNamesTheCommand() async throws {
        let clock = ContinuousClock()
        let start = clock.now
        await #expect(throws: ProcessRunnerError.timedOut(command: "/bin/sleep 5", seconds: 0.3)) {
            _ = try await ProcessRunner(timeout: .milliseconds(300)).run("/bin/sleep", ["5"])
        }
        #expect(clock.now - start < .seconds(2))
    }

    @Test(.timeLimit(.minutes(1)))
    func deadlineCoversAGrandchildHoldingStdoutOpen() async throws {
        let clock = ContinuousClock()
        let start = clock.now
        await #expect(throws: ProcessRunnerError.self) {
            _ = try await ProcessRunner(timeout: .milliseconds(300))
                .run("/bin/sh", ["-c", "(sleep 5) & echo hi"])
        }
        #expect(clock.now - start < .seconds(2))
    }

    @Test func timeoutMessageNamesCommandAndLimit() {
        let error = ProcessRunnerError.timedOut(command: "gh search prs", seconds: 30)
        #expect(error.localizedDescription
            == "`gh search prs` did not finish within 30s and was stopped")
    }

    @Test func missingExecutableFailsToLaunch() async {
        await #expect(throws: ProcessRunnerError.self) {
            _ = try await ProcessRunner().run("/nonexistent/tool", [])
        }
    }

    @Test func environmentPrependsHomebrewPath() {
        let env = ProcessRunner.environment(base: ["PATH": "/custom", "HOME": "/h"])
        #expect(env["PATH"] == "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/custom")
        #expect(env["HOME"] == "/h")
        #expect(env["GH_PROMPT_DISABLED"] == "1")
        #expect(ProcessRunner.environment(base: [:])["PATH"] == ProcessRunner.searchPath)
    }
}
