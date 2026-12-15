# HTTP API

Start the server and visit `/docs` for request schemas and executable examples, or download `/openapi.json`. All application routes below use the `/v1` prefix. `GET /health` queries the database and reports the environment.

## Authentication and writes

Supply `Authorization: Bearer <access-token>`. A user with more than one active membership selects a group with `X-Group-ID`. The server resolves the role from the verified identity and active membership. The buyer review link independently restricts order, recipient, purpose, version, expiry and revocation. Production buyer decisions recheck the verified email against Supabase Auth.

Use a new UUID as `Idempotency-Key` for each intended command. Reuse it with the same body on retry. Versioned commands receive the last observed `expected_version`, which is the order's mutation counter. `revision` identifies the specific commercial specification. A proposal has its own version. On HTTP 409, read current state and present the discrepancy before making a fresh decision.

Ordinary JSON responses wrap `data`, `version` and `request_id`. Errors include `code`, `message_key`, `details` and `request_id`. Typical statuses are 401 for authentication, 403 for insufficient scope, 404 for unavailable objects, 409 for state or version conflicts, 410 for an expired/revoked review, and 422 for invalid input. Media content, receipt downloads and health use their declared representations.

## Joining a group

After sign-in and consent, POST the link's token to `/invites/preview`. This read-only check returns the invitation channel, role, whether a verified contact matches, whether a request is available, and the caller's own review status. It never reveals the invited address. A verified recipient can immediately accept or decline through `/invites/respond`.

A verified user with a different contact can explicitly agree to share their name and the contact shown in the preview. POST the token and the preview's contact as `expected_contact` to `/invites/request` to request a member role. If the verified contact changed, repeat the preview and confirmation. The same link and subject create one request. This cannot grant operator or leader privileges. Leaders see `join_requests` on `GET /team` and `GET /me/tasks?view=active`. Acknowledging a notification does not decide a request.

Leaders must independently verify the requester. POST a decision of `approve` or `decline` to `/join-requests/{rid}/respond`. Approval adds that account immediately and consumes the invitation. The approved user can check status and open the group from the link. Declining a request leaves the original invitation available to the intended recipient. Revoked, expired and consumed links cannot add another member.

## Workflow routes

| Actor and purpose | Methods and paths |
| --- | --- |
| Identity and membership | GET `/me`, `/team`. POST `/groups`, `/groups/{gid}/business-type`, `/groups/{gid}/invites`, `/invites/respond`, `/me/preferences`, `/me/availability`, `/team/policies` |
| Intake and evidence | POST `/orders`, `/orders/{oid}/extract`, `/orders/{oid}/confirm-fields`. PATCH `/orders/{oid}/draft`. GET `/orders`, `/orders/{oid}` |
| Cost and plan | POST `/orders/{oid}/quotes`, `/orders/{oid}/plans`, `/orders/{oid}/assignments`. A member responds to an offer at `/assignments/{aid}/respond` |
| Buyer agreement | POST `/orders/{oid}/review-links`, `/review-links/{rid}/revoke`, `/orders/{oid}/resubmit-delivery`. GET `/review/{token}` after signing in. POST `/review/message`, `/review/decision`. Subjects are quote, sample, change, delivery and read-only status |
| Production | POST `/orders/{oid}/samples`, `/orders/{oid}/release`, `/batches/{bid}/progress`, `/batches/{bid}/inspect`. Members read `/me/work`. POST `/sync/events` accepts a batch plus progress with a durable client event ID |
| Change Ripple | POST `/orders/{oid}/changes`, `/changes/{cid}/analyze`, `/changes/{cid}/approve`, `/changes/{cid}/apply`. A declined change can be reviewed at POST `/changes/{cid}/retain-terms`. Approved receipt available to the leader at GET `/changes/{cid}/receipt.txt` |
| Accounts | GET `/members/me/accounts`. POST `/orders/{oid}/payments`, `/payments/{pid}/record-evidence`, `/corrections`, `/corrections/{cid}/resolve`, `/orders/{oid}/settlements`, `/settlements/{sid}/approve` |
| Assistance | POST or GET `/assist/sessions`. POST `/assist/sessions/{sid}/respond` and `/assist/sessions/{sid}/drafts`. GET `/assist/sessions/{sid}/account` and `/me/assisted-drafts` |
| Worklist and tools | GET `/me/tasks`, `/me/tasks/{tid}`, `/agent/tools`. POST `/tasks/{tid}/acknowledge`, `/agent/actions`, `/devices/register`, `/devices/unregister`. WhatsApp preparation creates a user-reviewed draft. User-reported sharing has a separate command |
| Speech and media | POST `/media/upload-intent`, PUT bytes to `/media/{mid}/content`, GET `/media/{mid}/read-url`. POST `/speech/transcribe`, `/speech/speak` |

Group creation accepts an optional `business_type` of up to 80 characters. The active group's type is available in `GET /me`. A leader can update it with `{"business_type":"Catering"}` or clear it with `{"business_type":null}`.

## Order pages and production checks

`GET /orders` lists the leader's group orders newest first. Set `limit` to a page size between 1 and 100. The default is 50. For the next page, pass the returned `next_cursor` unchanged as `cursor`, keeping the same view. A null cursor marks the end. With `view=active`, the server excludes closed and cancelled orders, lists `in_production` orders first, and sorts each section newest first. Both views return `active_count` for the entire group alongside the page's `items`.

`GET /orders/{oid}` includes a `member_names` map from member IDs to display names for people referenced by the order's assignments, payments, corrections and settlements. Clients can label reviews without requesting contact details.

The plan checks confirmed capacity for the limiting operation against each worker's accepted units and deadlines. Later commitments reserve earlier slots if the later slots cannot cover them. An open change holds new offers, acceptance, release, batch splitting and progress. A member can still decline an offer. The member's `GET /me/work` items expose `change_pending` and `sample_issue`. If a required sample is refused after release, the group must record a corrected sample before reporting more work or accepting inspected units.

## Resubmitting a declined delivery

After reviewing the affected work, a leader can send `POST /orders/{oid}/resubmit-delivery` with a new command key and the current order version.

```json
{"expected_version":32,"reason":"Rechecked the corrected handover with the buyer","safety_reviewed":true}
```

Only a paused order with a declined delivery on the current revision qualifies. The command preserves the decline, revokes previous delivery links and returns the new order version. Use that version to create a fresh review link with `subject` set to `delivery`. Settlement still requires fresh buyer approval.

## Notification taps

Push messages carry a task ID and a generic reminder. Android and web open the same inbox route. After sign-in and consent, the app looks up `GET /v1/me/tasks/{tid}` under the active group. Only the assignee in that group can resolve it. An unavailable task or a completed reminder falls back to the inbox. Opening a notification never changes groups, marks a task done or approves work.

To check delivery, register a test device, allow notifications and check quiet hours. With the member app in the background, send an assignment from a separate leader session. Tap the OS notification and confirm that My Work opens and the task remains in the inbox. Repeat with a new assignment after swiping the app away. Use a separate test account to check that an old notification cannot open someone else's work. Record browser and Android results separately.

## Example buyer decision

Send this body to `POST /v1/review/decision` with the intended buyer's access token and a command key. Use the token and proposal revision returned by the scoped review.

```json
{"token":"<review-token>","revision":1,"decision":"approve"}
```

A successful response records that buyer's decision. A change also requires all named internal approvals and the leader's apply command. The immutable receipt records the affected batch, amount, time, revised terms and approval history. Money fields are integer INR paise, counts are whole units, and unknown facts remain null or explicitly unresolved. Corrections append adjustment lines. A payment with an unknown outcome must be reconciled against evidence before it reduces a balance.

