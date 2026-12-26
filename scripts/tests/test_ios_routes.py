"""Tests for scripts/ios_routes.py: every path the app builds is on the web's route list (BYR-1965).

Each test writes a small Swift tree to a temporary folder, with the pinned copy of the web list,
and reads it with the script. The helper declarations below are the app's own, token for token,
so the pins in HELPERS and GUARDED hold for them too. The last test reads the real tree.
"""
import contextlib
import dataclasses
import hashlib
import io
import shutil
import subprocess
import tempfile
import unittest
import unittest.mock
from pathlib import Path

from scripts import ios_routes
from scripts.ios_routes import PH, ROOT, Pin, Unreadable, check, main, sha

API = "Thorbis/Sources/API.swift"
ROOT_ONLY = {(API, "sendData"): ("root", "every API request")}

API_SWIFT = r'''
import Foundation

@MainActor
final class APIClient {
    private let session = URLSession.shared

    func send<T: Decodable>(_ method: String, _ path: String, queryItems: [URLQueryItem] = [], cursor: String? = nil, authed: Bool = true) async throws -> T {
        let response = try await sendData(method, path, body: Optional<String>.none, queryItems: queryItems, cursor: cursor, authed: authed)
        return try decodeResponse(response)
    }

    func send<T: Decodable, B: Encodable>(_ method: String, _ path: String, body: B?) async throws -> T {
        let response = try await sendData(method, path, body: body)
        return try decodeResponse(response)
    }

    func sendPublic<T: Decodable>(_ method: String, _ path: String) async throws -> T {
        let response = try await sendData(method, path, body: Optional<String>.none, authed: false)
        return try decodeResponse(response)
    }

    func allPages<T: Codable>(_ path: String) async throws -> [T] {
        let page: Items<T> = try await send("GET", path, cursor: nil)
        return page.items
    }

    func documentData(_ path: String) async throws -> Data {
        let response = try await sendData("GET", path, body: Optional<String>.none, accept: "application/pdf")
        return response.data
    }

    func audioData(_ path: String) async throws -> Data {
        guard path.range(of: #"^/v1/calls/[0-9A-Fa-f-]{36}/recording$"#, options: .regularExpression) != nil else {
            throw Problem(title: "Invalid recording", status: nil, detail: path)
        }
        let response = try await sendData("GET", path, body: Optional<String>.none, accept: "audio/mpeg")
        guard response.contentType?.lowercased().hasPrefix("audio/") == true, !response.data.isEmpty,
              response.data.count <= 50 * 1024 * 1024 else {
            throw Problem(title: "Invalid recording", status: response.status, detail: "The server did not return audio.")
        }
        return response.data
    }

    nonisolated static func pathSegment(_ raw: String, invalid title: String = "Invalid record ID") throws -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard !raw.isEmpty, raw != ".", raw != "..",
              raw.unicodeScalars.allSatisfy({ unreserved.contains($0) })
        else { throw Problem(title: title, status: nil, detail: raw) }
        return raw
    }

    private func sendData<B: Encodable>(_ method: String, _ path: String, body: B?, queryItems: [URLQueryItem] = [], cursor: String? = nil, authed: Bool = true, accept: String = "application/json") async throws -> DataResponse {
        var origin = URLComponents()
        origin.path = path
        var req = URLRequest(url: origin.url!)
        req.httpMethod = method
        let (data, resp) = try await session.data(for: req)
        return DataResponse(data: data, response: resp)
    }
}
'''

HELPER_FILES = {
    "Thorbis/Sources/FieldAPI.swift": r'''
extension APIClient {
    private func fieldPath(_ base: String, id: String, suffix: String = "") throws -> String {
        guard UUID(uuidString: id) != nil else {
            throw Problem(title: "Invalid record ID", status: nil, detail: id)
        }
        return "\(base)/\(id)\(suffix)"
    }
    private func fieldContactPath(_ customerID: String, _ contactID: String) throws -> String {
        let customerPath = try fieldPath("/v1/customers", id: customerID)
        return try fieldPath("\(customerPath)/contacts", id: contactID)
    }
    private func fieldLocationPath(_ customerID: String, _ locationID: String) throws -> String {
        let customerPath = try fieldPath("/v1/customers", id: customerID)
        return try fieldPath("\(customerPath)/locations", id: locationID)
    }
}
''',
    "Thorbis/Sources/FinancialActionAPI.swift": r'''
extension APIClient {
    func financialPath(_ base: String, id: String, suffix: String) throws -> String {
        guard UUID(uuidString: id) != nil else {
            throw Problem(title: "Invalid financial record ID", status: nil, detail: id)
        }
        return "\(base)/\(id)\(suffix)"
    }
}
''',
    "Thorbis/Sources/JobActionAPI.swift": r'''
extension APIClient {
    private func jobActionPath(_ jobID: String, _ suffix: String) throws -> String {
        guard UUID(uuidString: jobID) != nil else {
            throw Problem(title: "Invalid job ID", status: nil, detail: jobID)
        }
        return "/v1/jobs/\(jobID)\(suffix)"
    }
}
''',
    "Thorbis/Sources/JobChecklistServer.swift": r'''
extension APIClient {
    private func checklistPath(job: String, run: String? = nil, _ suffix: String = "") throws -> String {
        guard UUID(uuidString: job) != nil, run.map({ UUID(uuidString: $0) != nil }) ?? true else {
            throw Problem(title: "Invalid record ID", status: nil, detail: run ?? job)
        }
        return "/v1/jobs/\(job)/checklist-runs" + (run.map { "/\($0)" } ?? "") + suffix
    }
    private func templatePath(_ id: String, _ suffix: String = "") throws -> String {
        guard UUID(uuidString: id) != nil else { throw Problem(title: "Invalid record ID", status: nil, detail: id) }
        return "/v1/jobs/checklist-templates/\(id)\(suffix)"
    }
}
''',
    "Thorbis/Sources/OfficeSlotQueue.swift": r'''
extension APIClient {
    private func officeReviewPath(_ id: String, _ suffix: String) throws -> String {
        guard UUID(uuidString: id) != nil else { throw Problem(title: "Invalid record ID", status: nil, detail: id) }
        return "/v1/scheduling/office-reviews/\(id)\(suffix)"
    }
}
''',
    "Thorbis/Sources/JobSavedViews.swift": r'''
extension APIClient {
    private func viewPath(_ id: String, _ suffix: String) throws -> String {
        guard JobSavedViewMapping.isViewID(id) else { throw Problem(title: "Invalid view", status: nil, detail: id) }
        return "/v1/views/\(id)\(suffix)"
    }
}
''',
    "Thorbis/Sources/PublicEstimateAction.swift": r'''
enum PublicEstimateActionLink {
    static func apiPath(token: String, action: String? = nil) throws -> String {
        guard isSafeToken(token), token != "return" else {
            throw Problem(title: "Invalid estimate link", status: nil, detail: "This Thorbis link is not valid.")
        }
        let suffix = action.map { "/\($0)" } ?? ""
        return "/v1/public/document-actions/\(token)\(suffix)"
    }
}
''',
}

# An unreadable-list site whose pin is on another declaration, as in PublicEstimateAction.swift.
PUBLIC = "Thorbis/Sources/Public.swift"
PUBLIC_SWIFT = r'''
enum Decision {
    case approve
    case decline

    var endpoint: String {
        switch self {
        case .approve: "approve"
        case .decline: "decline"
        }
    }
}

extension APIClient {
    func decide(token: String, decision: Decision) async throws -> Empty {
        let path = try PublicEstimateActionLink.apiPath(token: token, action: decision.endpoint)
        return try await sendPublic("POST", path)
    }
}
'''

# One call for each literal shape, each on its own line.
LITERALS = r'''
extension APIClient {
    func literals(id: String, query: String, on: Bool) async throws {
        let _: Empty = try await send("GET", "/v1/customers")
        let _: Empty = try await send("GET", "/v1/customers/\(id)/history")
        let _: Empty = try await send("GET", "/v1/search?q=\(query)")
        let _: Empty = try await send("GET", "/v1/reports/" + "revenue")
        let notes = "/v1/jobs/\(id)/notes"
        let _: Empty = try await send("POST", notes, body: Body())
        let _: Empty = try await send("POST", on ? "/v1/views/\(id)/favorite" : "/v1/views/\(id)/unfavorite")
        let _: Empty = try await send(
            "POST",
            "/api/auth/sign-out",
            body: Body())
        let _: Empty = try await sendPublic("GET", "/v1/public/document-actions/\(id)")
        let _: [Job] = try await allPages("/v1/jobs")
        let key = try Self.pathSegment(id)
        let _: Empty = try await send("GET", "/v1/notice-preferences/customer/\(key)")
        _ = try await audioData(id)
    }
}
'''

# One call for each path helper.
HELPER_CALLS = r'''
extension APIClient {
    func helpers(id: String, other: String, token: String) async throws {
        let _: Empty = try await send("GET", fieldPath("/v1/customers", id: id, suffix: "/contacts"))
        let _: Empty = try await send("GET", fieldPath("/v1/jobs", id: id))
        let _: Empty = try await send("POST", fieldContactPath(id, other), body: Body())
        let location = try fieldLocationPath(id, other)
        let _: Empty = try await send("POST", "\(location)/remove")
        let _: Empty = try await send("POST", try financialPath("/v1/invoices", id: id, suffix: "/issue"))
        let _: Empty = try await send("POST", jobActionPath(id, "/assign"), body: Body())
        let _: Empty = try await send("GET", checklistPath(job: id))
        let _: Empty = try await send("POST", checklistPath(job: id, run: other, "/answers"), body: Body())
        let _: Empty = try await send("POST", templatePath(id), body: Body())
        let _: Empty = try await send("POST", templatePath(id, "/archive"))
        let _: Empty = try await send("POST", officeReviewPath(id, "/book"), body: Body())
        let _: Empty = try await send("POST", viewPath(id, "/archive"))
        let _: Empty = try await sendPublic("GET", PublicEstimateActionLink.apiPath(token: token))
        let _: Empty = try await sendPublic("POST", PublicEstimateActionLink.apiPath(token: token, action: "decline"))
    }
}
'''

EXPECTED_LITERALS = [
    ("GET", "/v1/customers"), ("GET", "/v1/customers/{}/history"), ("GET", "/v1/search"),
    ("GET", "/v1/reports/revenue"), ("POST", "/v1/jobs/{}/notes"),
    ("POST", "/v1/views/{}/favorite"), ("POST", "/v1/views/{}/unfavorite"),
    ("POST", "/api/auth/sign-out"), ("GET", "/v1/public/document-actions/{}"),
    ("GET", "/v1/jobs"), ("GET", "/v1/notice-preferences/customer/{}"),
    ("GET", "/v1/calls/{}/recording"),
]
EXPECTED_HELPERS = [
    ("GET", "/v1/customers/{}/contacts"), ("GET", "/v1/jobs/{}"),
    ("POST", "/v1/customers/{}/contacts/{}"), ("POST", "/v1/customers/{}/locations/{}/remove"),
    ("POST", "/v1/invoices/{}/issue"), ("POST", "/v1/jobs/{}/assign"),
    ("GET", "/v1/jobs/{}/checklist-runs"), ("POST", "/v1/jobs/{}/checklist-runs/{}/answers"),
    ("POST", "/v1/jobs/checklist-templates/{}"), ("POST", "/v1/jobs/checklist-templates/{}/archive"),
    ("POST", "/v1/scheduling/office-reviews/{}/book"), ("POST", "/v1/views/{}/archive"),
    ("GET", "/v1/public/document-actions/{}"), ("POST", "/v1/public/document-actions/{}/decline"),
]


def routes(result, file):
    out = []
    for site in result.sites:
        if site.file == file:
            out.extend((m, ios_routes.show(shape)) for m, shape in site.routes)
    return out


class IOSRoutesTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="ios-routes-"))
        self.addCleanup(shutil.rmtree, self.tmp)
        (self.tmp / "scripts").mkdir()
        shutil.copyfile(ROOT / ios_routes.LIST_FILE, self.tmp / ios_routes.LIST_FILE)
        self.write(API, API_SWIFT)
        for name, text in HELPER_FILES.items():
            self.write(name, text)

    def write(self, rel, text):
        path = self.tmp / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def run_check(self, **tables):
        tables.setdefault("unreadable", {})
        tables.setdefault("raw_transport", ROOT_ONLY)
        return check(self.tmp, **tables)

    def assertOnlyProblem(self, result, *fragments):
        self.assertEqual(len(result.problems), 1, result.problems)
        for fragment in fragments:
            self.assertIn(fragment, result.problems[0])

    # 1. Shapes the script reads.
    def test_each_literal_shape_is_read_and_listed(self):
        self.write("Thorbis/Sources/Literals.swift", LITERALS)
        result = self.run_check()
        self.assertEqual(result.problems, [])
        self.assertEqual(routes(result, "Thorbis/Sources/Literals.swift"), EXPECTED_LITERALS)

    def test_each_path_helper_maps_to_its_listed_path(self):
        self.write("Thorbis/Sources/Helpers.swift", HELPER_CALLS)
        result = self.run_check()
        self.assertEqual(result.problems, [])
        self.assertEqual(routes(result, "Thorbis/Sources/Helpers.swift"), EXPECTED_HELPERS)

    def test_a_function_that_passes_its_path_on_is_read_at_its_callers(self):
        self.write("Thorbis/Sources/Wrap.swift", r'''
extension APIClient {
    func loadThing(_ path: String) async throws -> Empty { try await send("GET", path) }
    func one() async throws { _ = try await loadThing("/v1/equipment") }
}
struct DocumentScreen: View {
    let path: String
    var body: some View { Text("x").task { _ = try? await api.documentData(path) } }
}
struct Holder: View {
    var body: some View { DocumentScreen(path: "/v1/invoices/\(id)/document") }
}
''')
        result = self.run_check()
        self.assertEqual(result.problems, [])
        self.assertEqual(routes(result, "Thorbis/Sources/Wrap.swift"),
                         [("GET", "/v1/equipment"), ("GET", "/v1/invoices/{}/document")])
        self.assertIn("Thorbis/Sources/Wrap.swift:loadThing", result.request_functions)
        self.assertIn("Thorbis/Sources/Wrap.swift:DocumentScreen(init)", result.request_functions)

    def test_other_functions_named_send_are_not_requests(self):
        self.write("Thorbis/Sources/Other.swift", r'''
final class Reporter: ObservableObject {
    func send(_ report: String) async {}
    func go() { objectWillChange.send(); Task { await send("/v1/not-listed") } }
}
''')
        result = self.run_check()
        self.assertEqual(result.problems, [])
        self.assertEqual(routes(result, "Thorbis/Sources/Other.swift"), [])

    # 2. What fails.
    def test_one_unlisted_literal_fails_with_its_file_and_line(self):
        self.write("Thorbis/Sources/Bad.swift", r'''
extension APIClient {
    func bad() async throws {
        let _: Empty = try await send("GET", "/v1/customers")
        let _: Empty = try await send("GET", "/v1/not-listed")
    }
}
''')
        result = self.run_check()
        self.assertOnlyProblem(result, "Thorbis/Sources/Bad.swift:5:", "GET /v1/not-listed",
                               "not on the web's route list")
        self.assertEqual(len(result.unlisted()), 1)

    def test_a_listed_path_with_another_method_fails(self):
        self.write("Thorbis/Sources/Bad.swift", r'''
extension APIClient {
    func bad() async throws { let _: Empty = try await send("DELETE", "/v1/customers") }
}
''')
        self.assertOnlyProblem(self.run_check(), "Bad.swift:3:", "DELETE /v1/customers")

    def test_an_unlisted_path_through_a_found_wrapper_fails(self):
        self.write("Thorbis/Sources/Wrap.swift", r'''
extension APIClient {
    func loadThing(_ path: String) async throws -> Empty { try await send("GET", path) }
    func one() async throws { _ = try await loadThing("/v1/not-listed") }
}
''')
        self.assertOnlyProblem(self.run_check(), "Wrap.swift:4:", "GET /v1/not-listed")

    def test_a_site_whose_path_cannot_be_read_fails(self):
        self.write("Thorbis/Sources/Unread.swift", r'''
extension APIClient {
    func unread(_ kind: Kind) async throws { let _: Empty = try await send("GET", kind.path) }
}
''')
        self.assertOnlyProblem(self.run_check(), "Unread.swift:3:", "cannot read the path",
                               "unread")

    def test_a_local_declared_after_its_use_is_not_read(self):
        self.write("Thorbis/Sources/Later.swift", r'''
extension APIClient {
    func later() async throws {
        let _: Empty = try await send("GET", path)
        do {
            let path = "/v1/customers"
            print(path)
        }
    }
}
''')
        self.assertOnlyProblem(self.run_check(), "Later.swift:4:", "cannot read the path",
                               "path is declared after its use")

    def changed_local(self, change):
        self.write("Thorbis/Sources/Changed.swift", r'''
extension APIClient {
    func changed() async throws {
        var path = "/v1/customers"
        CHANGE
        let _: Empty = try await send("GET", path)
    }
}
'''.replace("CHANGE", change))
        return self.run_check()

    def test_a_path_local_assigned_again_fails(self):
        self.assertOnlyProblem(self.changed_local('path = "/v1/not-listed"'), "Changed.swift:6:",
                               "cannot read the path", "path is assigned again in changed")

    def test_a_path_local_changed_by_a_compound_assignment_fails(self):
        for change, op in (('path += "/not-listed"', "+="), ('path <<= "/not-listed"', "<<=")):
            with self.subTest(op):
                self.assertOnlyProblem(self.changed_local(change), "Changed.swift:6:",
                                       "cannot read the path", f"path is changed by {op} in changed")

    def test_a_path_var_whose_member_is_used_fails(self):
        for change, member in (('path.append("/not-listed")', "append"),
                               ('path.insert("x", at: path.startIndex)', "insert"),
                               ("path.removeAll()", "removeAll"),
                               ('path?.append("/not-listed")', "append")):
            with self.subTest(change):
                self.assertOnlyProblem(self.changed_local(change), "Changed.swift:6:",
                                       "cannot read the path",
                                       f"path is a var and path.{member} is used in changed")

    def test_a_path_local_passed_inout_fails(self):
        self.assertOnlyProblem(self.changed_local("mangle(&path)"), "Changed.swift:6:",
                               "cannot read the path", "path is passed as &path in changed")

    def test_a_path_local_assigned_in_a_tuple_fails(self):
        self.assertOnlyProblem(
            self.changed_local('var n = 0\n        (path, n) = ("/v1/not-listed", 1)'),
            "Changed.swift:7:", "cannot read the path", "path is assigned again in changed")

    def test_an_optional_path_var_changed_through_an_unwrap_fails(self):
        cases = (('path! += "/not-listed"', "path is changed by += in changed"),
                 ('path? += "/not-listed"', "path is changed by += in changed"),
                 ('path! = "/v1/not-listed"', "path is assigned again in changed"),
                 ('path? = "/v1/not-listed"', "path is assigned again in changed"))
        for change, words in cases:
            with self.subTest(change):
                self.write("Thorbis/Sources/Changed.swift", r'''
extension APIClient {
    func changed() async throws {
        var path: String! = "/v1/customers"
        CHANGE
        let _: Empty = try await send("GET", path)
    }
}
'''.replace("CHANGE", change))
                self.assertOnlyProblem(self.run_check(), "Changed.swift:6:",
                                       "cannot read the path", words)

    def test_a_second_binding_of_a_path_local_fails(self):
        # Each inner binding hides the outer `let path`, so the outer value is not the one sent.
        cases = {
            "comma list": ('let n = 1, path = "/v1/not-listed"', "declared more than once"),
            "typed comma list": ('let n = 1, path: String = "/v1/not-listed"',
                                 "declared more than once"),
            "tuple pattern": ('let (n, path) = (1, "/v1/not-listed")', "declared more than once"),
            "nested tuple pattern": ('let (n, (m, path)) = (1, (2, "/v1/not-listed"))',
                                     "declared more than once"),
            "for loop": ('for path in ["/v1/not-listed"] {', "declared more than once"),
            "for loop tuple": ('for (n, path) in [(1, "/v1/not-listed")] {',
                               "declared more than once"),
            "closure parameter": ("let go: (String) async throws -> Void = { path in",
                                  "declared more than once"),
            "closure parameters": ("let go: (Int, String) async throws -> Void = { n, path in",
                                   "declared more than once"),
            "typed closure parameters": (
                "let go: (Int, String) async throws -> Void = { (n: Int, path: String) in",
                "declared more than once"),
            "case pattern": ('if case let .some(path) = Optional("/v1/not-listed") {',
                             "declared more than once"),
            "named case pattern": ('if case let Optional.some(path) = Optional("/v1/not-listed") {',
                                   "declared more than once"),
        }
        for name, (inner, words) in cases.items():
            with self.subTest(name):
                self.write("Thorbis/Sources/Shadow.swift", r'''
extension APIClient {
    func shadow() async throws {
        let path = "/v1/customers"
        print(path)
        do {
            INNER
            let _: Empty = try await send("GET", path)
            CLOSE
        }
    }
}
'''.replace("INNER", inner).replace("CLOSE", "}" if inner.endswith(("{", " in")) else ""))
                self.assertOnlyProblem(self.run_check(), "Shadow.swift:8:", "cannot read the path",
                                       f"path is {words} in shadow")

    def test_a_path_bound_only_by_a_pattern_fails(self):
        for name, inner in (("tuple pattern", 'let (n, path) = (1, "/v1/customers")'),
                            ("for loop", 'for path in ["/v1/customers"] {')):
            with self.subTest(name):
                self.write("Thorbis/Sources/Pattern.swift", r'''
extension APIClient {
    func pattern() async throws {
        do {
            INNER
            let _: Empty = try await send("GET", path)
            CLOSE
        }
    }
}
'''.replace("INNER", inner).replace("CLOSE", "}" if inner.endswith("{") else ""))
                self.assertOnlyProblem(self.run_check(), "Pattern.swift:6:",
                                       "cannot read the path", f"path is bound in a {name} in pattern")

    def test_a_path_declared_once_in_a_comma_list_is_read(self):
        self.write("Thorbis/Sources/Comma.swift", r'''
extension APIClient {
    func comma() async throws {
        let n = 1, path = "/v1/customers", m = 2
        print(n, m)
        let _: Empty = try await send("GET", path)
    }
}
''')
        result = self.run_check()
        self.assertEqual(result.problems, [])
        self.assertEqual(routes(result, "Thorbis/Sources/Comma.swift"), [("GET", "/v1/customers")])

    def test_comparisons_and_calls_with_an_optional_path_var_leave_it_readable(self):
        # != and == are reads, and a call that takes path in a list does not assign it.
        self.write("Thorbis/Sources/Reads.swift", r'''
extension APIClient {
    func reads() async throws {
        var path: String! = "/v1/customers"
        guard path != "", path! != "~", path == path, record(1, path) else { return }
        let pair = (path, 1)
        print(pair)
        let _: Empty = try await send("GET", path)
    }
}
''')
        result = self.run_check()
        self.assertEqual(result.problems, [])
        self.assertEqual(routes(result, "Thorbis/Sources/Reads.swift"), [("GET", "/v1/customers")])

    def test_reads_of_a_let_path_local_leave_it_readable(self):
        # Swift lets nothing change a let after its one assignment, so these uses are reads.
        self.write("Thorbis/Sources/Reads.swift", r'''
extension APIClient {
    func reads(on: Bool) async throws {
        let path = "/v1/customers"
        guard on && path.hasPrefix("/v1"), path.count >= 3, path != "", path <= "~" else { return }
        let _: Empty = try await send("GET", path)
    }
}
''')
        result = self.run_check()
        self.assertEqual(result.problems, [])
        self.assertEqual(routes(result, "Thorbis/Sources/Reads.swift"), [("GET", "/v1/customers")])

    def test_a_path_in_an_expression_pattern_before_an_equals_is_read(self):
        # `.some(path) = value` after `if case` is an expression pattern: path is compared, not
        # assigned. The ( follows its case name on the same line, as a call's does.
        for name, text in (("case name", "if case .some(path) = value {"),
                           ("case name with two values", "if case .both(1, path) = pair {")):
            with self.subTest(name):
                self.write("Thorbis/Sources/Matched.swift", r'''
enum ZBoth { case both(Int, String) }
extension APIClient {
    func matched(value: String?, pair: ZBoth) async throws {
        let path = "/v1/customers"
        TEXT
            let _: Empty = try await send("GET", path)
        }
    }
}
'''.replace("TEXT", text))
                result = self.run_check()
                self.assertEqual(result.problems, [])
                self.assertEqual(routes(result, "Thorbis/Sources/Matched.swift"),
                                 [("GET", "/v1/customers")])

    def test_a_comma_after_an_earlier_statement_is_not_a_binding(self):
        # `case "all", path:` lists path as a pattern. The let two lines above is another
        # statement, so path is not a later name of its comma list.
        self.write("Thorbis/Sources/Cases.swift", r'''
extension APIClient {
    func cases(kind: String) async throws {
        let path = "/v1/customers"
        switch kind {
        case "none":
            let n = 1
            print(n)
        case "all", path:
            let _: Empty = try await send("GET", path)
        default:
            break
        }
    }
}
''')
        result = self.run_check()
        self.assertEqual(result.problems, [])
        self.assertEqual(routes(result, "Thorbis/Sources/Cases.swift"), [("GET", "/v1/customers")])

    # Known gaps. These tests pin what the script does TODAY with a shape it does not know; the
    # words are in "What it cannot see" (the docstring of scripts/ios_routes.py, README.md's CI
    # section). Whoever closes a gap changes the test and those words together.
    def test_known_gap_a_labeled_element_of_a_tuple_or_case_pattern_is_not_seen(self):
        # The inner binding hides the outer `let path`, but its label stands between the ( or ,
        # and the name, so the script reads the outer value. Without the labels the same text
        # fails, which shows the label is what the script misses.
        cases = {
            "labeled tuple pattern": ('let (a: n, b: path) = (a: 1, b: "/v1/not-listed")',
                                      'let (n, path) = (1, "/v1/not-listed")', ""),
            "labeled case pattern": (
                'if case let .found(value: path) = ZFound.found(value: "/v1/not-listed") {',
                'if case let .found(path) = ZFound.found(value: "/v1/not-listed") {', "}"),
            "labeled tuple case": (
                'switch (n: 1, p: "/v1/not-listed") {\n            case let (n: _, p: path):',
                'switch (n: 1, p: "/v1/not-listed") {\n            case let (_, path):', "}"),
        }
        for name, (labeled, unlabeled, close) in cases.items():
            for inner, gap in ((labeled, True), (unlabeled, False)):
                with self.subTest(name, labeled=gap):
                    self.write("Thorbis/Sources/Labeled.swift", r'''
enum ZFound { case found(value: String) }
extension APIClient {
    func labeled() async throws {
        let path = "/v1/customers"
        print(path)
        do {
            INNER
            let _: Empty = try await send("GET", path)
            CLOSE
        }
    }
}
'''.replace("INNER", inner).replace("CLOSE", close))
                    result = self.run_check()
                    if gap:
                        self.assertEqual(result.problems, [])
                        self.assertEqual(routes(result, "Thorbis/Sources/Labeled.swift"),
                                         [("GET", "/v1/customers")])
                    else:
                        self.assertOnlyProblem(result, "cannot read the path",
                                               "path is declared more than once in labeled")

    def test_known_gap_a_compound_assignment_in_parentheses_is_not_seen(self):
        # `(path) += ...` changes path, but the script looks for the operator right after the
        # name, and for = after the ), so it reads the declared value. Without the parentheses
        # the same change fails.
        result = self.changed_local('(path) += "/not-listed"')
        self.assertEqual(result.problems, [])
        self.assertEqual(routes(result, "Thorbis/Sources/Changed.swift"), [("GET", "/v1/customers")])
        self.assertOnlyProblem(self.changed_local('path += "/not-listed"'), "Changed.swift:6:",
                               "path is changed by += in changed")

    def test_a_run_time_value_inside_a_segment_fails(self):
        self.write("Thorbis/Sources/Unread.swift", r'''
extension APIClient {
    func unread(_ id: String) async throws { let _: Empty = try await send("GET", "/v1/jobs/x\(id)") }
}
''')
        self.assertOnlyProblem(self.run_check(), "Unread.swift:3:", "inside a path segment")

    def test_a_view_whose_path_has_a_default_or_whose_type_has_its_own_init_fails(self):
        # Its callers do not pass the path in, so they cannot be read where they build it.
        cases = {
            "a default": (r'''
struct DocumentScreen: View {
    let path: String = "/v1/not-listed"
    var body: some View { Text("x").task { _ = try? await api.documentData(path) } }
}
struct Holder: View {
    var body: some View { DocumentScreen() }
}
''', 4),
            "its own init": (r'''
struct DocumentScreen: View {
    let path: String
    init(id: String) { path = "/v1/not-listed/\(id)" }
    var body: some View { Text("x").task { _ = try? await api.documentData(path) } }
}
struct Holder: View {
    var body: some View { DocumentScreen(id: "x") }
}
''', 5),
        }
        for name, (text, line) in cases.items():
            with self.subTest(name):
                self.write("Thorbis/Sources/Doc.swift", text)
                self.assertOnlyProblem(self.run_check(), f"Doc.swift:{line}:",
                                       "cannot read the path", "DocumentScreen.path has a default "
                                       "or the type has its own init")

    def test_a_call_that_fits_a_request_function_and_another_function_fails(self):
        self.write("Thorbis/Sources/Twin.swift", r'''
struct Mailer {
    func send(_ to: String, _ text: String) {}
    func go() { send("GET", "/v1/customers") }
}
''')
        self.assertOnlyProblem(self.run_check(), "Twin.swift:4:", "fits a request function and "
                                                                 "another function")

    def test_a_request_function_used_as_a_value_fails(self):
        self.write("Thorbis/Sources/Value.swift", r'''
struct Loader {
    func make(api: APIClient) -> (String) async throws -> Data { api.documentData }
}
''')
        self.assertOnlyProblem(self.run_check(), "Value.swift:3:", "used as a value")

    def test_a_url_request_outside_the_transport_list_fails(self):
        self.write("Thorbis/Sources/Raw.swift", r'''
func fetch(_ url: URL) async throws -> Data {
    let (data, _) = try await URLSession.shared.data(for: URLRequest(url: url))
    return data
}
''')
        result = self.run_check()
        self.assertEqual(len(result.problems), 2, result.problems)
        self.assertTrue(all("Raw.swift:3:" in p and "RAW_TRANSPORT" in p for p in result.problems))

    def test_a_url_session_task_outside_the_transport_list_fails(self):
        for call in ("dataTask(with: url) { _, _, _ in }.resume()",
                     "dataTaskPublisher(for: url).sink { _ in } receiveValue: { _ in }"):
            with self.subTest(call):
                self.write("Thorbis/Sources/Raw.swift", r'''
func fetch(_ url: URL) {
    _ = URLSession.shared.CALL
}
'''.replace("CALL", call))
                self.assertOnlyProblem(self.run_check(), "Raw.swift:3:",
                                       call.split("(")[0] + "( in fetch", "not on RAW_TRANSPORT")

    def test_a_url_session_call_that_takes_a_url_outside_the_transport_list_fails(self):
        for call in ('data(from: URL(string: "https://app.thorbis.com/v1/not-listed")!)',
                     "bytes(from: url)", "download(from: url)", "download(resumeFrom: Data())",
                     "upload(for: request, from: Data())"):
            with self.subTest(call):
                self.write("Thorbis/Sources/Raw.swift", r'''
func fetch(_ url: URL, _ request: URLRequest) async throws {
    _ = try await URLSession.shared.CALL
}
'''.replace("CALL", call))
                self.assertOnlyProblem(self.run_check(), "Raw.swift:3:",
                                       call.split("(")[0] + "( in fetch", "not on RAW_TRANSPORT")

    # 3. The unreadable list.
    def unreadable_tree(self, command_paths):
        self.write("Thorbis/Sources/Billing.swift", r'''
extension APIClient {
    func command(_ id: String, _ command: String) async throws -> Empty {
        guard ["bill-remainder", "release-retainage"].contains(command) else { throw Problem() }
        return try await send("POST", "/v1/billing-schedules/\(id)/\(command)")
    }
}
''')
        text = ('func command ( _ id : String , _ command : String ) async throws - > Empty { '
                'guard [ "bill-remainder" , "release-retainage" ] . contains ( command ) else { '
                'throw Problem ( ) } return try await send ( "POST" , '
                '"/v1/billing-schedules/\\(id)/\\(command)" ) }')
        key = ("Thorbis/Sources/Billing.swift", "command", "send")
        return {key: Unreadable("the guard allows two names", command_paths,
                                (Pin("Thorbis/Sources/Billing.swift", "func command", sha(text)),))}

    def test_an_unreadable_site_on_the_list_passes_and_is_counted(self):
        table = self.unreadable_tree(("POST /v1/billing-schedules/{id}/bill-remainder",
                                      "POST /v1/billing-schedules/{id}/release-retainage"))
        result = self.run_check(unreadable=table)
        self.assertEqual(result.problems, [])
        allowed = [s for s in result.sites if s.status == "allowed"]
        self.assertEqual(len(allowed), 1)
        self.assertIn("1 on the unreadable list", ios_routes.summary(result))

    def test_without_its_entry_the_same_site_fails(self):
        self.unreadable_tree(())
        self.assertOnlyProblem(self.run_check(), "Billing.swift:5:",
                               "POST /v1/billing-schedules/{}/{}")

    def test_an_entry_whose_paths_are_not_listed_fails(self):
        table = self.unreadable_tree(("POST /v1/billing-schedules/{id}/not-listed",))
        self.assertOnlyProblem(self.run_check(unreadable=table), "Billing.swift:5:",
                               "/v1/billing-schedules/{}/not-listed")

    def test_an_entry_whose_pinned_text_changed_fails(self):
        table = self.unreadable_tree(("POST /v1/billing-schedules/{id}/bill-remainder",))
        path = self.tmp / "Thorbis/Sources/Billing.swift"
        path.write_text(path.read_text().replace('"release-retainage"', '"refund"'))
        self.assertOnlyProblem(self.run_check(unreadable=table), "Billing.swift", "pinned",
                               "changed")

    def test_an_entry_that_matches_no_site_fails(self):
        table = self.unreadable_tree(("POST /v1/billing-schedules/{id}/bill-remainder",))
        key, entry = next(iter(table.items()))
        stale = {("Thorbis/Sources/Billing.swift", "gone", "send"): entry}
        result = self.run_check(unreadable={**table, **stale})
        self.assertTrue(any("gone" in p and "0 unread sites" in p for p in result.problems),
                        result.problems)

    def public_tree(self, text=PUBLIC_SWIFT, anchors=("var endpoint : String {",)):
        """The shape of PublicEstimateAction.swift: the pin covers the enum that names the
        actions, not the function that sends. The site itself must still be checked."""
        self.write(PUBLIC, text)
        toks = ios_routes.tokenize(text)
        pins = []
        for anchor in anchors:
            texts = ios_routes.pin_text(toks, anchor)
            self.assertEqual(len(texts), 1)
            pins.append(Pin(PUBLIC, anchor, sha(texts[0])))
        return {(PUBLIC, "decide", "sendPublic"): Unreadable(
            "the action is Decision.endpoint, one of two names",
            ("POST /v1/public/document-actions/{token}/approve",
             "POST /v1/public/document-actions/{token}/decline"),
            tuple(pins))}

    def edit_public(self, old, new):
        path = self.tmp / PUBLIC
        text = path.read_text()
        self.assertEqual(text.count(old), 1)
        path.write_text(text.replace(old, new))

    def test_an_entry_whose_pin_is_away_from_its_site_passes_as_written(self):
        result = self.run_check(unreadable=self.public_tree())
        self.assertEqual(result.problems, [])
        self.assertEqual([s.status for s in result.sites if s.file == PUBLIC], ["allowed"])

    def test_an_entry_site_that_sends_another_method_fails(self):
        table = self.public_tree()
        self.edit_public('sendPublic("POST", path)', 'sendPublic("PUT", path)')
        self.assertOnlyProblem(self.run_check(unreadable=table), "Public.swift:17:", "sends PUT",
                               "UNREADABLE entry")

    def test_an_entry_site_whose_method_cannot_be_read_fails(self):
        table = self.public_tree()
        self.edit_public("decision: Decision)", "decision: Decision, method: String)")
        self.edit_public('sendPublic("POST", path)', "sendPublic(method, path)")
        self.assertOnlyProblem(self.run_check(unreadable=table), "Public.swift:17:",
                               "method of this call cannot be read")

    def test_an_entry_site_that_now_reads_an_unlisted_action_fails(self):
        table = self.public_tree()
        self.edit_public("action: decision.endpoint", 'action: "bogus"')
        self.assertOnlyProblem(self.run_check(unreadable=table), "Public.swift:17:",
                               "POST /v1/public/document-actions/{}/bogus",
                               "does not fit its UNREADABLE entry")

    def test_an_entry_site_that_now_sends_an_unlisted_literal_fails(self):
        table = self.public_tree()
        self.edit_public('sendPublic("POST", path)', 'sendPublic("POST", "/v1/not-listed")')
        self.assertOnlyProblem(self.run_check(unreadable=table), "Public.swift:17:",
                               "POST /v1/not-listed", "does not fit its UNREADABLE entry")

    def test_an_entry_site_that_now_sends_a_listed_literal_leaves_a_stale_entry(self):
        table = self.public_tree()
        self.edit_public("action: decision.endpoint", 'action: "decline"')
        result = self.run_check(unreadable=table)
        self.assertOnlyProblem(result, "Public.swift", "0 unread sites")
        self.assertEqual([s.status for s in result.sites if s.file == PUBLIC], ["resolved"])

    def test_an_entry_with_two_pins_fails_when_only_the_second_pinned_text_changes(self):
        table = self.public_tree(anchors=("func decide", "var endpoint : String {"))
        self.assertEqual(self.run_check(unreadable=table).problems, [])
        self.edit_public('case .decline: "decline"', 'case .decline: "bogus"')
        result = self.run_check(unreadable=table)
        self.assertOnlyProblem(result, "Public.swift", "pinned", "changed")
        self.assertEqual([s.status for s in result.sites if s.file == PUBLIC], ["allowed"])

    def test_an_entry_that_matches_two_unread_sites_fails(self):
        two = PUBLIC_SWIFT.replace(
            '        return try await sendPublic("POST", path)\n',
            '        let _: Empty = try await sendPublic("POST", path)\n'
            '        return try await sendPublic("POST", path)\n')
        self.assertNotEqual(two, PUBLIC_SWIFT)
        table = self.public_tree(text=two, anchors=("func decide", "var endpoint : String {"))
        result = self.run_check(unreadable=table)
        self.assertOnlyProblem(result, "Public.swift", "decide", "matches 2 unread sites",
                               "(expected 1)")
        self.assertEqual([s.status for s in result.sites if s.file == PUBLIC],
                         ["allowed", "allowed"])

    def test_a_readable_entry_path_must_cover_every_declared_path(self):
        table = self.unreadable_tree(("POST /v1/billing-schedules/{id}/bill-remainder",
                                      "POST /v1/customers"))
        self.assertOnlyProblem(self.run_check(unreadable=table), "Billing.swift:5:",
                               "declares /v1/customers", "cannot send")

    def test_the_command_warns_about_an_unread_call_and_fails_on_a_wrong_path(self):
        unread, wrong = f"A.swift:1: {ios_routes.UNREAD} to send", "B.swift:2: GET /v1/x is not on the list"
        real = ios_routes.check(ROOT)
        for problems, code in (([unread], 0), ([wrong], 1), ([unread, wrong], 1)):
            with self.subTest(problems):
                fake = dataclasses.replace(real, problems=problems)
                out, err = io.StringIO(), io.StringIO()
                with unittest.mock.patch.object(ios_routes, "check", return_value=fake), \
                        contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                    self.assertEqual(main(["--check"]), code)
                self.assertEqual(unread in out.getvalue(), unread in problems)
                self.assertEqual(wrong in err.getvalue(), wrong in problems)

    # 4. Pins.
    def test_a_copy_of_the_list_with_one_byte_changed_fails_the_pin(self):
        path = self.tmp / ios_routes.LIST_FILE
        data = bytearray(path.read_bytes())
        data[data.index(b"/v1/customers")] = ord("V")
        path.write_bytes(bytes(data))
        result = self.run_check()
        self.assertTrue(any("is not the pinned" in p for p in result.problems), result.problems)

    def test_refresh_copies_the_web_list_and_pins_it(self):
        web = self.tmp / "web"
        listed = web / ios_routes.WEB_LIST_FILE
        listed.parent.mkdir(parents=True)
        body = b'{"endpoints": [{"method": "GET", "path": "/v1/customers"}]}\n'
        listed.write_bytes(body)
        git = ["git", "-C", str(web), "-c", "user.name=t", "-c", "user.email=t@t.invalid",
               "-c", "commit.gpgsign=false"]
        for words in (["init", "-q"], ["add", "-A"], ["commit", "-qm", "list"]):
            subprocess.run([*git, *words], check=True, capture_output=True)
        head = subprocess.run([*git, "rev-parse", "HEAD"], check=True, capture_output=True,
                              text=True).stdout.strip()
        script = self.tmp / "scripts/ios_routes.py"
        script.write_text((ROOT / "scripts/ios_routes.py").read_text())
        self.assertIn("1 routes", ios_routes.refresh(web, "HEAD", self.tmp))
        self.assertEqual((self.tmp / ios_routes.LIST_FILE).read_bytes(), body)
        self.assertIn(f'LIST_WEB_COMMIT = "{head}"', script.read_text())
        self.assertIn(f'LIST_SHA256 = "{hashlib.sha256(body).hexdigest()}"', script.read_text())

    def test_a_changed_path_helper_fails_until_it_is_read_again(self):
        path = self.tmp / "Thorbis/Sources/JobActionAPI.swift"
        path.write_text(path.read_text().replace('"/v1/jobs/\\(jobID)\\(suffix)"',
                                                 '"/v1/job/\\(jobID)\\(suffix)"'))
        self.assertOnlyProblem(self.run_check(), "path helper jobActionPath changed")

    def test_a_changed_guarded_function_fails(self):
        path = self.tmp / API
        path.write_text(path.read_text().replace("/recording$", "/recordings$"))
        self.assertOnlyProblem(self.run_check(), "guarded function audioData changed")

    def test_a_tree_without_exactly_one_send_data_fails(self):
        path = self.tmp / API
        text = path.read_text()
        self.assertEqual(text.count("    private func sendData<"), 1)
        cases = {
            "0": text.replace("    private func sendData<", "    private func sendBytes<"),
            "2": text + "\nextension APIClient {\n    func sendData(_ method: String, _ path: "
                        "String) async throws -> DataResponse { fatalError() }\n}\n",
        }
        for times, changed in cases.items():
            with self.subTest(times):
                path.write_text(changed)
                self.assertOnlyProblem(self.run_check(), API, f"sendData is declared {times} times",
                                       "(expected once)")

    # 5. The real tree.
    def test_the_real_tree_has_no_unlisted_path(self):
        result = check(ROOT)
        self.assertEqual(result.problems, [])
        self.assertEqual(result.unlisted(), [])
        self.assertGreater(len(result.sites), 200)
        self.assertEqual({s.status for s in result.sites},
                         {"resolved", "through", "guarded", "allowed"})
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(main(["--check"]), 0)
        self.assertRegex(out.getvalue(), r"^ios_routes: \d+ request call sites in \d+ files: .* "
                                         r"0 unlisted\n$")
        again = io.StringIO()
        with contextlib.redirect_stdout(again):
            main(["--check", "--sites"])
        with contextlib.redirect_stdout(io.StringIO()) as third:
            main(["--check", "--sites"])
        self.assertEqual(again.getvalue(), third.getvalue())

    def test_placeholders_match_only_parameter_segments(self):
        self.assertEqual(ios_routes.list_shape("/v1/jobs/{id}/notes"), ("v1", "jobs", PH, "notes"))
        self.assertFalse(ios_routes.on_list({("GET", ("v1", "reports", "revenue"))}, "GET",
                                            ("v1", "reports", PH)))


if __name__ == "__main__":
    unittest.main()
