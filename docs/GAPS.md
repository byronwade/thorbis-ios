# API gaps

The iOS app only shows records the Thorbis API returns. A missing route is listed here, and a rejected request is shown as the server's error.

## Draft estimate lines

`POST /v1/estimates/{id}/revise` replaces the lines of a sent or declined estimate. On the API's main branch it does not edit an unsent draft. A never-issued draft is refused (409, expected revision 0, current none), and a changed draft is refused (409, "a replacement draft already exists").

Web PR #1615 (BYR-1612) lets revise edit an unsent draft in place when the body carries the draft's `updatedAt` as `expectedUpdatedAt`. Without it the answer is 409 `draft_token_required`; with an old one it is 409 `stale_draft`. The app already sends `expectedUpdatedAt`. Until #1615 merges, saving draft lines fails against production, and the editor keeps the edits on screen with the server's error.

Approved estimates stay on the change-order path. Issued, paid, and void invoices do not accept line edits. Draft invoice lines still save through `POST /v2/invoices/{id}/lines`.

## Editing a booked job

`POST /v1/jobs/{id}` (`jobs.update`), `userId: null` on `/assign` and `scheduledFor: null` on `/schedule` come from web PR #1626. Edit job, "No one for now" and "Clear the time" use them. A server without them refuses the save, and the sheet keeps what was typed with the server's words.

The address stays once the job has an estimate, an invoice or a billing schedule (409 `job_address_on_paper`), and it is never queued: only the server knows whether it is on paper, and a late refusal would hold back the other work done on the job. Titles and notes are queued as the `jobs.update` command.

Clearing a time does not tell the customer. The confirm says so.

## Customer records compiled from jobs

- A job has no list of contacts and no list of service locations. `JobRecord` has one optional `locationId`, and that id is one of the customer's service locations. Contacts and service locations stay on the customer (`GET /v1/customers/{id}/contacts`, `GET /v1/customers/{id}/locations`).
- There is no customer-wide route for job notes, media or documents. The customer profile loads each job (`GET /v1/jobs/{id}/notes`, `GET /v1/jobs/{id}/media`) and groups the rows. Documents are media whose kind is not `photo`.
- Customer history (`GET /v1/customers/{id}/history`) emits `contact`, `location`, `estimate`, `job`, `invoice`, and `payment`. It does not emit calls, messages, or photos. A payment entry has no invoice id, so it cannot open a payment or an invoice.
- Customer notes: none on the API's main branch. Web PR #1611 adds `GET` and `POST /v1/customers/{id}/notes` behind the `customer_notes` feature. With the feature on, the app reads and adds the company's notes (`CustomerServerNotes`); with it off, it keeps notes on this phone only (`CustomerNotesStore`). The POST has no idempotency key, so after an answer that got lost the app reads the notes again before it sends the same one twice.
- `GET /v1/invoices?customerId=` can come back empty for a technician who can still read invoices on an assigned job. The profile also reads `GET /v1/jobs/{id}/invoices` and keeps the customer list when that route answers 404 or 405. Estimates and invoices are skipped entirely when the person lacks `estimate.view` or `invoice.view`.

## Activity

- Calls have a log and a detail (`GET /v1/calls`, `GET /v1/calls/{id}`, `GET /v1/calls/{id}/recording`, `POST /v1/calls/{id}/link`). There is no text-message thread route: a message row opens the job or the contact only when that row already names one. A row that names neither stays closed.
- Customer history payments do not include an invoice id, so those rows cannot open a payment or an invoice. A payment on an invoice's own activity does, because that screen already has both ids.
- Job activity comes from `GET /v1/activity/job/{id}` with the job's notes and photos. The app names a coworker only when it has read the company's roster (`job.assign`) or the record carries the name, so a technician can see an entry without its writer's name. Of the actions the server offers for an entry it sends Undo reschedule and Resume job; an action that asks for a reason is not shown.
- Customer history does not include photos, notes, calls, or messages. A photo opens only when a row already names the job and the file.

## Routes the app calls that are not on the API's main branch yet

The web repository lists every route this app calls in `contracts/mobile/ios-endpoints.json`, and its `pnpm check` refuses a change that drops one. The routes below are marked pending there, each with the web pull request that adds it. Until that pull request merges, the screen behaves as described.

| Route | Web PR | Until it merges |
| --- | --- | --- |
| `POST /v1/account-lifecycle/reauthentications` | #1605 (BYR-1606), then #1606 and #1607 | Delete account says it is not available yet. #1607 also approves the retention policy, so deletion works only after all three. |
| `GET /v1/jobs/{id}/service-context` | #1608 (BYR-1599) | The job reads the customer, contacts and locations separately (`JobServiceContextLoader`). |
| `GET`/`POST /v1/jobs/checklist-templates` and its `{templateId}`, `archive`, `restore` routes | #1617 (BYR-1599) | Checklists are hidden: the `job_checklists` feature is off. |
| `GET`/`POST /v1/jobs/{id}/checklist-runs`, `.../answers`, `.../complete` | #1617 (BYR-1599) | Same as above. |
| `GET`/`POST /v1/customers/{id}/notes` | #1611 (BYR-1609) | Customer notes are kept on this phone: the `customer_notes` feature is off. |
| `POST /v1/jobs/{id}/reopen` | #1612 (BYR-1611) | Reopen is hidden: the `job_reopen` feature is off. |
| `POST /v1/invoices/{id}/approved-estimates`, `GET /v1/invoices/{id}/revisions` | #1614 (BYR-1611) | Changing an issued invoice is hidden: the `invoice_revisions` feature is off. |

These came with the web's team, account and time changes and have no row on that list yet:

| Route | On main | On a server without it |
| --- | --- | --- |
| `GET /v1/organization/role-members/{id}/access` | yes | Without its `administration` field a member's page offers no built-in roles, and handing over the company follows the app's own check. |
| `POST /v1/organization/role-members/{id}/built-in-role` | no | Same as above. |
| `POST /v1/organization/invitations/{id}/resend` | no | Send again is not shown. |
| `POST /v1/public/invitation-links/read` | no | An invitation opens to the sign-in as before, and one that is over says so after it. |
| `GET`/`POST /v1/organization/leave` | no | Leave company is not shown. |
| `GET /v1/account-lifecycle/deletion` | no (#1621, #1623) | Delete account does what it did before. |
| `GET /v1/jobs/people`, `GET /v1/jobs/{id}/people` | no | A technician sees "Another tech" where a name would be. |

Draft line edits (#1615) use a route that exists on main with an older contract, as described above. Offer options on a new estimate saves the draft first and then edits it, so it needs #1615 too.

## Which company a change is for

One sign-in has one company open on the server. The app sends `Thorbis-Expected-Organization` with every change, except `/v1/commands`, where each command names its own company. A server that knows the header answers 409 `organization_changed` when another company is open; the app opens its own again and sends the change once more (`CompanyMismatch`). A server that doesn't know the header ignores it.

## The company's time zone

Visits, days and months follow the company's zone (`CompanyTime`). The zone is a company fact, and only people who may change company settings can read those (`GET /v1/organization/profile`). For everyone else the app reads `timeZone` from `GET /v1/reports/schedule`, at most once a day, because no smaller route names it. That report reads every job the person can see, so a field on `GET /v1/features` or the sign-in answer would be better.

## Deleting an account

- A request cannot be taken back: the server has no route for it and no waiting time, so the app says so before it is sent.
- The routes need an open company. Someone who is in no company is pointed to support.
