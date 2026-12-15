<p align="center">
  <img src="docs/ripcord.png" width="92" alt="">
</p>

<h1 align="center">Ripcord</h1>

<p align="center"><strong>Give Skydive a test brief. Get a Markdown report back.</strong></p>

<p align="center">
  <a href="#first-run">First run</a> ·
  <a href="#write-a-good-brief">Writing a brief</a> ·
  <a href="#use-it-from-dispatch">Dispatch</a> ·
  <a href="docs/api.md">HTTP API</a> ·
  <a href="#troubleshooting">Troubleshooting</a>
</p>

Ripcord is an experimental macOS menu-bar app for running desktop checks from Claude, Codex, or a script. A caller sends a brief and describes the report it wants. [Skydive](https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac) reads the brief, operates the real app, and writes its findings into Ripcord. The caller can wait for the answer or retrieve it later by job ID.

```sh
ripcord run examples/brief.md --format examples/format.md --fresh
```

The example opens Calculator, tests decimal arithmetic, and returns a report to your terminal. A useful first check is to compare the last line of the report with the **281.25** left on screen.

![The Ripcord report window for a Calculator test. The left pane has instructions and the requested format. The right pane has a plain-text report field and a Save report button.](docs/report-window.png)

> [!IMPORTANT]
> Skydive uses your **visible, unlocked Mac desktop**. Give it the desktop while a check is running. Ripcord accepts one job at a time. Use an isolated test account and keep private material off the screen.

## First run

You need a Mac running macOS 15 or later, a Swift 6.2+ toolchain with the macOS SDK, and a working Skydive installation. The CLI uses the standard library in `/usr/bin/python3`. The Swift package has no third-party dependencies.

1. Set up Skydive once and confirm it opens in text mode. After that, it can be fully closed when you start a job.
2. Clone this project and build the app.

```sh
git clone https://github.com/davidwebber10/ripcord.git
cd ripcord
./scripts/build.sh
./scripts/install.sh
export PATH="$HOME/.local/bin:$PATH"
ripcord launch
```

3. Check `ripcord status`. A ready launcher or `fresh_session_available: true` is a good starting point. If you see `accessibility_required`, use **Set up Accessibility…** in Ripcord’s menu. Only you can grant that permission in macOS. Finder and a terminal can have different permissions.
4. Run a short check with visible, verifiable results.

```sh
ripcord run examples/negative.json
```

This example requests a fresh session. Skydive changes the sign of 48.5, adds 8.75, and saves a short table. The expected final display is **−39.75**. The report can describe a failure or blocked step even when the job completed successfully.

The installer links the app into `~/Applications` and the client into `~/.local/bin`. Keep the checkout where it is. Nothing is added to Login Items. The paper-plane menu lets you pause requests, bring back a hidden report, see saved jobs, or quit.

### Choosing a session

- **`ripcord launch`** opens Ripcord and Skydive without sending a prompt. You can also choose **Open Skydive** from the paper-plane menu. If Skydive is already open, its current session stays intact.
- **`ripcord run` and `ripcord submit`** start both apps as needed. A closed Skydive launches once even if the request specifies `--fresh`. Status checks have no launch side effects.

- Use **`--fresh`** for repeatable, independent tests. Ripcord checks that the composer is empty and Skydive is idle, then requests a normal quit and relaunch if it was already open. This resets the current Skydive session. Ripcord never forces a quit.
- Omit it to keep the current session. A collapsed composer can report focus without accepting keyboard input. Ripcord will report a failed or unconfirmed job if it cannot verify the handoff.

## Write a good brief

A useful brief identifies the exact app, the starting state, the allowed actions, a stopping point, and something another person can check. Put the output requirements in a separate file so you can reuse the same rubric across tests.

**Example brief** · `check.md`

```text
Use only the shopping demo already open in the browser.
Start on the product page. Ask about available colors and choose one.
Compare two finishes, return to the picker, and check whether the
original selection is preserved. Leave the selected finish visible.

Do not add anything to the cart or submit any personal information.
If the demo is unavailable, stop and describe the blocker.
```

**Report format** · `rubric.md`

```text
Give each check a Pass, Fail, or Blocked verdict.
Record the expected state and the text actually displayed.
For a failure, include the shortest steps you found to reproduce it.
List anything you couldn't verify.
```

```sh
ripcord run check.md --format rubric.md --title "Finish comparison" \
  --fresh --out finish-report.md
```

The report goes to stdout by default. Progress, the request key, and the job ID go to stderr. `--out` creates a new file and refuses to overwrite an existing one.

## Use it from Dispatch

```sh
./scripts/install.sh --dispatch
```

This adds a local [Dispatch skill](dispatch/SKILL.md) that new threads can discover. The CLI also works in an existing thread. For example, you can ask a thread to run this check.

> Use Ripcord to test how Calculator recovers from division by zero. Run a fresh session, check a second calculation after clearing the error, and return the observed display for each step.

The model writes the brief and calls the same client available in your terminal. A different thread on this Mac can retrieve the job by ID. Both threads use the same desktop.

## Work with another process

| Need | Command |
| --- | --- |
| Open both apps without a job | `ripcord launch` |
| Check or start only the local service | `ripcord start` |
| Check launcher state and active job | `ripcord status` |
| Submit without waiting | `ripcord submit examples/recovery.json --fresh` |
| Read the current state | `ripcord get JOB_ID` |
| Reconnect after closing a terminal | `ripcord wait JOB_ID` |
| Retrieve a saved report | `ripcord report JOB_ID --out report.md` |
| Stop waiting and discard an unsaved report | `ripcord cancel JOB_ID` |
| Run the server in the foreground for diagnostics | `ripcord serve` |

**Stopping a job** requires a separate step if Skydive is still controlling the desktop. Use **Stop Skydive** in Skydive itself. Closing a terminal or cancelling the Ripcord wait does not end Skydive’s session.

For a one-off action, use `--task` with a text brief. This skips the report window. The strongest result available in this mode is `submitted`. Verify the outcome on screen.

### Direct HTTP

The [API reference](docs/api.md) covers request fields, response states, errors and retries. The server listens on an owner-only Unix socket. No TCP port is opened. The hostname in the following request is an HTTP placeholder.

```sh
curl --unix-socket "$HOME/.ripcord/api.sock" http://localhost/v1/status
```

A [dependency-free Node.js client](examples/client.mjs) submits a job, polls for completion and prints the saved Markdown. Run it with Node.js 20 or later.

```sh
node examples/client.mjs
```

## What happens during a run

1. **Reserve the desktop.** Ripcord checks the request key, validates the brief, and rejects concurrent submissions. An accepted job gets a UUID.
2. **Submit once.** The Swift driver checks the Skydive installation, Session menu, active editor and empty draft. It reads back the entire prompt before sending a single Return to the Skydive process.
3. **Collect the report.** A short prompt directs Skydive to a uniquely titled Ripcord window. The actual brief and report format are shown there. Skydive fills in the report and selects **Save report**.
4. **Return the evidence.** The client retrieves the saved text. Ripcord records interrupted or ambiguous attempts as `unconfirmed`. It never automatically retries a desktop action.

This uses the installed Skydive interface. It depends on its English accessibility labels and can break when that UI changes. The request asks Skydive to use the report window as its only written response. Skydive controls its own overlays.

## Trust and privacy

- **Trust boundary.** Any process running as your macOS user can submit desktop jobs or read stored reports. Only run Ripcord where you trust the other local programs. Do not expose the socket through a web server.
- **Data.** The local service stores job metadata, request fingerprints and completed reports under `~/.ripcord/jobs/`. It does not archive raw briefs. Reports persist until you remove them. Quit Ripcord before managing files there.
- **Screen content.** Skydive can see the visible brief and the apps it operates. Its own service and data handling still apply. Keep credentials, customer records and confidential material out of test briefs.
- **Limitations.** A saved report proves that text reached the form. Its accuracy still needs review. Instructions can limit the requested scope, but they cannot sandbox a desktop agent. Use disposable data for testing.

## Troubleshooting

| What you see | What to do |
| --- | --- |
| `not_running` | Skydive is closed. Launch it or submit a job to open it. |
| `text_mode_required` | Use Skydive in text mode once. Ripcord will not switch your input settings. |
| `launcher_missing` or `unknown_app` | Check the signed Skydive installation in `~/.codex/skydive/` or inside ChatGPT or Codex in Applications. |
| `multiple_instances` | Leave only one copy of Skydive running. |
| `not_focused` or `no_editor` | Open the empty composer. For an independent test, use `--fresh`. |
| `draft_present` | Finish or remove your own draft. Ripcord leaves it intact. |
| `busy` or `skydive_busy` | Wait for the active task to finish. No second job was queued. |
| `accessibility_required` | Use Ripcord’s setup menu and check access again. A local rebuild can require renewed permission. |
| `unconfirmed` or `timed_out` | Check the target app and Skydive before repeating any action. The task may have partially run. |
| Lost client connection | Use `ripcord wait JOB_ID`. If the ID was never received, resubmit the identical request with its original `--key`. |

## Development

```sh
swift test
./scripts/build.sh
```

Quit a running copy before rebuilding. The build produces an ad hoc signed `dist/Ripcord.app` for local use. The test suite exercises request parsing, idempotency, job transitions, recovery and private storage. It does not run a live desktop task. Use the [Calculator examples](examples/) for an end-to-end check.

| Location | Responsibility |
| --- | --- |
| [Swift service](Sources/RipcordCore/) | Local HTTP transport, validation, job receipts and storage |
| [Mac app](Sources/Ripcord/) | Menu bar, launcher integration, report window and job coordination |
| [CLI](bin/ripcord) | Model-neutral client and file handling |
| [Examples](examples/) | Reusable briefs, report formats and an independent HTTP client |
