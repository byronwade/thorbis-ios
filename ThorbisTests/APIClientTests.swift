import XCTest
@testable import Thorbis

@MainActor
final class APIClientTests: XCTestCase {
    func testCookieBackedMutationsSendCanonicalOrigin() async throws {
        let paths = ["/api/auth/sign-in/email", "/api/auth/organization/set-active", "/api/auth/sign-out", "/v1/jobs"]
        let client = APIClient(session: URLProtocolFixture.session(paths.map { _ in .init(200, "{}") }), baseURL: "https://app.thorbis.com/")
        for path in paths {
            let _: APIClient.EmptyResponse = try await client.send("POST", path, body: [String: String](), authed: !path.hasPrefix("/api/auth/"))
        }
        XCTAssertEqual(URLProtocolFixture.recorded.count, paths.count)
        for request in URLProtocolFixture.recorded {
            XCTAssertEqual(request.header("Origin"), "https://app.thorbis.com")
        }
    }

    func testReadRequestsDoNotDeclareMutationOrigin() async throws {
        let client = APIClient(session: URLProtocolFixture.session([.init(200, "{}")]), baseURL: "https://app.thorbis.com")
        let _: APIClient.EmptyResponse = try await client.send("GET", "/api/auth/get-session", authed: false)
        XCTAssertNil(URLProtocolFixture.recorded.first?.header("Origin"))
    }

    #if DEBUG
    func testDebugMutationOriginRetainsValidatedLoopbackPort() async throws {
        let client = APIClient(session: URLProtocolFixture.session([.init(200, "{}")]), baseURL: "http://localhost:3000/")
        let _: APIClient.EmptyResponse = try await client.send("POST", "/api/auth/sign-out", body: [String: String](), authed: false)
        XCTAssertEqual(URLProtocolFixture.recorded.first?.header("Origin"), "http://localhost:3000")
    }
    #endif

    private func refusal(from client: APIClient) async -> Problem? {
        do {
            let _: APIClient.EmptyResponse = try await client.send("POST", "/api/auth/update-user", body: ["name": "Ana"] as [String: String], authed: false)
            return nil
        } catch {
            return error as? Problem
        }
    }

    func testNameRefusalKeepsCodeAndProblem() async throws {
        let client = APIClient(session: URLProtocolFixture.session([
            .init(400, #"{"code":"INVALID_PERSON_NAME","message":"m","problem":"empty"}"#),
            .init(400, #"{"code":"INVALID_PERSON_NAME","message":"m","problem":5}"#),
            .init(400, #"{"code":"BAD_REQUEST","message":"This request could not be read."}"#),
            .init(422, #"{"code":7,"message":"x"}"#),
        ]), baseURL: "https://app.thorbis.com")

        let namedReply = await refusal(from: client)
        let named = try XCTUnwrap(namedReply)
        XCTAssertEqual(named.code, "INVALID_PERSON_NAME")
        XCTAssertEqual(named.refusedNameProblem, "empty")
        XCTAssertEqual(named.title, "INVALID_PERSON_NAME")
        XCTAssertEqual(named.detail, "m")
        XCTAssertEqual(named.status, 400)

        let oddProblemReply = await refusal(from: client)
        let oddProblem = try XCTUnwrap(oddProblemReply)
        XCTAssertEqual(oddProblem.code, "INVALID_PERSON_NAME")
        XCTAssertNil(oddProblem.refusedNameProblem)
        XCTAssertEqual(oddProblem.nameRefusal(.person), .refusedCharacter)
        XCTAssertEqual(oddProblem.detail, "m")

        let otherReply = await refusal(from: client)
        let other = try XCTUnwrap(otherReply)
        XCTAssertNil(other.code)
        XCTAssertNil(other.refusedNameProblem)
        XCTAssertEqual(other.title, "BAD_REQUEST")
        XCTAssertEqual(other.detail, "This request could not be read.")

        let unreadableReply = await refusal(from: client)
        let unreadable = try XCTUnwrap(unreadableReply)
        XCTAssertEqual(unreadable.title, "HTTP 422")
        XCTAssertNil(unreadable.detail)
        XCTAssertEqual(unreadable.status, 422)
        XCTAssertEqual(URLProtocolFixture.recorded.count, 4)
    }

    func testDefaultOriginUsesProduction() {
        let previous = UserDefaults.standard.object(forKey: "thorbis.apiBaseURL")
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: "thorbis.apiBaseURL") }
            else { UserDefaults.standard.removeObject(forKey: "thorbis.apiBaseURL") }
        }
        UserDefaults.standard.removeObject(forKey: "thorbis.apiBaseURL")

        let client = APIClient()
        XCTAssertEqual(client.baseURL, "https://app.thorbis.com")
    }

    func testJobsFollowKeysetCursorAndIncludeEveryPage() async throws {
        let session = URLProtocolFixture.session([
            .init(200, #"{"items":[{"id":"j1","title":"First","status":"scheduled"}],"nextCursor":"cursor 1"}"#),
            .init(200, #"{"items":[{"id":"j2","title":"Second","status":"scheduled"}],"nextCursor":null}"#),
        ])
        let client = APIClient(session: session, baseURL: "https://app.thorbis.com")

        let jobs = try await client.jobs()

        XCTAssertEqual(jobs.map(\.id), ["j1", "j2"])
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.absoluteString }, [
            "https://app.thorbis.com/v1/jobs",
            "https://app.thorbis.com/v1/jobs?cursor=cursor%201",
        ])
    }

    func testAPlusSignInAQueryValueIsSentEncoded() async throws {
        let session = URLProtocolFixture.session([.init(200, #"{"items":[],"nextCursor":null}"#)])
        let client = APIClient(session: session, baseURL: "https://app.thorbis.com")

        let _: Items<Job> = try await client.send("GET", "/v1/jobs", queryItems: [URLQueryItem(name: "q", value: "A+ Heating & Air")])

        // The API reads a bare "+" in a query as a space, so it has to arrive as %2B.
        XCTAssertEqual(URLProtocolFixture.recorded.first?.url?.absoluteString,
                       "https://app.thorbis.com/v1/jobs?q=A%2B%20Heating%20%26%20Air")
    }

    func testCustomersFollowKeysetCursorAndIncludeEveryPage() async throws {
        let session = URLProtocolFixture.session([
            .init(200, #"{"items":[{"id":"c1","name":"Acme"}],"nextCursor":"next"}"#),
            .init(200, #"{"items":[{"id":"c2","name":"Beta"}],"nextCursor":null}"#),
        ])
        let client = APIClient(session: session, baseURL: "https://app.thorbis.com")

        let customers = try await client.customers()

        XCTAssertEqual(customers.map(\.id), ["c1", "c2"])
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.absoluteString }, [
            "https://app.thorbis.com/v1/customers",
            "https://app.thorbis.com/v1/customers?cursor=next",
        ])
    }

    func testJobListDecodesSchedulingAndAssignmentWithoutBreakingOlderRows() async throws {
        let session = URLProtocolFixture.session([
            .init(200, #"{"items":[{"id":"j1","title":"Planned","status":"scheduled","scheduledFor":"2026-10-27T14:00:00Z","assignedToUserId":"u1","locationId":"l1"},{"id":"j2","title":"Old","status":"draft"}],"nextCursor":null}"#),
        ])
        let client = APIClient(session: session, baseURL: "https://app.thorbis.com")

        let jobs = try await client.jobs()

        XCTAssertEqual(jobs[0].scheduledFor, "2026-10-27T14:00:00Z")
        XCTAssertEqual(jobs[0].assignedToUserId, "u1")
        XCTAssertEqual(jobs[0].locationId, "l1")
        XCTAssertNil(jobs[1].scheduledFor)
        XCTAssertNil(jobs[1].assignedToUserId)
        XCTAssertNil(jobs[1].locationId)
    }

    func testRepeatingCursorFailsBeforeReturningIncompleteList() async {
        let session = URLProtocolFixture.session([
            .init(200, #"{"items":[{"id":"j1","title":"First","status":"scheduled"}],"nextCursor":"same"}"#),
            .init(200, #"{"items":[{"id":"j2","title":"Second","status":"scheduled"}],"nextCursor":"same"}"#),
        ])
        let client = APIClient(session: session, baseURL: "https://app.thorbis.com")

        do {
            _ = try await client.jobs()
            XCTFail("Expected cursor loop rejection")
        } catch let problem as Problem {
            XCTAssertEqual(problem.title, "Pagination cursor loop")
        } catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertEqual(URLProtocolFixture.recorded.count, 2)
    }

    func testHostileLoopbackLikeHostnameNeverReceivesRequest() async {
        let session = URLProtocolFixture.session([])
        let client = APIClient(session: session, baseURL: "http://127.0.0.1.evil.example:8788")
        XCTAssertFalse(client.isLoopback)
        client.useDevIdentity()
        XCTAssertEqual(client.auth, .none)

        do {
            _ = try await client.jobs()
            XCTFail("Expected invalid origin")
        } catch is Problem {}
        catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertTrue(URLProtocolFixture.recorded.isEmpty)
    }

    func testDevIdentityIsRejectedForProduction() async throws {
        let session = URLProtocolFixture.session([.init(200, #"{"items":[],"nextCursor":null}"#)])
        let client = APIClient(session: session, baseURL: "https://app.thorbis.com")
        client.useDevIdentity()

        XCTAssertEqual(client.auth, .none)
        _ = try await client.jobs()
        XCTAssertNil(URLProtocolFixture.recorded.first?.header("x-thorbis-user"))
    }

    func testExactLoopbackReceivesDebugIdentity() async throws {
        let session = URLProtocolFixture.session([.init(200, #"{"items":[],"nextCursor":null}"#)])
        let client = APIClient(session: session, baseURL: "http://127.0.0.1:8788")
        client.useDevIdentity()

        #if DEBUG
        _ = try await client.jobs()
        XCTAssertNotNil(URLProtocolFixture.recorded.first?.header("x-thorbis-user"))
        #else
        do {
            _ = try await client.jobs()
            XCTFail("Release must reject loopback origin")
        } catch is Problem {}
        catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertTrue(URLProtocolFixture.recorded.isEmpty)
        #endif
    }

    func testIPv6LoopbackIsRecognized() {
        let client = APIClient(baseURL: "http://[::1]:8788")
        #if DEBUG
        XCTAssertTrue(client.isLoopback)
        client.useDevIdentity()
        XCTAssertNotEqual(client.auth, .none)
        #else
        XCTAssertFalse(client.isLoopback)
        #endif
    }

    func testHTTPProblemRetainsStatusAndDetail() async {
        let session = URLProtocolFixture.session([.init(403, #"{"title":"Forbidden","status":403,"detail":"Wrong workspace"}"#)])
        let client = APIClient(session: session, baseURL: "https://app.thorbis.com")

        do {
            _ = try await client.jobs()
            XCTFail("Expected API problem")
        } catch let problem as Problem {
            XCTAssertEqual(problem.status, 403)
            XCTAssertEqual(problem.detail, "Wrong workspace")
        } catch { XCTFail("Unexpected error: \(error)") }
    }

    func testLaterPageHTTPFailureDoesNotReturnPartialJobs() async {
        let session = URLProtocolFixture.session([
            .init(200, #"{"items":[{"id":"j1","title":"First","status":"scheduled"}],"nextCursor":"next"}"#),
            .init(503, #"{"title":"Unavailable","status":503,"detail":"Try again"}"#),
        ])
        let client = APIClient(session: session, baseURL: "https://app.thorbis.com")

        do {
            _ = try await client.jobs()
            XCTFail("Expected later-page failure")
        } catch let problem as Problem {
            XCTAssertEqual(problem.status, 503)
            XCTAssertEqual(problem.detail, "Try again")
        } catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertEqual(URLProtocolFixture.recorded.count, 2)
    }

    func testAPathSegmentIsOneUnreservedSegmentOrRefused() throws {
        let id = "019f0000-0000-7000-8000-000000000011"
        XCTAssertEqual(try APIClient.pathSegment(id), id)
        XCTAssertEqual(try APIClient.pathSegment("estimate"), "estimate")
        for bad in ["a/b", "%41", "..", ".", "", "a b", "a?b", "a#b", "é"] {
            XCTAssertThrowsError(try APIClient.pathSegment(bad), bad)
        }
    }

    func testASingleJobReadRefusesAnIDThatIsNotARecordID() async {
        let client = APIClient(session: URLProtocolFixture.session([]), baseURL: "https://app.thorbis.com")
        do {
            _ = try await client.job("../organization")
            XCTFail("A non-UUID id must not reach the network")
        } catch let problem as Problem {
            XCTAssertEqual(problem.title, "Invalid record ID")
        } catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertTrue(URLProtocolFixture.recorded.isEmpty)
    }

    func testInvalidatedSingleRequestCannotReturnStaleJob() async throws {
        let gate = URLProtocolFixture.Gate()
        let session = URLProtocolFixture.session([
            .init(200, #"{"id":"00000000-0000-4000-8000-000000000001","title":"Old","status":"scheduled"}"#, gate: gate),
        ])
        let client = APIClient(session: session, baseURL: "https://app.thorbis.com")
        let task = Task { try await client.job("00000000-0000-4000-8000-000000000001") }
        try await waitForRequestCount(1)

        client.invalidateRequests()
        gate.release()

        do {
            _ = try await task.value
            XCTFail("Expected stale response cancellation")
        } catch is CancellationError {}
        catch { XCTFail("Unexpected error: \(error)") }
    }

    func testInvalidatedLaterPageCannotReturnPartialJobs() async throws {
        let gate = URLProtocolFixture.Gate()
        let session = URLProtocolFixture.session([
            .init(200, #"{"items":[{"id":"j1","title":"Old","status":"scheduled"}],"nextCursor":"next"}"#),
            .init(200, #"{"items":[{"id":"j2","title":"Still old","status":"scheduled"}],"nextCursor":null}"#, gate: gate),
        ])
        let client = APIClient(session: session, baseURL: "https://app.thorbis.com")
        let task = Task { try await client.jobs() }
        try await waitForRequestCount(2)

        client.invalidateRequests()
        gate.release()

        do {
            _ = try await task.value
            XCTFail("Expected stale page cancellation")
        } catch is CancellationError {}
        catch { XCTFail("Unexpected error: \(error)") }
    }

    func testCancelledURLSessionRequestPropagatesCancellation() async throws {
        let gate = URLProtocolFixture.Gate()
        let session = URLProtocolFixture.session([.init(200, #"{"items":[],"nextCursor":null}"#, gate: gate)])
        let client = APIClient(session: session, baseURL: "https://app.thorbis.com")
        let task = Task { try await client.jobs() }
        try await waitForRequestCount(1)

        task.cancel()
        gate.release()

        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        catch { XCTFail("Unexpected error: \(error)") }
    }

    func testBetterAuthErrorMessageIsPreserved() async {
        struct Body: Encodable { let email = "test@example.invalid"; let password = "wrong" }
        let session = URLProtocolFixture.session([
            .init(401, #"{"code":"INVALID_EMAIL_OR_PASSWORD","message":"Invalid email or password"}"#),
        ])
        let client = APIClient(session: session, baseURL: "https://app.thorbis.com")

        do {
            let _: APIClient.EmptyResponse = try await client.send("POST", "/api/auth/sign-in/email", body: Body(), authed: false)
            XCTFail("Expected authentication failure")
        } catch let problem as Problem {
            XCTAssertEqual(problem.status, 401)
            XCTAssertEqual(problem.title, "INVALID_EMAIL_OR_PASSWORD")
            XCTAssertEqual(problem.detail, "Invalid email or password")
        } catch { XCTFail("Unexpected error: \(error)") }
    }

    func testAuthenticationEndpoint401DoesNotInvokeUnauthorizedCallback() async {
        let client = APIClient(session: URLProtocolFixture.session([
            .init(401, #"{"code":"INVALID_EMAIL_OR_PASSWORD","message":"Invalid credentials"}"#)
        ]), baseURL: "https://app.thorbis.com")
        var invalidations = 0
        client.onUnauthorized = { invalidations += 1 }
        struct Credentials: Encodable { let email = "fixture@example.invalid"; let password = "bad" }

        do {
            let _: APIClient.EmptyResponse = try await client.send("POST", "/api/auth/sign-in/email",
                                                             body: Credentials(), authed: false)
            XCTFail("Expected authentication failure")
        } catch let problem as Problem {
            XCTAssertEqual(problem.status, 401)
        } catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertEqual(invalidations, 0)
    }

    func testClearingSessionCookiesAffectsOnlyCurrentAPIOrigin() throws {
        let session = URLProtocolFixture.session([])
        let storage = try XCTUnwrap(session.configuration.httpCookieStorage)
        let current = try XCTUnwrap(HTTPCookie(properties: [
            .domain: "app.thorbis.com", .path: "/", .name: "thorbis.session", .value: "old",
        ]))
        let unrelated = try XCTUnwrap(HTTPCookie(properties: [
            .domain: "other.example", .path: "/", .name: "other.session", .value: "keep",
        ]))
        storage.setCookie(current)
        storage.setCookie(unrelated)
        defer { storage.deleteCookie(current); storage.deleteCookie(unrelated) }
        let client = APIClient(session: session, baseURL: "https://app.thorbis.com")

        client.clearSessionCookies()

        XCTAssertFalse(storage.cookies?.contains(where: { $0.name == "thorbis.session" }) ?? false)
        XCTAssertTrue(storage.cookies?.contains(where: { $0.name == "other.session" }) ?? false)
    }

    private func waitForRequestCount(_ count: Int) async throws {
        for _ in 0..<100 {
            if URLProtocolFixture.recorded.count >= count { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for \(count) request(s)")
    }
}
