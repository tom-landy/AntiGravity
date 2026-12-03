# Antigravity Mobile (Native iOS Client + Bridge)

A native SwiftUI iOS/iPadOS frontend for Google Antigravity, backed by a lightweight local Python bridge that drives the official Antigravity CLI (`agy`) over `stream-json`.

Built to replace the awkward mobile Safari text-input experience with a first-class iOS chat & agent interface.

## What's Included

- **`ios/` (`AntigravityMobile.xcodeproj`)** — Zero-dependency native SwiftUI app (iOS 17+):
  - Native multiline expanding composer (`TextField(..., axis: .vertical)`) with full iOS keyboard ergonomics (cursor trackpad, dictation, autocorrect, swipe typing, paste, undo, interactive scroll-to-dismiss, `⌘↩` send on hardware keyboards).
  - Auto-saved per-conversation drafts so switching apps never loses a typed prompt.
  - Quick slash-command chips (`/plan`, `/diff`, `/usage`, `/compact`, `/goal`, code fence) + explicit keyboard dismiss button.
  - Live SSE token streaming, collapsible Tool Call cards (parameters, output, duration, status), Markdown + fenced code blocks with 1-tap Copy.
  - Background/foreground resilience: turns keep running on the bridge if your iPhone locks, and the app syncs/re-attaches automatically when reopened.
  - Secure Bearer token storage in the iOS Keychain.
- **`bridge/` (`agy-bridge`)** — Lightweight FastAPI + SQLite bridge server:
  - Keeps a warm `agy --input-format stream-json --output-format stream-json` process per conversation and resumes conversations across restarts via `--conversation`.
  - Handles CLI-local slash commands (`/usage`, `/diff`, `/model`, `/context`) automatically via standalone `agy -p`.
  - Discovers workspaces under your configured root directories and protects against path traversal.
  - Includes a `--demo` mode so you can test the iOS app end-to-end before hooking up `agy`.

---

## Tonight's Quickstart (~5 Minutes)

### 1. Start the Bridge on Your Mac (or Linux VPS)

Make sure you have signed in to the Antigravity CLI once (`agy` in your terminal) and have Python 3.11+ (or [`uv`](https://docs.astral.sh/uv/)).

```bash
git clone https://github.com/tom-landy/AntiGravity.git
cd AntiGravity

# Point the bridge at the folder(s) containing your repos:
./bridge/start.sh --workspace ~/code
```

> Want to test the iOS UI immediately without `agy`? Run `./bridge/start.sh --demo`.

On startup, the bridge prints your **LAN URL** and auto-generated **Auth Token** (saved with `0600` permissions in `~/.antigravity-bridge/token`):

```text
  LAN URL     : http://192.168.1.42:8787
  Mode        : LIVE (agy)
  Workspaces  : /Users/you/code
  Auth Token  : <your-token>
```

### 2. Build & Install the iOS App in Xcode

1. Open `ios/AntigravityMobile.xcodeproj` in Xcode.
2. Select the **AntigravityMobile** target → **Signing & Capabilities**.
3. Pick your Apple Developer **Team** (and adjust the Bundle Identifier if needed, e.g. `com.<yourname>.antigravity-mobile`).
4. Select your iPhone as the run destination and press **Run (`⌘R`)**.

### 3. Connect Your iPhone

1. On first launch, the app opens **Bridge Settings**.
2. Enter the **LAN URL** (e.g. `http://192.168.1.42:8787`) and **Auth Token** printed by the bridge.
3. Tap **Test Connection**, then **Save**.
4. Tap the compose icon (`square.and.pencil`) to pick a workspace folder and start chatting!

---

## Using It Away from Home (Tailscale)

Install [Tailscale](https://tailscale.com) on both your Mac and iPhone, then expose the bridge privately to your tailnet with automatic HTTPS:

```bash
# On your Mac:
tailscale serve --bg 8787
```

Use your Tailscale HTTPS URL (e.g. `https://my-mac.tail12345.ts.net`) in **Bridge Settings** on your iPhone.

---

## Bridge Options & Tests

```bash
# Run bridge with multiple workspace roots and a default execution mode
./bridge/start.sh -w ~/code -w ~/notes --mode auto --port 8787

# Run the bridge test suite
cd bridge
uv sync --extra dev
uv run pytest -v
```
