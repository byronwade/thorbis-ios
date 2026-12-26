# API gaps

The iOS app only shows records the Thorbis API returns. A missing route is listed here, and a rejected request is shown as the server's error.

## Draft estimate lines

`POST /v1/estimates/{id}/revise` replaces the lines of a sent or declined estimate, and edits an unsent draft in place when the body carries the draft's `updatedAt` as `expectedUpdatedAt` (web PR #1626, live since 25 December 2026). Without it the answer is 409 `draft_token_required`; with an old one it is 409 `stale_draft`, and the app shows the newer lines before it saves again.

Approved estimates stay on the change-order path. Issued, paid, and void invoices do not accept line edits. Draft invoice lines still save through `POST /v2/invoices/{id}/lines`.

## Editing a booked job

`POST /v1/jobs/{id}` (`jobs.update`), `userId: null` on `/assign` and `scheduledFor: null` on `/schedule` came with web PR #1626. Edit job, "No one for now" and "Clear the time" use them. A refused save keeps what was typed, with the server's words.

The address stays once the job has an estimate, an invoice or a billing schedule (409 `job_address_on_paper`), and it is never queued: only the server knows whether it is on paper, and a late refusal would hold back the other work done on the job. Titles and notes are queued as the `jobs.update` command.

Clearing a time does not tell the customer. The confirm says so.

## Customer records compiled from jobs

- A job has no list of contacts and no list of service locations. `JobRecord` has one optional `locationId`, and that id is one of the customer's service locations. Contacts and service locations stay on the customer (`GET /v1/customers/{id}/contacts`, `GET /v1/customers/{id}/locations`).
- There is no customer-wide route for job notes, media or documents. The customer profile loads each job (`GET /v1/jobs/{id}/notes`, `GET /v1/jobs/{id}/media`) and groups the rows. Documents are media whose kind is not `photo`.
- Customer history (`GET /v1/customers/{id}/history`) emits `contact`, `location`, `estimate`, `job`, `invoice`, and `payment`. It does not emit calls, messages, or photos. A payment entry has no invoice id, so it cannot open a payment or an invoice.
- Customer notes: `GET` and `POST /v1/customers/{id}/notes` are on the API behind the `customer_notes` feature, which stays off until database update 0152 is in production. With the feature on, the app reads and adds the company's notes (`CustomerServerNotes`); with it off, it keeps notes on this phone only (`CustomerNotesStore`). The POST has no idempotency key, so after an answer that got lost the app reads the notes again before it sends the same one twice.
- `GET /v1/invoices?customerId=` can come back empty for a technician who can still read invoices on an assigned job. The profile also reads `GET /v1/jobs/{id}/invoices` and keeps the customer list when that route answers 404 or 405. Estimates and invoices are skipped entirely when the person lacks `estimate.view` or `invoice.view`.

## Activity

- Calls have a log and a detail (`GET /v1/calls`, `GET /v1/calls/{id}`, `GET /v1/calls/{id}/recording`, `POST /v1/calls/{id}/link`). There is no text-message thread route: a message row opens the job or the contact only when that row already names one. A row that names neither stays closed.
- Customer history payments do not include an invoice id, so those rows cannot open a payment or an invoice. A payment on an invoice's own activity does, because that screen already has both ids.
- Job activity comes from `GET /v1/activity/job/{id}` with the job's notes and photos. The app names a coworker only when it has read the company's roster (`job.assign`) or the record carries the name, so a technician can see an entry without its writer's name. Of the actions the server offers for an entry it sends Undo reschedule and Resume job; an action that asks for a reason is not shown.
- Customer history does not include photos, notes, calls, or messages. A photo opens only when a row already names the job and the file.

## Working without signal

What a person does without signal waits on the phone (`FieldOutbox`) and is sent in order: a job waits for its customer, an estimate for its job. An action with an offline command goes to `POST /v1/commands`; one without goes to its ordinary route when there is signal, with a repeat that is safe. These have no offline command on any branch:

- **Schedule, issue an invoice, add a contact, add a property.** They wait on the phone and use the ordinary route. Contacts and properties take no idempotency key, so after an answer that got lost the app reads the customer's list before it sends one again.
- **An estimate for a job.** The server gives it an id of its own (`createRelatedEstimate`), so what waits under the phone's id is moved to the server's when it lands.
- **Archive or restore a customer, change or remove a contact or a property, equipment, memberships, the price book, roles and invites, a company's checklists.** The screen says it needs a connection and its button is off.
- **Change an invoice's lines or a saved estimate.** The server works out the sales tax and the total, and a customer signs and pays that total, so the phone does not guess it. Both say they need a connection.
- **Payments by card or link, refunds, voids, canceling a job, texts and emails typed by hand** need signal by rule. Cash and checks wait on the phone.

`jobs.create` is an offline command only on the web's newer branch. A server that refuses it gets the same job through `POST /v1/jobs` with the same key.

## Routes the app calls that are not on the API's main branch yet

The web repository lists every route this app calls in `contracts/mobile/ios-endpoints.json`, and its `pnpm check` refuses a change that drops one. The routes below are marked pending there, each with the web pull request that adds it. Until that pull request merges, the screen behaves as described.

| Route | Web PR | Until it merges |
| --- | --- | --- |
| `POST /v1/account-lifecycle/reauthentications` | #1605 (BYR-1606), then #1606 and #1607 | Delete account says it is not available yet. #1607 also approves the retention policy, so deletion works only after all three. |
| `GET /v1/jobs/{id}/service-context` | #1608 (BYR-1599) | The job reads the customer, contacts and locations separately (`JobServiceContextLoader`). |
| `POST /v1/invoices/{id}/approved-estimates`, `GET /v1/invoices/{id}/revisions` | #1614 (BYR-1611) | Changing an issued invoice is hidden: the `invoice_revisions` feature is off. |
| `POST /v1/invoices/{id}/void` | None yet | Void is not in the invoice's menu, a refund is for the whole payment, and papers show no license line or terms. The app offers all three once the server lists the invoice's due date among its fields, which arrived with voiding (`SessionController.serverVoidsInvoices`). |

The web's list lacks the void route above, and `POST /v1/estimates/{id}/commercial-documents/preview` and `POST /v1/invoices/{id}/commercial-documents/preview`. Both are on main, and the app reads the license line and terms of an estimate or an invoice from them, only on a server that prints terms (`SessionController.serverPrintsTerms`). They issue nothing. `ios_routes.py --check` names all three until the web's list has them and the copy here is refreshed.

These came with the web's team, account and time changes and have no row on that list yet. `python3 scripts/ios_routes.py --check` fails on each of them until the web's list names it and the copy here is read again (`--refresh <web checkout>`):

| Route | On main | On a server without it |
| --- | --- | --- |
| `GET /v1/organization/role-members/{id}/access` | yes | Without its `administration` field a member's page offers no built-in roles, and handing over the company follows the app's own check. |
| `POST /v1/organization/role-members/{id}/built-in-role` | no | Same as above. |
| `POST /v1/organization/invitations/{id}/resend` | no | Send again is not shown. |
| `POST /v1/public/invitation-links/read` | no | An invitation opens to the sign-in as before, and one that is over says so after it. |
| `GET`/`POST /v1/organization/leave` | no | Leave company is not shown. |
| `GET /v1/account-lifecycle/deletion` | no (#1621, #1623) | Delete account does what it did before. |
| `GET /v1/jobs/people`, `GET /v1/jobs/{id}/people` | no | A technician sees "Another tech" where a name would be. |

`GET /v1/jobs/{id}/people` also names whoever wrote a note or photo, or once had a follow-up. A job has one technician and no list of helpers, so the app names those people beside what they wrote and never as people on the job.

What's New says nothing about these yet, because people would look for things that are not there. Once the server is live, the next note can take these lines, word for word:

```json
{ "symbol": "person.2", "title": "Names on your coworkers’ work", "detail": "Technicians now see who holds a job and who wrote its notes." },
{ "symbol": "person.badge.key", "title": "Change what someone can do", "detail": "Give a teammate another role from their page, and send an invitation again with one tap." },
{ "symbol": "doc.text", "title": "Your license and terms on papers", "detail": "Add your license line and your terms in company settings, and choose if customers get visit emails." },
{ "symbol": "rectangle.portrait.and.arrow.right", "title": "Leave a company or delete your account", "detail": "Settings says what stays with the business before you decide." }
```

Routes that are there but wait for a switch: checklists (`job_checklists`, after database update 0153), customer notes (`customer_notes`, after 0152) and reopening a job (`job_reopen`). The app hides each one while its feature is off.

## Which company a change is for

One sign-in has one company open on the server. The app sends `Thorbis-Expected-Organization` with every change, except `/v1/commands`, where each command names its own company. A server that knows the header answers 409 `organization_changed` when another company is open; the app opens its own again and sends the change once more (`CompanyMismatch`). A server that doesn't know the header ignores it.

## The company's time zone

Visits, days and months follow the company's zone (`CompanyTime`). The zone is a company fact, and only people who may change company settings can read those (`GET /v1/organization/profile`). For everyone else the app reads `timeZone` from `GET /v1/reports/schedule`, at most once a day, because no smaller route names it. That report reads every job the person can see, so a field on `GET /v1/features` or the sign-in answer would be better.

The answer can come after the first screen, when the first launch had no signal. If the company's zone then shows other times than the phone's, the change waits until no page, sheet or typed text is open, because the main screen is made again (`CompanyTimeRedraw`). Only the server's own answer counts, never the copy of the profile saved on the phone.

## Deleting an account

- A request cannot be taken back: the server has no route for it and no waiting time, so the app says so before it is sent.
- No answer ever says that an account was deleted: the sign-in just ends, as it also does when a password changes or an owner takes someone off the team. So the app does not claim it. The login screen says what is known, keeps the work on the phone, and offers to clear it (`AccountDeletionWatch`). A 401 with a code for a deleted account, or a public route that answers for the request's id, would let it say so.
- The routes need an open company. Someone who is in no company is pointed to support.
