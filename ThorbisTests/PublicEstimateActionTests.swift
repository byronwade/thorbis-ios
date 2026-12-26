import XCTest
@testable import Thorbis

@MainActor
final class PublicEstimateActionTests: XCTestCase {
    func testParsesThorbisEstimateActionLinksAndRejectsOtherHosts() throws {
        XCTAssertEqual(
            PublicEstimateActionLink.token(from: URL(string: "https://app.thorbis.com/app/d/issued_token-1")!),
            "issued_token-1"
        )
        XCTAssertEqual(
            PublicEstimateActionLink.token(from: URL(string: "thorbis://document/issued_token-2")!),
            "issued_token-2"
        )
        XCTAssertNil(PublicEstimateActionLink.token(from: URL(string: "https://example.com/app/d/issued_token")!))
        XCTAssertNil(PublicEstimateActionLink.token(from: URL(string: "https://app.thorbis.com/app/d/return")!))
    }

    func testApprovalReadinessRequiresOptionNameAndConsent() throws {
        let action = try makeAction(options: #"[{"id":"option-1","title":"Standard","description":"Replace the unit","totalAmount":4200,"currency":"USD"}]"#)

        XCTAssertFalse(action.canApprove(signerName: "Hayley Wade", consent: true, selectedOptionID: nil))
        XCTAssertFalse(action.canApprove(signerName: "   ", consent: true, selectedOptionID: "option-1"))
        XCTAssertFalse(action.canApprove(signerName: "Hayley Wade", consent: false, selectedOptionID: "option-1"))
        XCTAssertTrue(action.canApprove(signerName: " Hayley Wade ", consent: true, selectedOptionID: "option-1"))
    }

    func testPlainApprovalRequiresExplicitServerPermissionAndIssuedScope() throws {
        let action = try makeAction(options: "[]", signed: false)
        XCTAssertTrue(action.canApprovePlainly)

        let noScope = try makeAction(options: "[]", signed: false, scope: "[]")
        XCTAssertFalse(noScope.canApprovePlainly)

        let signatureOnly = try makeAction(options: "[]", signed: true, plain: false)
        XCTAssertFalse(signatureOnly.canApprovePlainly)
    }

    func testPublicDecisionUsesExactTokenRouteAndDoesNotHandleSessionCookies() async throws {
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, actionJSON),
            .init(200, actionJSON)
        ]), baseURL: "https://app.thorbis.com")

        let _: PublicEstimateAction = try await api.publicDocumentAction(token: "issued_token-1")
        let _: PublicEstimateActionPatch = try await api.decidePublicDocumentAction(
            token: "issued_token-1",
            decision: .requestChanges(revisionNumber: 7, nonce: "nonce-value-123", message: "Please clarify the condenser model.")
        )

        let requests = URLProtocolFixture.recorded
        XCTAssertEqual(requests.map(\.url?.path), [
            "/v1/public/document-actions/issued_token-1",
            "/v1/public/document-actions/issued_token-1/request-changes"
        ])
        XCTAssertEqual(requests[1].method, "POST")
        XCTAssertFalse(requests[0].handlesCookies)
        XCTAssertFalse(requests[1].handlesCookies)
        let body = try XCTUnwrap(requests[1].body)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["revisionNumber"] as? Int, 7)
        XCTAssertEqual(json["nonce"] as? String, "nonce-value-123")
        XCTAssertEqual(json["message"] as? String, "Please clarify the condenser model.")
        XCTAssertNil(json["contentHash"])
        XCTAssertNil(requests[1].header("cookie"))
    }

    func testSignedApprovalCarriesIssuedIdentityAndConsentEvidence() async throws {
        let api = APIClient(session: URLProtocolFixture.session([.init(200, actionJSON)]), baseURL: "https://app.thorbis.com")
        let _: PublicEstimateActionPatch = try await api.decidePublicDocumentAction(
            token: "issued_token-1",
            decision: .approve(
                revisionNumber: 7,
                nonce: "nonce-value-123",
                contentHash: "issued-content-hash-12345",
                signerName: "Hayley Wade",
                consentVersion: "estimate-approval-v1",
                consent: true,
                optionID: "option-1"
            )
        )

        let request = try XCTUnwrap(URLProtocolFixture.recorded.first)
        XCTAssertEqual(request.url?.path, "/v1/public/document-actions/issued_token-1/approve")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.body)) as? [String: Any])
        XCTAssertEqual(json["revisionNumber"] as? Int, 7)
        XCTAssertEqual(json["nonce"] as? String, "nonce-value-123")
        XCTAssertEqual(json["contentHash"] as? String, "issued-content-hash-12345")
        XCTAssertEqual(json["signerName"] as? String, "Hayley Wade")
        XCTAssertEqual(json["consentVersion"] as? String, "estimate-approval-v1")
        XCTAssertEqual(json["consent"] as? Bool, true)
        XCTAssertEqual(json["optionId"] as? String, "option-1")
    }

    func testRejectsPathLikeActionTokensBeforeNetworkRequest() async {
        let api = APIClient(session: URLProtocolFixture.session([]), baseURL: "https://app.thorbis.com")
        do {
            let _: PublicEstimateAction = try await api.publicDocumentAction(token: "../private")
            XCTFail("Expected an invalid token to be rejected")
        } catch {}
        XCTAssertTrue(URLProtocolFixture.recorded.isEmpty)
    }

    func testPartialDecisionResponseKeepsIssuedPaperAndConsumesNonce() throws {
        let action = try JSONDecoder().decode(PublicEstimateAction.self, from: Data(actionJSON.utf8))
        let patch = try JSONDecoder().decode(PublicEstimateActionPatch.self, from: Data(#"{"status":"approved"}"#.utf8))
        let updated = action.applying(
            patch,
            after: .approvePlainly(revisionNumber: 7, nonce: "nonce-value-123")
        )

        XCTAssertEqual(updated.status, .approved)
        XCTAssertEqual(updated.html, action.html)
        XCTAssertEqual(updated.revisionNumber, action.revisionNumber)
        XCTAssertNil(updated.nonce)
    }

    func testActionModelLoadsPublicEstimateWithoutRequiringWorkspaceState() async throws {
        let api = APIClient(session: URLProtocolFixture.session([.init(200, actionJSON)]), baseURL: "https://app.thorbis.com")
        let model = PublicEstimateActionModel()

        await model.load(api: api, token: "issued_token-1")

        XCTAssertEqual(model.action?.title, "Condenser replacement")
        XCTAssertEqual(model.action?.status, .sent)
        XCTAssertNil(model.loadError)
        XCTAssertNil(model.unavailableMessage)
        XCTAssertFalse(URLProtocolFixture.recorded[0].handlesCookies)
    }

    func testTokenSwitchStartsNewLoadAndIgnoresLatePreviousResponse() async throws {
        let firstGate = URLProtocolFixture.Gate()
        let secondJSON = actionJSON.replacingOccurrences(
            of: "\"title\":\"Condenser replacement\"",
            with: "\"title\":\"Second estimate\""
        )
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, actionJSON, gate: firstGate),
            .init(200, secondJSON)
        ]), baseURL: "https://app.thorbis.com")
        let model = PublicEstimateActionModel()

        let firstLoad = Task { await model.load(api: api, token: "first-token") }
        for _ in 0..<100 where URLProtocolFixture.recorded.count < 1 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(URLProtocolFixture.recorded.first?.url?.path, "/v1/public/document-actions/first-token")

        let secondLoad = Task { await model.load(api: api, token: "second-token") }
        for _ in 0..<100 where URLProtocolFixture.recorded.count < 2 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.url?.path), [
            "/v1/public/document-actions/first-token",
            "/v1/public/document-actions/second-token"
        ])
        await secondLoad.value
        XCTAssertEqual(model.action?.title, "Second estimate")

        firstGate.release()
        await firstLoad.value
        XCTAssertEqual(model.action?.title, "Second estimate")
    }

    func testSwitchingTokenClearsPreviousEstimateAndCustomerDraft() async throws {
        let secondGate = URLProtocolFixture.Gate()
        let secondJSON = actionJSON.replacingOccurrences(
            of: "\"title\":\"Condenser replacement\"",
            with: "\"title\":\"Second estimate\""
        )
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, actionJSON),
            .init(200, secondJSON, gate: secondGate)
        ]), baseURL: "https://app.thorbis.com")
        let model = PublicEstimateActionModel()
        await model.load(api: api, token: "first-token")
        model.selectedOptionID = "option-1"
        model.signerName = "Hayley Wade"
        model.consent = true
        model.changeMessage = "Please clarify the model."

        let secondLoad = Task { await model.load(api: api, token: "second-token") }
        for _ in 0..<100 where URLProtocolFixture.recorded.count < 2 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNil(model.action)
        XCTAssertNil(model.selectedOptionID)
        XCTAssertEqual(model.signerName, "")
        XCTAssertFalse(model.consent)
        XCTAssertEqual(model.changeMessage, "")

        secondGate.release()
        await secondLoad.value
        XCTAssertEqual(model.action?.title, "Second estimate")
    }

    func testDecisionResponseCannotOverwriteEstimateOpenedWhileItWasSubmitting() async throws {
        let approvalGate = URLProtocolFixture.Gate()
        let secondJSON = actionJSON.replacingOccurrences(
            of: "\"title\":\"Condenser replacement\"",
            with: "\"title\":\"Second estimate\""
        )
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, actionJSON),
            .init(200, #"{"status":"declined"}"#, gate: approvalGate),
            .init(200, secondJSON)
        ]), baseURL: "https://app.thorbis.com")
        let model = PublicEstimateActionModel()
        await model.load(api: api, token: "first-token")

        let oldDecision = Task {
            await model.submit(.decline(revisionNumber: 7, nonce: "nonce-value-123"), api: api, token: "first-token")
        }
        for _ in 0..<100 where URLProtocolFixture.recorded.count < 2 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(model.isSubmitting)

        await model.load(api: api, token: "second-token")
        XCTAssertEqual(model.action?.title, "Second estimate")
        XCTAssertFalse(model.isSubmitting)

        approvalGate.release()
        await oldDecision.value
        XCTAssertEqual(model.action?.title, "Second estimate")
        XCTAssertEqual(model.action?.status, .sent)
    }

    func testActionModelSubmitsRequestChangesAndPreservesPaperOnPartialResponse() async throws {
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, actionJSON),
            .init(200, #"{"status":"changes_requested"}"#)
        ]), baseURL: "https://app.thorbis.com")
        let model = PublicEstimateActionModel()
        await model.load(api: api, token: "issued_token-1")
        model.changeMessage = "Please clarify the condenser model."

        await model.submit(
            .requestChanges(revisionNumber: 7, nonce: "nonce-value-123", message: model.changeMessage),
            api: api,
            token: "issued_token-1"
        )

        XCTAssertEqual(model.action?.status, .changesRequested)
        XCTAssertEqual(model.action?.html, "<h1>Estimate</h1>")
        XCTAssertNil(model.action?.nonce)
        XCTAssertNil(model.actionError)
        XCTAssertEqual(model.changeMessage, "")
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.url?.path), [
            "/v1/public/document-actions/issued_token-1",
            "/v1/public/document-actions/issued_token-1/request-changes"
        ])
        XCTAssertFalse(URLProtocolFixture.recorded[1].handlesCookies)
    }

    func testActionModelRejectsDecisionForOlderRevisionBeforeSending() async throws {
        let api = APIClient(session: URLProtocolFixture.session([.init(200, actionJSON)]), baseURL: "https://app.thorbis.com")
        let model = PublicEstimateActionModel()
        await model.load(api: api, token: "issued_token-1")

        await model.submit(.decline(revisionNumber: 6, nonce: "nonce-value-123"), api: api, token: "issued_token-1")

        XCTAssertEqual(URLProtocolFixture.recorded.count, 1)
        XCTAssertNotNil(model.action)
        XCTAssertNotNil(model.actionError)
    }

    func testActionModelClearsStaleEstimateAfterConflictAndKeepsRetryableErrorInline() async throws {
        let staleAPI = APIClient(session: URLProtocolFixture.session([
            .init(200, actionJSON),
            .init(409, #"{"title":"Stale estimate","status":409,"detail":"Revision changed"}"#)
        ]), baseURL: "https://app.thorbis.com")
        let staleModel = PublicEstimateActionModel()
        await staleModel.load(api: staleAPI, token: "issued_token-1")
        await staleModel.submit(.decline(revisionNumber: 7, nonce: "nonce-value-123"), api: staleAPI, token: "issued_token-1")
        XCTAssertNil(staleModel.action)
        XCTAssertNotNil(staleModel.unavailableMessage)

        let retryableAPI = APIClient(session: URLProtocolFixture.session([
            .init(200, actionJSON),
            .init(503, #"{"title":"Service unavailable","status":503,"detail":"Try again."}"#),
            URLProtocolFixture.offline
        ]), baseURL: "https://app.thorbis.com")
        let retryableModel = PublicEstimateActionModel()
        await retryableModel.load(api: retryableAPI, token: "issued_token-1")
        await retryableModel.submit(.decline(revisionNumber: 7, nonce: "nonce-value-123"), api: retryableAPI, token: "issued_token-1")
        XCTAssertEqual(retryableModel.action?.status, .sent)
        XCTAssertEqual(retryableModel.actionError, "We couldn\u{2019}t confirm your answer. Check this estimate again when you have signal.")
        XCTAssertFalse(retryableModel.canAnswer)
        XCTAssertTrue(retryableModel.needsRefresh)
        XCTAssertNil(retryableModel.unavailableMessage)
    }

    func testUnsupportedCurrencyCannotBeApprovedThroughReadinessChecks() throws {
        let json = actionJSON.replacingOccurrences(of: "\"currency\":\"USD\"", with: "\"currency\":\"EUR\"")
        let action = try JSONDecoder().decode(PublicEstimateAction.self, from: Data(json.utf8))
        XCTAssertFalse(action.canApprove(signerName: "A Customer", consent: true, selectedOptionID: nil))
        XCTAssertFalse(action.canApprovePlainly)
    }

    func testModelDoesNotSubmitApprovalForUnsupportedCurrency() async {
        let response = actionJSON.replacingOccurrences(of: "\"currency\":\"USD\"", with: "\"currency\":\"EUR\"")
        let api = APIClient(session: URLProtocolFixture.session([.init(200, response)]), baseURL: "https://app.thorbis.com")
        let model = PublicEstimateActionModel()
        await model.load(api: api, token: "issued_token-1")
        await model.submit(.approve(revisionNumber: 7, nonce: "nonce-value-123", contentHash: "issued-content-hash-12345", signerName: "A Customer", consentVersion: "estimate-approval-v1", consent: true, optionID: nil), api: api, token: "issued_token-1")
        XCTAssertEqual(URLProtocolFixture.recorded.count, 1)
        XCTAssertTrue(model.actionError?.contains("verify the estimate amount") == true)
    }

    private var officeEditJSON: String {
        actionJSON
            .replacingOccurrences(of: #""status":"sent""#, with: #""status":"changes_requested","companyUpdating":true"#)
            .replacingOccurrences(of: #""allowedActions":["approve","decline","request_changes"],"nonce":"nonce-value-123""#, with: #""allowedActions":["view"]"#)
    }

    func testOnlyAnOfficeEditHasTheUpdatingLabelIncludingAfterAPartialReply() throws {
        let customerJSON = officeEditJSON.replacingOccurrences(of: #","companyUpdating":true"#, with: "")
        let customer = try JSONDecoder().decode(PublicEstimateAction.self, from: Data(customerJSON.utf8))
        let office = try JSONDecoder().decode(PublicEstimateAction.self, from: Data(officeEditJSON.utf8))
        XCTAssertEqual(customer.status, office.status)
        XCTAssertFalse(customer.isBeingUpdated)
        XCTAssertTrue(office.isBeingUpdated)
        XCTAssertFalse(office.signingOffered)
        XCTAssertFalse(office.canRequestChanges)
        XCTAssertFalse(office.canDecline)
        let current = try JSONDecoder().decode(PublicEstimateAction.self, from: Data(actionJSON.utf8))
        let patch = try JSONDecoder().decode(PublicEstimateActionPatch.self, from: Data(#"{"status":"changes_requested","companyUpdating":true}"#.utf8))
        let updated = current.applying(patch, after: .requestChanges(revisionNumber: 7, nonce: "nonce-value-123", message: nil))
        XCTAssertTrue(updated.isBeingUpdated)
        XCTAssertNil(updated.nonce)
    }

    func testWithdrawingThePaperReadsTheOfficeEditWithoutRepeatingTheDecision() async throws {
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, actionJSON),
            .init(409, #"{"status":409,"code":"withdrawn","title":"Conflict"}"#),
            .init(200, officeEditJSON)
        ]), baseURL: "https://app.thorbis.com")
        let model = PublicEstimateActionModel()
        await model.load(api: api, token: "issued_token-1")
        model.changeMessage = "Change the size"
        await model.submit(.requestChanges(revisionNumber: 7, nonce: "nonce-value-123", message: model.changeMessage),
                           api: api, token: "issued_token-1")

        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET", "POST", "GET"])
        XCTAssertEqual(URLProtocolFixture.recorded.last?.url?.path, "/v1/public/document-actions/issued_token-1")
        XCTAssertTrue(URLProtocolFixture.recorded.allSatisfy { !$0.handlesCookies })
        XCTAssertEqual(model.action?.status, .changesRequested)
        XCTAssertNil(model.action?.nonce)
        XCTAssertNil(model.unavailableMessage)
        XCTAssertNotNil(model.actionError, "A withdrawn paper did not save the customer's request")
        XCTAssertEqual(model.changeMessage, "Change the size")
    }

    func testASecondPhoneRotatesTheNonceWithoutRepeatingOrConsentingToAnAnswer() async throws {
        let refreshed = actionJSON.replacingOccurrences(of: "nonce-value-123", with: "nonce-current-456")
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, actionJSON),
            .init(409, #"{"status":409,"code":"nonce","title":"Conflict"}"#),
            .init(200, refreshed)
        ]), baseURL: "https://app.thorbis.com")
        let model = PublicEstimateActionModel()
        await model.load(api: api, token: "issued_token-1")
        model.signerName = "A Customer"
        model.consent = true
        await model.submit(.approve(revisionNumber: 7, nonce: "nonce-value-123", contentHash: "issued-content-hash-12345",
                                    signerName: model.signerName, consentVersion: "estimate-approval-v1", consent: true, optionID: nil),
                           api: api, token: "issued_token-1")

        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET", "POST", "GET"])
        XCTAssertEqual(model.action?.status, .sent)
        XCTAssertEqual(model.action?.nonce, "nonce-current-456")
        XCTAssertFalse(model.consent)
        XCTAssertEqual(model.signerName, "A Customer")
        XCTAssertNotNil(model.actionError)
        XCTAssertNil(model.unavailableMessage)
    }

    func testALostDecisionReadsTheAnswerWithoutAnotherPost() async throws {
        for reply in [URLProtocolFixture.Reply(503, #"{"title":"Service unavailable","status":503}"#),
                      .init(200, "{}"), .init(200, "incomplete")] {
            let answered = actionJSON.replacingOccurrences(of: #""status":"sent""#, with: #""status":"approved""#)
            let api = APIClient(session: URLProtocolFixture.session([
                .init(200, actionJSON), reply, .init(200, answered)
            ]), baseURL: "https://app.thorbis.com")
            let model = PublicEstimateActionModel()
            await model.load(api: api, token: "issued_token-1")
            await model.submit(.decline(revisionNumber: 7, nonce: "nonce-value-123"), api: api, token: "issued_token-1")
            XCTAssertEqual(model.action?.status, .approved, "Only the server can say what answer was saved")
            XCTAssertNotNil(model.actionError, "The decline on this phone did not go through")
            XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET", "POST", "GET"])
        }
    }

    func testARefusedDecisionStaysBlockedUntilThePaperCanBeReadAgain() async throws {
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, actionJSON),
            .init(409, #"{"status":409,"code":"signing_required","title":"Conflict"}"#),
            URLProtocolFixture.offline,
            .init(200, officeEditJSON)
        ]), baseURL: "https://app.thorbis.com")
        let model = PublicEstimateActionModel()
        await model.load(api: api, token: "issued_token-1")
        await model.submit(.decline(revisionNumber: 7, nonce: "nonce-value-123"), api: api, token: "issued_token-1")
        XCTAssertNotNil(model.action, "The issued paper should still be readable while disconnected")
        XCTAssertNotNil(model.actionError)
        XCTAssertNil(model.unavailableMessage)
        await model.submit(.decline(revisionNumber: 7, nonce: "nonce-value-123"), api: api, token: "issued_token-1")
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET", "POST", "GET"])
        await model.load(api: api, token: "issued_token-1")
        XCTAssertEqual(model.action?.status, .changesRequested)
        XCTAssertFalse(model.canAnswer)
        XCTAssertNil(model.actionError)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET", "POST", "GET", "GET"])
    }

    func testRepeatedOfflineReadsNeverLoseThePaperOrCarryADraftOntoANewRevision() async throws {
        let newer = actionJSON.replacingOccurrences(of: #""revisionNumber":7"#, with: #""revisionNumber":8"#)
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, actionJSON),
            .init(409, #"{"status":409,"code":"nonce","title":"Conflict"}"#),
            URLProtocolFixture.offline, URLProtocolFixture.offline, .init(200, newer)
        ]), baseURL: "https://app.thorbis.com")
        let model = PublicEstimateActionModel()
        let token = "issued_token-1"
        XCTAssertFalse(model.canAnswer)
        await model.load(api: api, token: token)
        model.signerName = "A Customer"
        model.changeMessage = "Replace the smaller item"
        model.consent = true
        await model.submit(.decline(revisionNumber: 7, nonce: "nonce-value-123"), api: api, token: token)
        await model.load(api: api, token: token)
        XCTAssertEqual(model.action?.revisionNumber, 7)
        XCTAssertFalse(model.canAnswer)
        XCTAssertNotNil(model.actionError)
        XCTAssertNil(model.loadError)
        XCTAssertEqual(model.changeMessage, "Replace the smaller item")
        XCTAssertFalse(model.consent)
        await model.load(api: api, token: token)
        XCTAssertEqual(model.action?.revisionNumber, 8)
        XCTAssertTrue(model.canAnswer)
        XCTAssertEqual(model.signerName, "")
        XCTAssertEqual(model.changeMessage, "")
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET", "POST", "GET", "GET", "GET"])
    }

    func testAMismatchedDecisionReceiptCannotBeAppliedToTheIssuedPaper() async throws {
        for receipt in [
            #"{"status":"declined","revisionNumber":8}"#,
            #"{"status":"declined","contentHash":"other-content-hash"}"#,
            #"{"status":"declined","kind":"invoice"}"#,
            #"{"status":"sent"}"#,
            #"{"status":"approved"}"#
        ] {
            let api = APIClient(session: URLProtocolFixture.session([
                .init(200, actionJSON), .init(200, receipt), .init(200, officeEditJSON)
            ]), baseURL: "https://app.thorbis.com")
            let model = PublicEstimateActionModel()
            await model.load(api: api, token: "issued_token-1")
            await model.submit(.decline(revisionNumber: 7, nonce: "nonce-value-123"), api: api, token: "issued_token-1")
            XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET", "POST", "GET"])
            XCTAssertEqual(model.action?.isBeingUpdated, true)
            XCTAssertEqual(model.action?.revisionNumber, 7)
            XCTAssertEqual(model.action?.contentHash, "issued-content-hash-12345")
            XCTAssertFalse(model.canAnswer)
        }
    }

    func testADeclineConfirmedOnAnotherPhoneIsNotShownAsAnUnansweredEstimate() async throws {
        let declined = actionJSON.replacingOccurrences(of: #""status":"sent""#, with: #""status":"declined""#)
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, actionJSON), .init(409, #"{"status":409,"code":"nonce","title":"Conflict"}"#),
            .init(200, declined)
        ]), baseURL: "https://app.thorbis.com")
        let model = PublicEstimateActionModel()
        await model.load(api: api, token: "issued_token-1")
        await model.submit(.decline(revisionNumber: 7, nonce: "nonce-value-123"), api: api, token: "issued_token-1")
        XCTAssertEqual(model.action?.status, .declined)
        XCTAssertFalse(model.canAnswer)
        XCTAssertNil(model.actionError)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET", "POST", "GET"])
    }

    func testAnOfficeEditCannotBeUsedAsAReceiptForThisCustomersMessage() async throws {
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, actionJSON),
            .init(200, #"{"status":"changes_requested","companyUpdating":true}"#),
            .init(200, officeEditJSON)
        ]), baseURL: "https://app.thorbis.com")
        let model = PublicEstimateActionModel()
        await model.load(api: api, token: "issued_token-1")
        model.changeMessage = "Please make it smaller"
        await model.submit(.requestChanges(revisionNumber: 7, nonce: "nonce-value-123", message: model.changeMessage),
                           api: api, token: "issued_token-1")
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET", "POST", "GET"])
        XCTAssertEqual(model.action?.isBeingUpdated, true)
        XCTAssertEqual(model.changeMessage, "Please make it smaller")
        XCTAssertNotNil(model.actionError)
    }

    func testAnExpiredLinkClearsTheDraftAndDoesNotLetAnotherAnswerThrough() async throws {
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, actionJSON), .init(410, #"{"status":410,"title":"Gone"}"#)
        ]), baseURL: "https://app.thorbis.com")
        let model = PublicEstimateActionModel()
        await model.load(api: api, token: "issued_token-1")
        model.signerName = "A Customer"
        model.consent = true
        model.changeMessage = "Smaller"
        await model.load(api: api, token: "issued_token-1")
        XCTAssertNil(model.action)
        XCTAssertNotNil(model.unavailableMessage)
        XCTAssertFalse(model.canAnswer)
        XCTAssertEqual(model.signerName, "")
        XCTAssertFalse(model.consent)
        XCTAssertEqual(model.changeMessage, "")
    }

    func testALateDecisionReadCannotReplaceAnotherCustomersPaper() async throws {
        let gate = URLProtocolFixture.Gate()
        let other = actionJSON.replacingOccurrences(of: "Condenser replacement", with: "Second estimate")
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, actionJSON),
            .init(409, #"{"status":409,"code":"decision_conflict","title":"Conflict"}"#),
            .init(200, officeEditJSON, gate: gate),
            .init(200, other)
        ]), baseURL: "https://app.thorbis.com")
        let model = PublicEstimateActionModel()
        await model.load(api: api, token: "first-token")
        let submit = Task {
            await model.submit(.decline(revisionNumber: 7, nonce: "nonce-value-123"), api: api, token: "first-token")
        }
        for _ in 0..<100 where URLProtocolFixture.recorded.count < 3 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        guard URLProtocolFixture.recorded.count == 3 else {
            gate.release()
            return XCTFail("The phone must read the answer before presenting an outcome")
        }
        await model.load(api: api, token: "second-token")
        gate.release()
        await submit.value
        XCTAssertEqual(model.action?.title, "Second estimate")
        XCTAssertEqual(model.action?.status, .sent)
        XCTAssertNil(model.actionError)
        XCTAssertNil(model.unavailableMessage)
        XCTAssertFalse(model.isSubmitting)
    }

    // MARK: What a newer server sends: lines in every option, the paper, and who already answered

    private let listedOptions = #"[{"id":"option-1","title":"Standard","description":"","totalAmount":4200,"currency":"USD","lines":[{"id":"l1","description":"Replace condenser","quantity":2,"unitPrice":2100}]},{"id":"option-2","title":"Full system","description":"New unit","totalAmount":9900,"currency":"USD","lines":[{"id":"l2","description":"New system","quantity":1,"unitPrice":9900}]}]"#
    private let paperJSON = #","paper":{"reference":"EST-1-R7","business":{"name":"Lone Star","address":[],"contact":[],"licenses":[{"label":"","value":"License M-12345"}]},"sentOn":"December 26, 2026","terms":"Due on completion."}"#

    func testAnOptionSaysWhatIsInItAndAnOlderServerStillOpens() throws {
        let listed = try makeAction(options: listedOptions, plain: false, scope: "[]", paper: paperJSON)
        XCTAssertEqual(listed.options?.map { $0.lines?.map(\.description) }, [["Replace condenser"], ["New system"]])
        XCTAssertTrue(listed.optionsListed)
        XCTAssertTrue(listed.isDrawn)
        XCTAssertTrue(listed.signingOffered)
        XCTAssertFalse(listed.approvalIsHeld)
        XCTAssertTrue(listed.canApprove(signerName: "Dana Reyes", consent: true, selectedOptionID: "option-2"))
        XCTAssertEqual(listed.paper?.terms, "Due on completion.")
        XCTAssertEqual(listed.paper?.business?.licenseText, "License M-12345")

        let older = try makeAction(options: #"[{"id":"option-1","title":"Standard","description":"","totalAmount":4200,"currency":"USD"}]"#, plain: false, scope: "[]")
        XCTAssertNil(older.options?.first?.lines)
        XCTAssertNil(older.paper)
        XCTAssertFalse(older.isDrawn, "Without its lines and paper the issued page stands in")
        XCTAssertTrue(older.signingOffered)
    }

    func testThePaperIsDrawnOnlyWhenAllOfTheWorkCanBeRead() throws {
        XCTAssertTrue(try makeAction(options: "[]", paper: paperJSON).isDrawn)
        XCTAssertFalse(try makeAction(options: "[]").isDrawn)
        XCTAssertFalse(try makeAction(options: "[]", scope: "[]", paper: paperJSON).isDrawn)
        let oneUnlisted = listedOptions.replacingOccurrences(of: #","lines":[{"id":"l2","description":"New system","quantity":1,"unitPrice":9900}]"#, with: "")
        XCTAssertFalse(try makeAction(options: oneUnlisted, scope: "[]", paper: paperJSON).isDrawn)
    }

    func testAnEstimateThatCantBeSignedRightNowSaysSo() throws {
        XCTAssertTrue(try makeAction(options: listedOptions, signed: false, plain: false, scope: "[]", paper: paperJSON).approvalIsHeld)
        XCTAssertFalse(try makeAction(options: "[]", signed: false).approvalIsHeld, "Approving without a signature is still offered")
    }

    func testAnApprovalKeepsThePaperAndTakesTheNewOne() throws {
        let action = try makeAction(options: listedOptions, plain: false, scope: "[]", paper: paperJSON)
        let decision = PublicEstimateActionDecision.decline(revisionNumber: 7, nonce: "nonce-value-123")
        let bare = try JSONDecoder().decode(PublicEstimateActionPatch.self, from: Data(#"{"status":"declined"}"#.utf8))
        XCTAssertEqual(action.applying(bare, after: decision).paper, action.paper)
        let signed = try JSONDecoder().decode(PublicEstimateActionPatch.self, from: Data(#"{"status":"approved","acceptance":{"id":"a","optionId":"option-2","signerName":"Dana Reyes","acceptedAt":"2026-12-26T10:00:00Z","totalAmount":9900},"paper":{"reference":"EST-1-R7","signedBy":"Dana Reyes"}}"#.utf8))
        let approved = action.applying(signed, after: decision)
        XCTAssertEqual(approved.paper?.signedBy, "Dana Reyes")
        XCTAssertEqual(approved.approvedOption?.title, "Full system")
    }

    func testAnEstimateSomebodyElseAnsweredShowsTheServersSentenceAndTheAnswer() async throws {
        let answered = actionJSON
            .replacingOccurrences(of: #""status":"sent""#, with: #""status":"approved""#)
            .replacingOccurrences(of: #","nonce":"nonce-value-123""#, with: "")
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, actionJSON),
            .init(409, #"{"title":"Conflict","status":409,"code":"already_decided","detail":"This estimate was already approved by Dana Reyes."}"#),
            .init(200, answered)
        ]), baseURL: "https://app.thorbis.com")
        let model = PublicEstimateActionModel()
        await model.load(api: api, token: "issued_token-1")
        model.changeMessage = "Use the smaller unit."

        await model.submit(.decline(revisionNumber: 7, nonce: "nonce-value-123"), api: api, token: "issued_token-1")

        XCTAssertEqual(model.alreadyDecided, "This estimate was already approved by Dana Reyes.")
        XCTAssertEqual(model.action?.status, .approved)
        XCTAssertNil(model.actionError)
        XCTAssertNil(model.unavailableMessage)
        XCTAssertEqual(model.changeMessage, "")
        XCTAssertFalse(model.isSubmitting)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.url?.path), [
            "/v1/public/document-actions/issued_token-1",
            "/v1/public/document-actions/issued_token-1/decline",
            "/v1/public/document-actions/issued_token-1"
        ])
    }

    func testWithoutSignalTheSentenceStandsAloneAndNothingElseCanBeAnswered() async throws {
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, actionJSON),
            .init(409, #"{"title":"Conflict","status":409,"code":"already_decided","detail":"This estimate was already declined."}"#),
            .init(503, #"{"title":"Service unavailable","status":503}"#)
        ]), baseURL: "https://app.thorbis.com")
        let model = PublicEstimateActionModel()
        await model.load(api: api, token: "issued_token-1")
        await model.submit(.requestChanges(revisionNumber: 7, nonce: "nonce-value-123", message: "Smaller"), api: api, token: "issued_token-1")

        XCTAssertEqual(model.alreadyDecided, "This estimate was already declined.")
        XCTAssertEqual(model.action?.status, .sent)
        let sent = URLProtocolFixture.recorded.count
        await model.submit(.decline(revisionNumber: 7, nonce: "nonce-value-123"), api: api, token: "issued_token-1")
        XCTAssertEqual(URLProtocolFixture.recorded.count, sent, "A decided estimate takes no second answer from this phone")
    }

    func testTheCustomerReadsWhoAnsweredAlsoOnTheTechniciansPhone() {
        let decided = Problem(title: "Conflict", status: 409, detail: "This estimate was already approved by Dana Reyes.", code: "already_decided")
        XCTAssertEqual(decided.alreadyDecidedSentence, "This estimate was already approved by Dana Reyes.")
        XCTAssertEqual(Problem(title: "Conflict", status: 409, detail: nil, code: "already_decided").alreadyDecidedSentence, "This estimate already has an answer.")
        XCTAssertNil(Problem(title: "Conflict", status: 409, detail: "This page is out of date. Open the link again.", code: "nonce").alreadyDecidedSentence)
        XCTAssertNil(URLError(.timedOut).alreadyDecidedSentence)
    }

    private func makeAction(
        options: String,
        signed: Bool = true,
        plain: Bool = true,
        scope: String = #"[{"id":"line-1","description":"Replace condenser","quantity":1,"unitPrice":4200}]"#,
        paper: String = ""
    ) throws -> PublicEstimateAction {
        var json = actionJSON
            .replacingOccurrences(of: "\"options\":[]", with: "\"options\":\(options)")
            .replacingOccurrences(of: "\"scopeLines\":[]", with: "\"scopeLines\":\(scope)")
            .replacingOccurrences(of: "\"approvalWithoutSignatureAllowed\":true", with: "\"approvalWithoutSignatureAllowed\":\(plain)")
        if !signed {
            json = json.replacingOccurrences(of: ",\"consentVersion\":\"estimate-approval-v1\",\"consentText\":\"I approve this estimate.\"", with: "")
        }
        if !paper.isEmpty { json = String(json.dropLast()) + paper + "}" }
        return try JSONDecoder().decode(PublicEstimateAction.self, from: Data(json.utf8))
    }

    private var actionJSON: String {
        #"{"kind":"estimate","title":"Condenser replacement","status":"sent","revisionNumber":7,"contentHash":"issued-content-hash-12345","allowedActions":["approve","decline","request_changes"],"nonce":"nonce-value-123","totalAmount":4200,"currency":"USD","html":"<h1>Estimate</h1>","approvalWithoutSignatureAllowed":true,"scopeLines":[],"options":[],"consentVersion":"estimate-approval-v1","consentText":"I approve this estimate."}"#
    }
}
