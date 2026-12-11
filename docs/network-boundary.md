# Network boundary (M4)

The network activity log is a record of **the app's own network activity**. It is not proof that no data can leave the Mac. This page says exactly what the log covers.

| Process or path | In the log | How |
| --- | --- | --- |
| Main app: features, Skills, connectors, web search | Yes | Only `OpNetwork.NetworkGate` opens connections. `scripts/network_lint.sh` fails CI if any other source file in `Sources/`, `Apps/`, `Providers/` or `Tools/` uses URLSession, URLRequest, Network.framework or sockets. |
| Model and asset downloads | Yes | `ModelDownloader` goes through the gate, for planner and speech models alike. Files are pinned in `catalogue/models.v0.json`, which ships inside the signed app bundle, by revision, size and SHA-256. Each file request and each redirect hop is a separate log entry. |
| Network model provider (a model server the user added on their own network) | Yes | `OpInferenceRemote` sends each generation through the gate as `modelEndpoint:<id>`, one entry per request. The prompt is not logged, only its length. See the rules below and docs/design/network-model-provider.md. |
| Voice: speech to text (whisper.cpp) and spoken replies (system voice) | No traffic | whisper.cpp runs inside the app on downloaded models. Spoken replies use the system voice (AVSpeechSynthesizer on the Mac, Windows.Media.SpeechSynthesis on Windows). Audio is never saved or sent. If the user installs more system voices in macOS or Windows settings, the system downloads them outside the app. |
| Model runtimes (MLX, llama.cpp) | No traffic | The providers load models from disk only. The Hugging Face client inside swift-transformers is never asked to download, so its network code never runs. |
| Update checks and downloads (Sparkle, direct-download edition) | Yes, but not carried by the gate | Sparkle opens its own connections (Gagan's decision, 2026-12-07). `UpdateController` evaluates the gate's `NetworkPolicy` (offline switch, HTTPS, updater hosts `github.com`, `githubusercontent.com`) before each check and download and stops Sparkle when it says no, and logs each check and download, labelled as Sparkle's. Sparkle asks before its first automatic check and sends no system profile. Builds without a Sparkle key have no updater. See docs/release/mac-alpha.md. |
| Privileged helper | No network | The helper gets no network entitlement. |
| MCP servers and other external processes | Partly | Launching a server and each tool call are logged. The server's own traffic happens outside the app and is labelled as such. |
| Apple system services (for example Foundation Models, if adopted) | No | Outside the app's control. Disclosed in Settings. |
| Third-party packages | Not called | Some dependencies contain networking code that the app never calls. The lint covers our own sources, not dependencies, so new dependencies are reviewed for network use. |

## Rules the gate enforces on every request
- **Offline switch**: when it's on, every request is refused and logged as blocked. It starts off: the app makes no requests until the user starts something that needs the network, such as a model download.
- **Allowed hosts for each initiator**: app features have fixed host lists. Skills get only their manifest's `networkDomains`. The downloader gets the catalogue's hosts (`huggingface.co`, `*.hf.co`). Anything else is refused.
- **HTTPS only**, and no credentials in URLs.
- **Redirects** are followed by the gate, never by the transport, and each hop is checked against the same rules.
- **User content** (file text, clipboard, selected text, contacts, messages) needs a disclosure the user approved for that action. The executor raises such a step to Level 2 (rule R012) and shows the exact text and host; the gate then asks the confirmation manager (`setDisclosureVerifier`) whether the request's `disclosureId` is approved for that host, and refuses it otherwise (`disclosureNotApproved`). A disclosure is single use and closes when its step finishes.
- **Web lookup** (`OpWeb`) is off until the user enables a provider. Enabling one writes its hosts into the policy as `app:webLookup.<provider>`: Wikipedia `wikipedia.org`, Brave `api.search.brave.com`, Kagi `kagi.com`. Disabling removes them. The search query is shown in Network Activity; API keys travel only in headers and are never logged.

- **Model endpoints** (`modelEndpoint:<id>`): only the one host and port the user added, and only at a private address: 10/8, 172.16/12, 192.168/16, loopback, link-local, IPv6 unique local, plus Tailscale's 100.64/10 when the user turns it on. There is no override for public addresses. A host name must resolve only to private addresses, checked before each request; a DNS answer that changes between the check and the connection (DNS rebinding) is a known gap, so Settings suggests an IP address. HTTP is allowed here (most home model servers have no TLS) and Settings marks such an endpoint "Not encrypted". Redirects are refused. Task text, including file contents the task read, is covered by the consent the user gives when adding the endpoint instead of a per-action disclosure. The offline switch blocks it like everything else. What the server does with a prompt, and whether it forwards requests elsewhere, is outside what Sevo can check.

## What a log entry holds
Time, initiator, purpose, method, host, path (query values replaced by "…"), bytes sent and received, a payload summary written by the caller, the outcome (completed, blocked or failed), the status or reason, and the duration. Entries stay in the local SQLite store for 30 days by default and are never sent anywhere.

## Not yet verified
An independent check that the app makes no connections outside the gate, for example a firewall test in CI, is a 1.0 goal (PRD section 11).
