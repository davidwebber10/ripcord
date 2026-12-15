# Ripcord HTTP API

[Back to the README](../README.md) · [Node.js client](../examples/client.mjs) · [Sample request](../examples/negative.json)

Use HTTP/1.1 over the Unix domain socket at `~/.ripcord/api.sock`. The socket has mode `0600` and the service checks the peer’s macOS user ID. Clients need access to the same logged-in account. Ripcord does not listen on a network interface.

## Submit a check

Start Ripcord. After the initial text-mode setup, submitting a job opens Skydive if needed. From the project root, run the following in one shell. Save the request key so a retry can recover the existing job.

```sh
socket="$HOME/.ripcord/api.sock"
key="$(uuidgen)"
printf 'Request key %s\n' "$key"
curl --silent --show-error --unix-socket "$socket" \
  -H 'Content-Type: application/json' \
  -H "Idempotency-Key: $key" \
  --data-binary @examples/negative.json \
  http://localhost/v1/jobs
```

A new request returns HTTP `202` and a ticket. These values are illustrative.

```json
{
  "id": "174f7154-285a-4bdf-90c7-05954907be23",
  "mode": "report",
  "state": "starting",
  "created_at": "2026-12-15T05:00:00Z",
  "updated_at": "2026-12-15T05:00:00Z",
  "expires_at": "2026-12-15T05:03:00Z",
  "detail": "Preparing the Skydive composer."
}
```

Assign `job` the returned `id`. Poll about once a second until the state is terminal. Fetch the report only when the ticket reads `completed`.

```sh
job="REPLACE_WITH_RETURNED_UUID"
curl --unix-socket "$socket" "http://localhost/v1/jobs/$job"
curl --unix-socket "$socket" "http://localhost/v1/jobs/$job/report"
```

## Routes

| Method | Path | Success |
| --- | --- | --- |
| GET | `/v1/status` | `200` with version, pause status, launcher state and active job ID when occupied |
| POST | `/v1/skydive/launch` | Empty body. Returns `200` with launcher status. Opens the composer without submitting a prompt or restarting a running instance. |
| POST | `/v1/jobs` | `202` for a new ticket, `200` for an existing request key with the same parameters |
| GET | `/v1/jobs/{id}` | `200` with a job ticket |
| GET | `/v1/jobs/{id}/report` | `200` with UTF-8 Markdown, or `409` if no report exists |
| POST | `/v1/jobs/{id}/cancel` | `200` with the ticket. A terminal ticket stays unchanged. |

Cancelling ends the Ripcord wait and discards the unsaved form. If Skydive is still operating, use its own **Stop Skydive** control.

### Opening the composer without submitting work

```sh
curl --unix-socket "$HOME/.ripcord/api.sock" -X POST http://localhost/v1/skydive/launch
```

The launcher looks only in known installation locations and verifies the installed app’s code signature before launching. The endpoint takes no path, arguments or prompt. It shares the same desktop reservation as jobs and refuses to interrupt a task or replace an existing draft. `GET /v1/status` does not open Skydive.

## Job fields

The request body is a JSON object. Use `Content-Type: application/json` with a known `Content-Length`. The server accepts up to 64 KiB of body data and 8 KiB of headers. It handles one request per connection. Streaming uploads, browser-origin requests and arbitrary callback URLs are unsupported.

| Field | Type | Behavior |
| --- | --- | --- |
| `instructions` | string, required | Nonempty brief. Limit of 32,000 UTF-8 bytes in report mode or 4,000 in task mode. |
| `title` | string | Window heading up to 90 characters on one line. |
| `mode` | string | `report` by default. `task` skips the report window. |
| `report_format` | string | Optional format or rubric up to 8,000 UTF-8 bytes in report mode. |
| `timeout_seconds` | integer | 30 through 3,600, default 600. Measures time from ticket creation. |
| `fresh_session` | boolean | Defaults to false. True resets an existing idle session with an empty editor. A closed app opens once regardless of this flag. |

The report text is limited to 128 KiB and saved as plain UTF-8, with leading and trailing whitespace trimmed and one trailing newline. Treat it as untrusted output.

## Job states

| State | Terminal | Meaning |
| --- | --- | --- |
| `starting` | No | Ripcord reserved the job and is preparing the editor. |
| `running` | No | Skydive signaled activity after submission. |
| `completed` | Yes | Ripcord saved a report. Read the report to determine the test verdict. |
| `submitted` | Yes | A task-only job returned to idle. Verify the outcome separately. |
| `failed` | Yes | The job could not be prepared or sent. Inspect the detail. |
| `unconfirmed` | Yes | Ripcord cannot confirm the outcome. Check for partial execution. |
| `timed_out` | Yes | The waiting period expired. Skydive may still be working. |
| `cancelled` | Yes | The local wait ended at the caller’s request. |

## Retries and errors

Send a unique `Idempotency-Key` for each intended job. Keys can contain 1–128 ASCII letters, digits, dots, hyphens or underscores. Reusing a key with the same normalized request retrieves its original ticket, including terminal failures. Reusing it with different fields returns `409 key_reused`. A key remains effective while its job receipt exists.

If your connection drops, use the same key and identical payload. Starting a new job with a different key can repeat a desktop action. After a service restart, unfinished tickets become `unconfirmed`. Ripcord never replays them automatically.

Errors use JSON with `status`, `code` and `message`. Use the code for programmatic handling.

| HTTP | Typical cause |
| --- | --- |
| `400` | Invalid framing, job fields, timeout, or key |
| `403` | Browser-origin request |
| `404` | Unknown job or route |
| `409` | Existing draft, busy desktop, conflicting key or unavailable report |
| `413` / `415` | Oversized body or unsupported content type |
| `503` | Paused service, missing permission or unavailable Skydive installation |

A `202` only confirms that Ripcord accepted the job. Check its eventual ticket before drawing conclusions.
