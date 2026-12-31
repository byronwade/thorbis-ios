#if DEBUG
import CryptoKit
import Foundation
import SwiftUI
import ImageIO
import UIKit

/// Isolated local protocol fixture. No URL in this scenario is allowed to reach a server.
final class JobEstimateHandoffPreview: @unchecked Sendable {
    static let shared = JobEstimateHandoffPreview()
    static let a = "00000000-0000-4000-8000-000000008101"
    static let b = "00000000-0000-4000-8000-000000008102"
    static let c = "00000000-0000-4000-8000-000000008103"
    static let d = "00000000-0000-4000-8000-000000008104"
    struct Response { let status: Int; let payload: Any; var error: URLError? = nil; var delay: Double = 0; var hold = false }
    private let lock = NSRecursiveLock()
    private var approved: [String: [String: Any]] = [:]
    private var acceptances: [String: [String: Any]] = [:]
    private var assets: [String: [String: Any]] = [:]
    private var clients: [String: String] = [:]
    private var bytes: [String: Data] = [:]
    private var attempts: [[String: Any]] = []
    private var requests: [[String: String]] = []
    private var lost = false
    private var workspaceChanged = false
    private var sessionEnded = false
    private var choosingWorkspace = false
    private var unlocks = 0
    private var interruptMembership = false
    private var rejectMembership = false
    private var interruptUpload = false
    private var unlockAllowed = true
    private var changedFirstRevision = false
    private var removedFirst = false
    private var slowed = false
    private var slowedPost = false
    private var heldPost = false
    private var heldReply: (@Sendable () -> Void)?
    private var mintFailed = false
    private var flags: [String] { ProcessInfo.processInfo.arguments }
    private var org: String { workspaceChanged ? "00000000-0000-4000-8000-000000000003" : PaperPreview.organizationID }
    private var now: String { ThorbisAPICoding.makeISO8601Formatter().string(from: Date()) }
    private var ids: [String] {
        if flags.contains("--paper-preview-handoff-many-estimates") {
            return [Self.a, Self.b] + (1...38).map { String(format: "00000000-0000-4000-8000-%012d", 82000 + $0) }
        }
        return flags.contains("--paper-preview-handoff-third-sent") ? [Self.a, Self.b, Self.c] : flags.contains("--paper-preview-handoff-all-statuses") ? [Self.a, Self.b, Self.c, Self.d] : [Self.a,Self.b]
    }
    func reset() { lock.withLock { approved = [:]; acceptances = [:]; assets = [:]; clients = [:]; bytes = [:]; attempts = []; requests = []; lost = false; workspaceChanged = false; sessionEnded = false; choosingWorkspace = false; unlocks = 0; interruptMembership = false; rejectMembership = false; interruptUpload = false; changedFirstRevision = false; removedFirst = false; heldPost = false; heldReply = nil; unlockAllowed = !flags.contains("--paper-preview-handoff-denied-unlock") } }
    func changeWorkspace() { lock.withLock { workspaceChanged = true } }
    func endSession() { lock.withLock { sessionEnded = true } }
    func chooseWorkspace() { lock.withLock { choosingWorkspace = true } }
    func interruptNextMembership() { lock.withLock { interruptMembership = true } }
    func rejectNextMembership() { lock.withLock { rejectMembership = true } }
    func failNextMint() { lock.withLock { mintFailed = true } }
    func interruptNextUpload() { lock.withLock { interruptUpload = true } }
    func allowUnlock() { lock.withLock { unlockAllowed = true } }
    func authenticate() -> Bool { lock.withLock { unlocks += 1; return unlockAllowed } }
    func reviseFirst() { lock.withLock { changedFirstRevision = true } }
    func removeFirst() { lock.withLock { removedFirst = true } }
    func hold(_ deliver: @escaping @Sendable () -> Void) { lock.withLock { heldReply = deliver } }
    /// Delivers the held approval answer once, and marks in the ledger where it was let go and whether
    /// the run had already stopped at that moment.
    func releaseHeldApproval(runStopped: Bool) {
        let deliver: (@Sendable () -> Void)? = lock.withLock {
            guard let held = heldReply else { return nil }
            heldReply = nil
            requests.append(["method": "RELEASE", "path": "held-approval-answer", "query": runStopped ? "run-stopped" : "run-live"])
            return held
        }
        deliver?()
    }
    var receipt: String { lock.withLock {
        let value: [String: Any] = ["requests": requests, "approvals": attempts, "confirmedIDs": approved.keys.sorted(), "registrationClientIDs": clients.keys.sorted(), "confirmedMediaIDs": assets.keys.filter { assets[$0]?["uploadState"] as? String == "stored" }.sorted(), "ownerAuthenticationAttempts": unlocks]
        return String(data: try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), encoding: .utf8)!
    } }
    private func title(_ id: String) -> String {
        if id == Self.a, flags.contains("--paper-preview-handoff-long-title") {
            return "Replace the water heater and restore the service area"
        }
        if flags.contains("--paper-preview-handoff-duplicate-titles") { return "Sample service" }
        return id == Self.a ? "Sample repair" : id == Self.b ? "Sample additional work" : id == Self.c ? "Previously approved work" : "Draft work"
    }
    private func amount(_ id: String) -> Int { id == Self.a || id == Self.c ? 19000 : id == Self.b && flags.contains("--paper-preview-handoff-mixed") ? 0 : 32000 }
    private func lines(_ id: String) -> [[String: Any]] {
        if id == Self.a, changedFirstRevision, flags.contains("--paper-preview-handoff-details-mutation") {
            return [["id": id, "description": "Updated sample revision scope", "quantity": 1,
                     "unitPrice": ["amount": amount(id), "currency": "USD"]]]
        }
        if id == Self.a, flags.contains("--paper-preview-handoff-hidden-material") {
            return [["id": id, "description": "Visible service", "quantity": 1, "unitPrice": ["amount": 14000, "currency": "USD"]],
                    ["id": "00000000-0000-4000-8000-000000008111", "description": "Private material detail", "quantity": 1,
                     "unitPrice": ["amount": 5000, "currency": "USD"], "group": "material", "showToCustomer": false]]
        }
        if flags.contains("--paper-preview-handoff-long-description"), id == Self.a ||
            (id == Self.b && flags.contains("--paper-preview-handoff-duplicate-titles")) {
            let description = id == Self.a
                ? "Inspect and prepare the full work area before beginning.\n\nComplete the repair, check every connection, and explain the work to the customer. Final sample detail: return the area to its original condition."
                : "Inspect the second work area before beginning.\n\nComplete the additional service and explain the results. Final second estimate detail: verify the separate work."
            return [["id": id, "description": description, "quantity": 1, "unitPrice": ["amount": amount(id), "currency": "USD"]]]
        }
        if id == Self.a, flags.contains("--paper-preview-handoff-discount") {
            return [["id": id, "description": "Anonymized service scope", "quantity": 1, "unitPrice": ["amount": 22000, "currency": "USD"]],
                    ["id": "sample-credit", "description": "Courtesy discount", "quantity": 1, "unitPrice": ["amount": -3000, "currency": "USD"]]]
        }
        return [["id": id, "description": "Anonymized service scope", "quantity": 1, "unitPrice": ["amount": amount(id), "currency": "USD"]]]
    }
    private func status(_ id: String) -> String {
        if id == Self.c, flags.contains("--paper-preview-handoff-third-sent"), approved[id] == nil { return "sent" }
        if approved[id] != nil || id == Self.c || (id == Self.a && flags.contains("--paper-preview-handoff-mixed")) || (id == Self.b && flags.contains("--handoff-test-second-approved")) { return "approved" }
        return id == Self.d ? "draft" : "sent"
    }
    private func options(_ id: String) -> [[String: Any]] {
        if id == Self.b, flags.contains("--handoff-test-empty-option") {
            return [["id": "00000000-0000-4000-8000-000000008202", "title": "Empty package", "description": "",
                     "lines": [["id": "sample-option", "description": "Unverified package", "quantity": 1,
                                "unitPrice": ["amount": 25000, "currency": "USD"]]], "totalAmount": 25000, "currency": "USD"]]
        }
        guard id == Self.a, flags.contains("--paper-preview-handoff-options") else { return [] }
        let scope: [[String: Any]] = flags.contains("--paper-preview-handoff-receipt")
            ? [["id": "sample-package-line", "description": "Selected package scope", "quantity": 1, "unitPrice": ["amount": 20000, "currency": "USD"]],
               ["id": "private-material", "description": "Private internal material", "quantity": 1, "unitPrice": ["amount": 5000, "currency": "USD"], "showToCustomer": false]]
            : [["id": "sample-package-line", "description": "Selected package scope", "quantity": 1, "unitPrice": ["amount": 25000, "currency": "USD"]]]
        let description = flags.contains("--paper-preview-handoff-long-description")
            ? "This package includes a complete inspection and preparation before installation.\n\nFinal package detail: test all equipment and explain the finished work."
            : "One package within this estimate"
        var result: [[String: Any]] = [["id": "00000000-0000-4000-8000-000000008201", "title": "Sample package", "description": description, "lines": scope, "totalAmount": 25000, "currency": "USD"]]
        if flags.contains("--paper-preview-handoff-receipt") {
            result.append(["id": "00000000-0000-4000-8000-000000008202", "title": "Other package", "description": "Not selected", "lines": [["id": "other-line", "description": "Unselected package scope", "quantity": 1, "unitPrice": ["amount": 30000, "currency": "USD"]]], "totalAmount": 30000, "currency": "USD"])
        }
        return result
    }
    private func estimate(_ id: String) -> [String: Any] {
        var value: [String: Any] = ["id": id, "organizationId": org, "customerId": PaperPreview.customerID, "createdByUserId": PaperPreview.actorID, "status": status(id), "currentRevisionNumber": (changedFirstRevision && id == Self.a) ? 2 : 1, "title": title(id), "lines": lines(id), "createdAt": "2026-10-29T00:00:00Z", "updatedAt": "2026-10-29T00:00:00Z"]
        if !options(id).isEmpty { value["options"] = options(id) }
        if let signature = approved[id] {
            if let image = signature["imageMediaId"] as? String, assets[image] != nil { value["approvalSignature"] = signature }
            value["approvedAt"] = signature["signedAt"]
        }
        return value
    }
    private func revision(_ id: String) -> [String: Any] {
        let number = changedFirstRevision && id == Self.a ? 2 : 1
        var value: [String: Any] = ["id": id.replacingOccurrences(of: "0081", with: "0091"), "estimateId": id, "organizationId": org, "customerId": PaperPreview.customerID,
         "revisionNumber": number, "status": status(id) == "approved" ? "approved" : "issued", "title": title(id), "lines": lines(id), "options": options(id), "totalAmount": amount(id), "currency": "USD"]
        if id == Self.b {
            if flags.contains("--handoff-test-empty-base") { value["lines"] = []; value["totalAmount"] = 0 }
            if flags.contains("--handoff-test-empty-option") {
                value["options"] = [["id": "00000000-0000-4000-8000-000000008202", "title": "Empty package",
                                     "description": "", "lines": [], "totalAmount": 0, "currency": "USD"]]
            }
            if flags.contains("--handoff-test-non-usd") {
                value["currency"] = "EUR"
                value["lines"] = [["id": id, "description": "Non-USD sample", "quantity": 1,
                                    "unitPrice": ["amount": amount(id), "currency": "EUR"]]]
            }
            if flags.contains("--handoff-test-mismatch") { value["totalAmount"] = amount(id) + 1 }
            if flags.contains("--handoff-test-zero-line") {
                value["lines"] = [["id": id, "description": "Included sample service", "quantity": 1,
                                    "unitPrice": ["amount": 0, "currency": "USD"]]]
                value["totalAmount"] = 0
            }
        }
        return value
    }
    private func job() -> [String: Any] {
        ["id": PaperPreview.jobID, "organizationId": org, "customerId": PaperPreview.customerID, "title": "Sample service visit", "status": "in_progress", "createdAt": "2026-10-29T00:00:00Z", "updatedAt": "2026-10-29T00:00:00Z", "allowedTransitions": ["completed", "paused"]]
    }
    private func action(_ id: String) -> [String: Any] {
        let scopes: [[String: Any]]
        if id == Self.a, flags.contains("--paper-preview-handoff-hidden-material") {
            scopes = [["id": id, "description": "Visible service", "quantity": 1, "unitPrice": 14000],
                      ["id": "00000000-0000-4000-8000-000000008111", "description": "Materials", "quantity": 1, "unitPrice": 5000]]
        } else {
            scopes = lines(id).map { line -> [String: Any] in ["id": id, "description": line["description"]!, "quantity": 1, "unitPrice": amount(id)] }
        }
        let quoted = options(id).map { option -> [String: Any] in var copy = option; copy.removeValue(forKey: "lines"); return copy }
        var value: [String: Any] = ["kind": "estimate", "title": title(id), "status": status(id), "revisionNumber": 1, "contentHash": String(repeating: id == Self.a ? "a" : "b", count: 64),
                "allowedActions": status(id) == "sent" ? ["approve","decline"] : [], "nonce": "sample-nonce-\(id)", "totalAmount": amount(id), "currency": "USD", "html": "<main>Local sample terms</main>",
                "consentVersion": "estimate-approval-v1", "consentText": "I approve the selected scope and price and agree that my typed name is my electronic signature.", "scopeLines": scopes, "options": quoted]
        if let acceptance = acceptances[id] { value["acceptance"] = acceptance }
        return value
    }
    private func data(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }; var value = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable { let count = stream.read(&buffer, maxLength: buffer.count); if count <= 0 { break }; value.append(buffer, count: count) }
        return value
    }
    /// `--paper-preview-handoff-slow-after-first-approval`: once one approval is recorded, the next read waits 20 s
    /// (time to leave the screen mid-run, even on a slow simulator).
    func response(_ request: URLRequest) -> Response? {
        guard var value = answer(request) else { return nil }
        lock.withLock {
            if flags.contains("--paper-preview-handoff-slow-after-first-approval"), !slowed, !approved.isEmpty,
               request.httpMethod ?? "GET" == "GET", request.url?.path == "/v1/jobs/\(PaperPreview.jobID)" { slowed = true; value.delay = 20 }
            // `--paper-preview-handoff-slow-first-approval-post`: the first approval is recorded, its answer waits 8 s.
            if flags.contains("--paper-preview-handoff-slow-first-approval-post"), !slowedPost, request.httpMethod == "POST",
               request.url?.path.hasSuffix("/approve") == true { slowedPost = true; value.delay = 8 }
            // `--paper-preview-handoff-hold-first-approval-post` (BYR-1844): the first approval is recorded and its
            // answer waits, with no timer, until the Back tap lets it go. It then lands during the slide.
            if flags.contains("--paper-preview-handoff-hold-first-approval-post"), !heldPost, request.httpMethod == "POST",
               request.url?.path.hasSuffix("/approve") == true { heldPost = true; value.hold = true }
        }
        return value
    }
    private func answer(_ request: URLRequest) -> Response? { lock.withLock {
        guard let url = request.url else { return .init(status: 400, payload: [:]) }
        let path = url.path, method = request.httpMethod ?? "GET"
        requests.append(["method": method, "path": path, "query": url.query ?? ""])
        let input = data(request)
        let body = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any] ?? [:]
        let expiry = ThorbisAPICoding.makeISO8601Formatter().string(from: Date().addingTimeInterval(3600))
        if path == "/api/auth/get-session" {
            if sessionEnded { return .init(status: 200, payload: NSNull()) }
            var session: [String: Any] = ["userId": PaperPreview.actorID, "expiresAt": expiry]
            if !choosingWorkspace { session["activeOrganizationId"] = org }
            return .init(status: 200, payload: ["user": ["id": PaperPreview.actorID, "name": "Sample technician"], "session": session])
        }
        if path == "/api/auth/organization/list" { return .init(status: 200, payload: choosingWorkspace ? [["id": PaperPreview.organizationID,"name":"Sample A"],["id":"00000000-0000-4000-8000-000000000003","name":"Sample B"]] : [["id":org,"name":"Sample workspace"]]) }
        if path == "/v1/query/catalog" { return .init(status: 200, payload: ["authority": ["actorId": PaperPreview.actorID,"organizationId":org,"policyVersion":1,"generation":"sample"], "capabilities": ["job.view","job.edit","estimate.view","estimate.create","estimate.send","estimate.approve","invoice.view","customer.view","pricebook.view"], "resources":[],"views":[]]) }
        if path == "/v1/features" {
            let features = Dictionary(uniqueKeysWithValues: ["jobs","estimates","invoicing","core_crm","price_book"].map { ($0,["enabled":true,"released":true,"entitled":true]) })
            return .init(status:200,payload:["organizationId":org,"evaluatedAt":now,"features":features])
        }
        if method == "GET", path == "/v1/jobs" { return .init(status:200,payload:["items":workspaceChanged ? [] : [job()]]) }
        if method == "GET", path == "/v1/customers" { return .init(status:200,payload:["items":[["id":PaperPreview.customerID,"organizationId":org,"name":"Sample customer","accountType":"residential","archived":false,"createdAt":now,"updatedAt":now]]]) }
        if method == "GET", path == "/v1/jobs/\(PaperPreview.jobID)" { return .init(status:200,payload:job()) }
        if method == "GET", path == "/v1/jobs/\(PaperPreview.jobID)/estimates",
           flags.contains("--paper-preview-handoff-membership-fails-after-approval"), !approved.isEmpty {
            return .init(status: 200, payload: [:], error: URLError(.networkConnectionLost))
        }
        if method == "GET", path == "/v1/jobs/\(PaperPreview.jobID)/estimates", rejectMembership {
            rejectMembership = false; return .init(status:503,payload:["status":503,"title":"Sample membership unavailable"])
        }
        if method == "GET", path == "/v1/jobs/\(PaperPreview.jobID)/estimates", interruptMembership {
            interruptMembership = false; return .init(status: 200, payload: [:], error: URLError(.networkConnectionLost))
        }
        if method == "GET", path == "/v1/jobs/\(PaperPreview.jobID)/estimates" {
            let all = ids.filter { !removedFirst || $0 != Self.a }
            if flags.contains("--paper-preview-handoff-many-estimates") {
                let cursor = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "cursor" })?.value
                let start = cursor.flatMap { all.firstIndex(of: $0).map { $0 + 1 } } ?? 0
                let end = min(start + 10, all.count)
                let slice = Array(all[start..<end])
                var payload: [String: Any] = ["items": slice.map { ["id":$0,"jobId":PaperPreview.jobID,"estimateId":$0,"linkedAt":now] }]
                if end < all.count { payload["nextCursor"] = slice.last }
                return .init(status: 200, payload: payload)
            }
            return .init(status:200,payload:["items":all.map { ["id":$0,"jobId":PaperPreview.jobID,"estimateId":$0,"linkedAt":now] }])
        }
        if method == "GET", path == "/v1/jobs/\(PaperPreview.jobID)/invoices" { return .init(status:200,payload:["items":[]]) }
        for id in ids {
            if method == "GET", path == "/v1/jobs/\(PaperPreview.jobID)/estimates/\(id)" {
                if removedFirst && id == Self.a { return .init(status:404,payload:["status":404,"title":"Not found"]) }
                return .init(status:200,payload:["id":id,"jobId":PaperPreview.jobID,"estimateId":id,"linkedAt":now])
            }
            if method == "GET", path == "/v1/estimates/\(id)" { return .init(status:200,payload:estimate(id)) }
            if method == "GET", path == "/v1/estimates/\(id)/revisions/\(changedFirstRevision && id == Self.a ? 2 : 1)" {
                if id == Self.b, flags.contains("--handoff-test-second-price-fails-once"), requests.filter({ $0["method"] == "GET" && $0["path"] == path }).count == 1 {
                    return .init(status:503,payload:["title":"Sample estimate unavailable","status":503])
                }
                if id == Self.b, flags.contains("--paper-preview-handoff-second-details-fail") {
                    return .init(status:503,payload:["title":"Sample estimate unavailable","status":503])
                }
                return .init(status:200,payload:revision(id))
            }
            if method == "GET", path == "/v1/estimates/\(id)/revisions/1/acceptance", id == Self.b,
               flags.contains("--handoff-test-approved-receipt") {
                let revisionID = flags.contains("--handoff-test-approved-receipt-wrong-revision")
                    ? "00000000-0000-4000-8000-000000009199"
                    : id.replacingOccurrences(of: "0081", with: "0091")
                return .init(status:200,payload:["id":"00000000-0000-4000-8000-000000007101", "estimateId":id,
                    "revisionId":revisionID, "revisionNumber":1, "contentHash":String(repeating:"b",count:64),
                    "signerName":"Sample customer", "acceptedAt":now, "totalAmount":amount(id), "currency":"USD", "lines":lines(id)])
            }
            if method == "GET", path == "/v1/estimates/\(id)/revisions/1/acceptance" {
                guard flags.contains("--paper-preview-handoff-receipt"), let acceptance = acceptances[id],
                      let optionID = acceptance["optionId"] as? String,
                      let option = options(id).first(where: { $0["id"] as? String == optionID }) else {
                    return .init(status: 404, payload: ["status": 404, "title": "Not found"])
                }
                if flags.contains("--paper-preview-handoff-remove-link-after-receipt") { removedFirst = true }
                return .init(status: 200, payload: ["id": acceptance["id"]!, "estimateId": id,
                    "revisionId": flags.contains("--paper-preview-handoff-wrong-receipt") ? "00000000-0000-4000-8000-000000009999" : id.replacingOccurrences(of: "0081", with: "0091"), "revisionNumber": 1,
                    "contentHash": String(repeating: "a", count: 64), "optionId": optionID,
                    "optionTitle": option["title"]!, "signerName": acceptance["signerName"]!,
                    "acceptedAt": now, "totalAmount": option["totalAmount"]!, "currency": "USD", "lines": [
                        ["id": "sample-package-line", "description": "Selected package scope", "quantity": 1, "unitPrice": ["amount": 20000, "currency": "USD"]],
                        ["id": "private-material", "description": "Materials", "quantity": 1, "unitPrice": ["amount": 5000, "currency": "USD"]]]])
            }
            if method == "POST", path == "/v1/estimates/\(id)/commercial-documents" { return .init(status:200,payload:["source":["type":"estimate","id":id],"contentHash":String(repeating:id == Self.a ? "a":"b",count:64),"snapshot":["content":["revision":["number":1]]]]) }
            if method == "POST", path == "/v1/estimates/\(id)/action-tokens", mintFailed {
                mintFailed = false; return .init(status:409,payload:["status":409,"title":"Sample link unavailable"])
            }
            if method == "POST", path == "/v1/estimates/\(id)/action-tokens" { return .init(status:200,payload:["token":"sample-\(id)"]) }
            if method == "GET", path == "/v1/public/document-actions/sample-\(id)" { return .init(status:200,payload:action(id)) }
            let direct = path == "/v1/estimates/\(id)/approve"
            let publicAction = path == "/v1/public/document-actions/sample-\(id)/approve"
            if method == "POST", direct || publicAction {
                var receipt: [String: Any] = ["estimateID":id,"body":body,"endpoint":path]
                guard (body["revisionNumber"] as? Int) == 1 else { return .init(status:409,payload:["status":409,"title":"Sample revision changed"]) }
                let signature: [String: Any]
                if direct {
                    guard let incoming = body["signature"] as? [String: Any], let mediaID = incoming["imageMediaId"] as? String,
                          assets[mediaID]?["uploadState"] as? String == "stored", let signer = incoming["signerName"] as? String, !signer.isEmpty,
                          !approved.contains(where: { $0.key != id && $0.value["imageMediaId"] as? String == mediaID }) else { return .init(status:422,payload:["status":422,"title":"Exact fresh signature required"]) }
                    var value = incoming; value["id"] = UUID().uuidString; signature = value; receipt["mediaID"] = mediaID
                } else {
                    guard body["nonce"] as? String == "sample-nonce-\(id)", body["contentHash"] as? String == String(repeating:id == Self.a ? "a":"b",count:64), body["consent"] as? Bool == true,
                          body["consentVersion"] as? String == "estimate-approval-v1", let signer = body["signerName"] as? String, !signer.isEmpty else { return .init(status:422,payload:["status":422,"title":"Exact consent required"]) }
                    signature = ["id":UUID().uuidString,"signerName":signer,"signedAt":now,"imageMediaId":"typed-electronic-signature"]
                }
                if let old = approved[id], direct {
                    guard old["imageMediaId"] as? String == signature["imageMediaId"] as? String,
                          old["signerName"] as? String == signature["signerName"] as? String,
                          old["signedAt"] as? String == signature["signedAt"] as? String else { return .init(status:409,payload:["status":409,"title":"Approval signature is immutable"]) }
                }
                if publicAction, !options(id).isEmpty, !options(id).contains(where: { $0["id"] as? String == body["optionId"] as? String }) { return .init(status:422,payload:["status":422,"title":"Choose one package"]) }
                attempts.append(receipt)
                if id == Self.b, !lost, flags.contains("--paper-preview-handoff-fail-before-second") { lost = true; return .init(status:200,payload:[:],error:URLError(.networkConnectionLost)) }
                approved[id] = signature
                if publicAction {
                    var acceptance: [String: Any] = ["id": UUID().uuidString, "signerName": signature["signerName"]!, "acceptedAt": now, "totalAmount": amount(id)]
                    if let selected = body["optionId"] as? String {
                        acceptance["optionId"] = selected
                        acceptance["totalAmount"] = options(id).first(where: { $0["id"] as? String == selected })?["totalAmount"] ?? amount(id)
                    }
                    acceptances[id] = acceptance
                }
                if id == Self.b, !lost, flags.contains("--paper-preview-handoff-lose-second") { lost = true; return .init(status:200,payload:[:],error:URLError(.networkConnectionLost)) }
                if publicAction, flags.contains("--paper-preview-handoff-public-patch-no-acceptance") {
                    return .init(status:200,payload:["status":"approved"])
                }
                return .init(status:200,payload:direct ? estimate(id) : action(id))
            }
        }
        if method == "POST", path == "/v1/jobs/\(PaperPreview.jobID)/media" {
            guard let client = body["clientAssetId"] as? String, UUID(uuidString: client) != nil, let hash = body["contentHash"] as? String, let count = body["sizeBytes"] as? Int, body["mime"] as? String == "image/png", body["tags"] as? [String] == ["signature"] else { return .init(status:422,payload:["status":422,"title":"Invalid sample signature registration"]) }
            let id = clients[client] ?? UUID().uuidString.lowercased(); clients[client] = id
            if let old = assets[id], old["contentHash"] as? String != hash { return .init(status:409,payload:["status":409,"title":"Client asset collision"]) }
            if assets[id] == nil { assets[id] = ["id":id,"organizationId":org,"jobId":PaperPreview.jobID,"uploaderUserId":PaperPreview.actorID,"kind":"photo","mime":"image/png","sizeBytes":count,"originalFilename":"signature.png","contentHash":hash,"storageKey":"sample/\(id)","uploadState":"registered","tags":["signature"],"archived":false,"createdAt":now,"updatedAt":now] }
            return .init(status:200,payload:["asset":assets[id]!,"uploadTarget":["url":"https://sample-upload.thorbis.invalid/\(id)","method":"PUT","expiresAt":expiry,"headers":["Content-Type":"image/png"]]])
        }
        if method == "PUT", url.host == "sample-upload.thorbis.invalid" {
            if interruptUpload { interruptUpload = false; return .init(status: 200, payload: [:], error: URLError(.networkConnectionLost)) }
            let id = url.lastPathComponent
            guard let asset = assets[id], SHA256.hash(data: input).map({ String(format:"%02x",$0) }).joined() == asset["contentHash"] as? String,
                  input.count == asset["sizeBytes"] as? Int, CGImageSourceCreateWithData(input as CFData, nil).map({ CGImageSourceCreateImageAtIndex($0, 0, nil) != nil }) == true else { return .init(status:422,payload:[:]) }
            bytes[id] = input; return .init(status:200,payload:[:])
        }
        if method == "POST", path.hasPrefix("/v1/media/"), path.hasSuffix("/confirm") {
            let id = String(path.dropFirst("/v1/media/".count).dropLast("/confirm".count))
            guard bytes[id] != nil, assets[id] != nil else { return .init(status:422,payload:["status":422,"title":"Sample bytes not stored"]) }
            assets[id]?["uploadState"] = "stored"; return .init(status:200,payload:assets[id]!)
        }
        return nil
    } }
}

/// Zero-layout, noninteractive observation of the isolated transport ledger only.
struct JobEstimateHandoffReceiptMetadata: UIViewRepresentable {
    final class ReceiptView: UIView {
        override var accessibilityValue: String? {
            get { JobEstimateHandoffPreview.shared.receipt }
            set { }
        }
    }
    func makeUIView(context: Context) -> ReceiptView {
        let view = ReceiptView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = true
        view.accessibilityIdentifier = "handoff-canonical-receipt"
        view.accessibilityLabel = "Anonymized sample approval receipt"
        return view
    }
    func updateUIView(_ view: ReceiptView, context: Context) { }
}

struct JobEstimateHandoffPreviewControls: View {
    @EnvironmentObject private var session: SessionController
    @EnvironmentObject private var api: APIClient
    @State private var proof = ""
    var body: some View {
        DisclosureGroup("Sample testing controls") {
            Button("Change sample workspace shortly") { delayed { JobEstimateHandoffPreview.shared.changeWorkspace() } }
            // A foreground or reconnect check that finds the same authority: nothing changes.
            Button("Check sample session shortly") { delayed {} }
            Button("End sample session shortly") { delayed(restore: true, fromMove: true) { JobEstimateHandoffPreview.shared.endSession() } }
            if ProcessInfo.processInfo.arguments.contains("--paper-preview-handoff-retire-api") {
                Button("Retire sample API shortly") {
                    Task { @MainActor in
                        await Self.waitBeforeChange(seconds: 20)
                        api.invalidateRequests()
                    }
                }
            }
            Button("Choose sample workspace shortly") { delayed(restore: true) { JobEstimateHandoffPreview.shared.chooseWorkspace() } }
            Button("Interrupt next membership read") { JobEstimateHandoffPreview.shared.interruptNextMembership() }
            Button("Interrupt next signature upload") { JobEstimateHandoffPreview.shared.interruptNextUpload() }
            Button("Fail next approval link") { JobEstimateHandoffPreview.shared.failNextMint() }
            Button("Allow sample unlock") { JobEstimateHandoffPreview.shared.allowUnlock() }
            Button("Refresh sample receipt") { proof = JobEstimateHandoffPreview.shared.receipt }
            Text("Sample approval receipt").accessibilityIdentifier("handoff-sample-receipt").accessibilityValue(proof)
            Text("Sample session checks").accessibilityIdentifier("handoff-sample-checked").accessibilityValue(session.verificationRevision.uuidString)
            Text("Sample live session").accessibilityIdentifier("handoff-sample-session").accessibilityValue("\(session.generation.uuidString) | \(session.activeOrganization?.id ?? "none") | \(session.phase)")
        }.font(Theme.font(13)).padding(.horizontal, Theme.gutter)
    }
    private func delayed(restore: Bool = false, fromMove: Bool = false, _ change: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            let delay: Int64 = ProcessInfo.processInfo.arguments.contains("--paper-preview-handoff-slow-invalidation") ? 20 : 4
            await Self.waitBeforeChange(seconds: delay, fromMove: fromMove); change()
            if restore { await session.restore() } else { await session.revalidate() }
        }
    }
    /// How long a "shortly" control waits before it changes the session or the API:
    /// - With `--paper-preview-handoff-long-description`: 10 s from the open Description
    ///   (`PaperPreview.descriptionOpened`), as CustomerJobDocumentBook does.
    /// - Else for "End sample session shortly" (`fromMove`) with `--paper-preview-handoff-slow-invalidation`:
    ///   `seconds` (20) from the move to another estimate (`PaperPreview.estimateBrowsingMoved`). 20 s is more
    ///   than the test's 15 s wait for the second estimate. Tapped by hand without browsing, it never ends the session.
    /// - Otherwise: `seconds` from the tap.
    /// The first two start counting only at the state the UI test checks, so on a slow simulator the taps that reach
    /// that state cannot use up the delay; what the test does after that state still runs inside it. The third
    /// counts from the tap, so slow taps can still use it up.
    @MainActor private static func waitBeforeChange(seconds: Int64, fromMove: Bool = false) async {
        guard ProcessInfo.processInfo.arguments.contains("--paper-preview-handoff-long-description") else {
            if fromMove, ProcessInfo.processInfo.arguments.contains("--paper-preview-handoff-slow-invalidation") {
                while !PaperPreview.estimateBrowsingMoved {
                    try? await Task.sleep(for: .milliseconds(100))
                    if Task.isCancelled { return }
                }
            }
            try? await Task.sleep(for: .seconds(seconds))
            return
        }
        while !PaperPreview.descriptionOpened {
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return }
        }
        try? await Task.sleep(for: .seconds(10))
    }
}
#endif
