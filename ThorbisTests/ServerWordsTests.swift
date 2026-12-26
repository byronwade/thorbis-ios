import XCTest
@testable import Thorbis

/// What a refused or failed request says to a person. The sentences are the ones the server
/// really answers (services/api problems.ts, packages/validation, packages/permissions,
/// domains/jobs, domains/invoicing, domains/scheduling and domains/communications).
final class ServerWordsTests: XCTestCase {
    private func words(_ status: Int?, _ detail: String?, title: String? = nil, category: String? = nil, errors: [ProblemIssue]? = nil) -> String {
        let problem = Problem(title: title, status: status, detail: detail, category: category, errors: errors)
        XCTAssertEqual(problem.localizedDescription, problem.plainMessage(), "Every screen says the same")
        return problem.localizedDescription
    }

    // MARK: One sentence for each kind of failure, whatever the server wrote

    func testAnOutageNeverShowsTheServersText() {
        for (status, detail) in [(500, nil), (502, "durable media storage is not configured"), (503, "command capacity is exhausted on this instance; retry shortly"),
                                 (504, "Something went wrong"), (599, nil)] as [(Int, String?)] {
            XCTAssertEqual(words(status, detail, title: "internal", category: "internal"), "Thorbis couldn\u{2019}t answer just now. Try again in a minute.")
        }
    }

    func testTooManyTriesAndATimeout() {
        XCTAssertEqual(words(429, "command rate limit exceeded; retry after 30s", title: "rate limited"), "Too many tries. Wait a few minutes, then try again.")
        XCTAssertEqual(words(408, "request body was not received within 10000 ms", title: "timeout"), "That took too long to send. Check your signal and try again.")
    }

    func testAnEndedSignInKeepsOnlyAReasonWrittenForPeople() {
        XCTAssertEqual(words(401, "authentication required", title: "authorization"), "Your session expired. Sign in again.")
        XCTAssertEqual(words(401, nil), "Your session expired. Sign in again.")
        XCTAssertEqual(words(401, "Invalid email or password", title: "INVALID_EMAIL_OR_PASSWORD"), "Invalid email or password")
    }

    func testARefusedPermissionNamesNoPermission() {
        for detail in ["not permitted: job.note (out_of_scope)", "not permitted: job.assign (no_grant)", "estimate.create", "out_of_scope",
                       "invoice.payment.create permission required", "missing customer.view", nil] {
            XCTAssertEqual(words(403, detail, title: "authorization", category: "authorization"), "Your role can\u{2019}t do this. Ask your office for access.")
        }
        XCTAssertEqual(words(403, "You can no longer see this job's follow-ups", title: "Forbidden"), "You can no longer see this job's follow-ups")
        XCTAssertEqual(Problem(title: nil, status: 403, detail: "not permitted: job.view (out_of_scope)").plainMessage(subject: "your jobs"),
                       "Ask your office for access to your jobs.")
    }

    func testAFeatureThatIsOff() {
        for detail in ["invoice_revisions is not released to this organization", "this organization is not entitled to estimates"] {
            XCTAssertEqual(words(403, detail, title: "feature unavailable", category: "feature_unavailable"), "This isn\u{2019}t turned on for your company. Ask your office.")
        }
        XCTAssertEqual(words(403, "Customers are not on for this company.", category: "feature_unavailable"), "Customers are not on for this company.")
    }

    func testAMissingRecordShowsNoID() {
        XCTAssertEqual(words(404, "job not found: 019f0000-0000-7000-8000-0000000000a1", title: "not found"), "This was moved or deleted. Go back and refresh.")
        XCTAssertEqual(words(404, nil, title: "Not found"), "This was moved or deleted. Go back and refresh.")
        XCTAssertEqual(words(404, "Job not found", title: "Not Found"), "Job not found")
    }

    // MARK: Developer sentences

    func testAnOverpaymentIsInDollars() {
        XCTAssertEqual(words(409, "overpayment: total 29000, already paid 10000, attempted 999900", title: "conflict"),
                       "$9,999.00 is more than what\u{2019}s owed. The most you can take is $190.00.")
        XCTAssertEqual(words(409, "overpayment: total 29000, already paid 29000, attempted 1"), "This invoice is already paid in full, so no more can be taken.")
    }

    func testAJobThatMovedOn() {
        XCTAssertEqual(words(409, "cannot move job from completed to en_route; allowed: (none \u{2014} terminal state)", title: "conflict"),
                       "This job is already finished, so it can\u{2019}t change now. Refresh to see the latest.")
        XCTAssertEqual(words(409, "cannot move job from paused to dispatched; allowed: in_progress, canceled"),
                       "This job is on hold now, so it can\u{2019}t go to dispatched. Refresh to see the latest.")
        XCTAssertEqual(words(409, "cannot complete a job in status canceled"), "This job is canceled now, so that can\u{2019}t be done. Refresh to see the latest.")
        XCTAssertEqual(words(409, "cannot acknowledge checks on a completed job"), "This job is finished now, so that can\u{2019}t be done. Refresh to see the latest.")
        XCTAssertEqual(words(409, "cannot apply payment to invoice in status void"), "This invoice is void now, so that can\u{2019}t be done. Refresh to see the latest.")
        XCTAssertEqual(words(409, "cannot dispatch an unassigned job \u{2014} assign a technician first"), "Assign a technician first, then dispatch this job.")
    }

    func testWhatAJobStillNeedsBeforeItIsFinished() {
        XCTAssertEqual(words(409, "closeout policy blocks completion: required check not acknowledged: Clean area (next: acknowledge_check:clean_area)", title: "conflict"),
                       "Before you finish this job: check off \u{201C}Clean area\u{201D}.")
        XCTAssertEqual(words(409, "closeout policy blocks completion: company policy requires at least one job note before completion (next: add_job_note); company policy requires 3 photo(s); the job has 1 (next: add_job_photo); customer authorization is missing or does not match this job and signed estimate revision (next: collect_customer_authorization)"),
                       "Before you finish this job: add a note, add 2 more photos, and get the customer\u{2019}s signature.")
        XCTAssertEqual(words(409, "closeout policy blocks completion: company policy requires 1 photo(s); the job has 0 (next: add_job_photo); canonical invoice evidence shows an unpaid balance remains (next: collect_payment)"),
                       "Before you finish this job: add 1 photo and collect what\u{2019}s owed.")
        XCTAssertEqual(words(409, "closeout policy blocks completion: something new"), "This job isn\u{2019}t ready to finish. Refresh it to see what\u{2019}s left.")
    }

    func testAFormNamesTheFieldToCheck() {
        XCTAssertEqual(words(400, "validation failed: email: Invalid email: Received \"danielle@\"", title: "validation", category: "validation"), "Check the email address and try again.")
        XCTAssertEqual(words(400, "validation failed: name: Invalid length: Expected >=1 but received 0; phone: Invalid length: Expected <=30 but received 44"),
                       "Keep the phone number to 30 characters. Check the name and try again.")
        XCTAssertEqual(words(400, "validation failed: customerId: Invalid UUID: Received \"x\""), "Something here isn\u{2019}t right. Check what you typed and try again.")
        XCTAssertEqual(words(400, "invalid", title: "validation", category: "validation", errors: [.init(path: "lines.0.unitPrice.amount", message: "Invalid type")]),
                       "Check the amount and try again.")
        XCTAssertEqual(words(400, nil, title: "validation", category: "validation", errors: [.init(path: "name", message: "Use letters, spaces and dashes only.")]),
                       "Use letters, spaces and dashes only.", "A reason written for people is kept")
    }

    func testEmailThatIsNotSetUp() {
        XCTAssertEqual(words(409, "email sending is not ready for this organization: sender_not_configured"),
                       "Your company\u{2019}s email isn\u{2019}t set up yet, so this can\u{2019}t be emailed. Ask your office to set it up.")
    }

    func testAChangeSomeoneElseMadeFirst() {
        XCTAssertEqual(words(409, "estimate revision changed: expected 1, current 2"), "Someone else changed this estimate. Please review the current estimate, then try again.")
        XCTAssertEqual(words(409, "estimate draft changed since it was read; reload it before sending"),
                       "Someone else changed this estimate. Please review the current estimate, then try again.")
        XCTAssertEqual(words(409, "stale invoice lines revision: expected 3, current 4; review the current invoice"),
                       "Someone else changed this invoice. Please review the current invoice, then try again.")
        XCTAssertEqual(words(409, nil, title: "conflict"), "Someone else changed this. Refresh to see the latest, then try again.")
        XCTAssertEqual(words(409, "booking intent was already used with different facts"), "This visit was already sent. Go back to see where it stands.")
    }

    // MARK: Everything else

    func testASentenceWrittenForPeoplePassesThrough() {
        for detail in ["This photo was archived.", "The payment cannot be greater than the invoice balance.", "A plan has that name.",
                       "An open pay link is for a different amount. Try again after it expires.", "the job is locked for billing",
                       "Send the receipt to danielle_marlowe@example.com first.",
                       "This was already saved with other details. Find it in the list before you create it again."] {
            XCTAssertEqual(words(409, detail, title: "conflict"), detail)
        }
        XCTAssertEqual(words(409, nil, title: "This job changed"), "This job changed")
    }

    func testARefusalThisAppDoesNotKnowLosesItsIDsAndCodes() {
        XCTAssertEqual(words(409, "estimate 019f0000-0000-7000-8000-0000000000e1 is already linked to another job"), "estimate is already linked to another job")
        XCTAssertEqual(words(409, "office_scheduling needs a customer"), "office scheduling needs a customer")
    }

    func testThisAppsOwnProblemsKeepTheirWords() {
        XCTAssertEqual(Problem(title: "Network error", status: nil, detail: "This needs a connection. Try again when you have signal.", transportFailure: true).localizedDescription,
                       "This needs a connection. Try again when you have signal.")
        XCTAssertEqual(Problem(title: "Storage unavailable", status: 502, detail: "Photos are kept on this phone.", wordsAreOurs: true).localizedDescription, "Photos are kept on this phone.")
        XCTAssertEqual(words(200, "The data couldn\u{2019}t be read because it isn\u{2019}t in the correct format.", title: "Invalid API response"),
                       Problem.unreadableAnswerWords)
        XCTAssertEqual(words(nil, nil), "That didn\u{2019}t go through. Try again.")
    }

    func testTheAnswerToASavedChangeReadsTheSame() {
        XCTAssertEqual(ServerWords.plain(category: "conflict", detail: "cannot move job from completed to en_route; allowed: (none \u{2014} terminal state)"),
                       "This job is already finished, so it can\u{2019}t change now. Refresh to see the latest.")
        XCTAssertEqual(ServerWords.plain(category: "authorization", detail: "not permitted: job.note (out_of_scope)"), "Your role can\u{2019}t do this. Ask your office for access.")
        XCTAssertEqual(ServerWords.plain(category: "conflict", detail: "Job is already completed"), "Job is already completed")
        XCTAssertEqual(ServerWords.plain(category: nil, detail: "Illegal transition"), "Illegal transition")
        XCTAssertEqual(ServerWords.plain(category: "not_found", detail: nil), "This was moved or deleted. Go back and refresh.")
    }
}
