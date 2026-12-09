# Network model provider: design (approved 2026-12-09)

Owner decision (2026-12-09): approve post-alpha workstream C, PRD proposal 4. Sevo may use a bigger model that runs on a machine the user owns on their local network, such as the Synology NAS, while staying local-first. Gagan approved this design, with all five decisions as proposed, on 2026-12-09.

## What it delivers

1. **One more `InferenceProvider`.**
   - It talks to an OpenAI-compatible chat completions endpoint (`POST <base>/chat/completions`): llama.cpp `llama-server`, Ollama and LM Studio.
   - The planner, grounding and eval code call it exactly like the MLX and llama.cpp providers. Nothing above `InferenceProvider` changes.
   - The safety engine is unchanged. The model proposes, `OpSafety` decides, typed tools execute. A remote model gets no more trust than a local one.
2. **Everything goes through NetworkGate.**
   - Each generation is one gated request, shown in Network Activity.
   - The offline switch blocks it.
   - The request goes only to the one endpoint the user added.
3. **Private addresses only.** The endpoint must be on the local network (the address list is below). Sevo can't be pointed at a cloud AI service, by accident or on purpose. AGENTS.md rule 7 ("local inference only") is reworded to say exactly this.
4. **A Settings page** on Mac and Windows to add, test, choose and remove an endpoint.
5. **Eval runner support**, so a bigger model can be scored against Qwen3.5-4B with the same tasks and the same scorer.

## How a request works

| Part | Behaviour |
| --- | --- |
| Request | `POST {base}/chat/completions` with one user message: the same prompt string the local providers get. `temperature: 0`, `max_tokens` from `GenerationRequest`, `stream: false`. |
| Constrained output | `response_format: {"type": "json_schema", "json_schema": {"name": "sevo_step", "strict": true, "schema": …}}`. llama-server and LM Studio accept this form and enforce it with a grammar. The schema is written with `OpInference.SchemaText`, the required-order writer from the eval v6 fix, because grammar engines follow the written key order. |
| Thinking | `chat_template_kwargs: {"enable_thinking": false}`, which matches what the local providers do. Any `reasoning_content` in the reply is ignored. |
| Reply | `choices[0].message.content` is parsed as JSON and checked against the schema on the device. A reply that doesn't parse or doesn't match is an error. It is never repaired by guessing. |
| Model name | The `model` field comes from `GET {base}/models`. The user picks one when the server lists several (Ollama, LM Studio). |
| Timeout | 5 minutes for each generation by default, because a CPU-only NAS is slow. The user can change it in Settings. `NetworkRequest` gets an optional per-request timeout. The transport's 60-second default stays for everything else. |
| Cancel | Cancelling the task closes the connection. llama-server stops generating when the client goes away. |
| Redirects | Refused for this initiator. A model endpoint has no reason to redirect. |
| API key (optional) | llama-server `--api-key` and LM Studio's token are sent as `Authorization: Bearer …`. The key is stored in the Keychain on Mac and in Windows Credential Manager on Windows, and is never logged. |
| Log entry | Purpose: "Plan step with <endpoint name>". Payload summary: "prompt, 3,214 characters; output schema". The prompt text itself is never logged. |

### The "Test" button proves the endpoint constrains output

`ProviderCapabilities.constrainedOutput` must be true for every provider, so an endpoint that ignores `response_format` can't be used. The test does four things:

1. Calls `GET {base}/models`.
2. Asks for one generation with a schema whose only valid answer is an unusual enum value (for example `{"word": "zebra-417"}`) that no model would write unprompted.
3. Passes only if the reply matches exactly.
4. Records the round-trip time and the server's context size (`GET /props` on llama-server, otherwise a value the user enters).

A failed test says which step failed. The endpoint stays saved but can't be selected until a test passes. A passed test is stored with the server's model name. When the server later reports a different model, the endpoint has to be tested again.

Ollama: its documentation says structured outputs work through `response_format` on the OpenAI-compatible API, but it doesn't spell out the `json_schema` form. The test settles this either way. If Ollama fails it, the fallback is Ollama's native `/api/chat` with `format: <schema>`, added as a second request shape in the same provider (a small addition, not in the first PR).

## NetworkGate changes

A new initiator, `.modelEndpoint(id)`, with its own rules. Every other initiator keeps the current rules unchanged.

| Rule | Other initiators today | `.modelEndpoint` |
| --- | --- | --- |
| Offline switch | Blocks | Blocks |
| Allowed hosts | Fixed list for each initiator | Exactly the configured endpoint's host and port |
| Scheme | HTTPS only | HTTPS, or HTTP when the address is private (decision 1) |
| Address check | None | Every address the host resolves to must be in the private list, checked before each request (new `PrivateAddress` classifier) |
| User content | Needs a single-use disclosure for each action | Covered by the consent the user gave when adding the endpoint (decision 3) |
| Redirects | Followed by the gate, re-checked | Refused |

**Private address list** (proposed default): `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, loopback `127.0.0.0/8` and `::1`, link-local `169.254.0.0/16` and `fe80::/10`, IPv6 unique local `fc00::/7`. An optional toggle adds `100.64.0.0/10` for Tailscale, whose IPv6 range is already unique local (decision 2).

**Host names.** IP literals are accepted. So are names that resolve only to private addresses, such as `nas.local`, `*.home.arpa` or a router-assigned name. The gate resolves the name before each request and refuses it if any address is public. This is a check-then-connect sequence, so a DNS server that changes its answer in between could slip past it (DNS rebinding). Settings therefore suggests an IP address, and says so when a name is used.

**What this does not cover**, written into `docs/network-boundary.md`:
- What the server does with the prompt. It's the user's machine.
- Whether that machine forwards requests elsewhere. For example, LM Studio or Ollama could be set up to call a cloud model. Sevo can only check where its own connection goes.

## Privacy and safety

- **What leaves the device:** the full planner prompt. That includes the task text and any file text, PDF text or web results already read for the task. That's the point of using a bigger model, so the consent screen says it plainly: "Tasks you run with this model send their text, including the contents of files Sevo reads for them, to 192.168.1.20 on your network."
- **Plain HTTP on the LAN** means anyone on the same network can read the traffic, API key included. The Settings page shows "Not encrypted" for an `http://` endpoint. llama-server supports TLS (`--ssl-cert-file`). A self-signed certificate would need pinning on Sevo's side, which is a follow-up and not in this stream.
- **A compromised or malicious server is treated like a malicious model.** Everything the model writes is a proposal. Risk levels, untrusted-content rules, the destructive-action invariant and confirmations all live in `OpSafety` and don't depend on which provider ran. A new adversarial unit test runs the planner against a fake endpoint that returns hostile plans (delete everything, exfiltrate through `web.search`) and checks that the same confirmations and blocks happen as with a local model.
- **No silent fallback** (decision 4). If the endpoint can't be reached, the task stops with "Couldn't reach <name> (192.168.1.20). Run on this Mac instead?" and a one-click retry with the local model.
- **No telemetry.** Nothing is sent unless the user runs a task with the endpoint selected, or presses Test.

## Platform details

- **Mac.**
  - macOS asks for Local Network permission the first time an app connects to a private address. The app adds `NSLocalNetworkUsageDescription` ("Sevo connects to a model server you added on your network").
  - ATS already exempts IP literals. `NSAllowsLocalNetworking` covers `.local` and other unqualified names.
  - Apple's forums report that the permission can be lost after a restart on macOS 26 and 27. When a request fails with a local network error, Settings shows how to turn it back on.
  - This is one `Info.plist` change in `make-app.sh`.
- **Windows.** Outgoing connections need no prompt. The endpoint settings use the existing bridge settings table. The key goes in Credential Manager (the first secret store on Windows, which web lookup's Brave and Kagi keys can reuse later).
- **Storage.** Endpoint settings are rows in the existing key-value settings table: name, base URL, model, timeout, Tailscale toggle, last test result. That means **no SQLite schema change**, so this stream doesn't need a turn in the shared schema queue.
- **Quick Panel.** Unchanged. The task card names the model that ran ("with Qwen 32B on nas.local") next to the existing status line. The "run on this Mac instead" button lives on the task card too.

## Eval runner

- `op-eval run --runtime openai --endpoint http://192.168.1.20:8080/v1 --model <name> --out FILE`, plus an optional `--api-key-env VAR`.
- The results file records the server's own version (`/props` `build_info` on llama-server, `/api/version` on Ollama) and the model name the server reports. The report labels the run "OpenAI-compatible (llama.cpp server b13024) / <model>", so the run can be compared next to the MLX and llama.cpp runs.
- Latency numbers include the network round trip. The report says so.
- The Windows eval workflow is untouched. The M6 eval runs are untouched.

## Testing

| Level | What | Where |
| --- | --- | --- |
| Unit | `PrivateAddress` (every range, edge addresses, IPv4-mapped IPv6, public addresses), policy table above, request body shape, schema order, reply parsing, schema mismatch, timeout, cancel, refused redirect, key never in logs | Linux, existing `swift test` |
| Adversarial | Planner with a fake endpoint returning hostile plans; same confirmations as a local model | Linux |
| Integration | Real `llama-server` in a container (`ghcr.io/ggml-org/llama.cpp:server`, pinned to b13024 by digest) with a small Apache-2.0 GGUF pinned by SHA-256 (SmolLM2-360M-Instruct, about 270 MB, cached). Runs the Test button logic and a handful of eval tasks. | A path-scoped Linux CI job: only PRs touching `OpNetwork`, the new provider or the job itself, plus main. A few minutes per run. |
| Hands-on (optional) | Gagan runs a bigger model on the NAS (llama-server in Container Manager) and points the Mac at it | Gagan's NAS, when convenient |

The test image and model are test-only assets. They are recorded in `third_party/components.json` as test fixtures (MIT and Apache 2.0) and are not shipped.

## Decisions (all approved as proposed, 2026-12-09)

1. **Plain HTTP on private addresses:** allow it, with a visible "Not encrypted" note (proposed). Almost every home setup (llama-server, Ollama and LM Studio all default to HTTP) would otherwise fail. The alternative is HTTPS only, which needs certificate setup on the NAS and certificate pinning in Sevo.
2. **Address scope:** private, loopback and link-local ranges, plus an opt-in Tailscale toggle (proposed). No "allow any address" override, so Sevo can never call a cloud AI service. The alternatives are no Tailscale toggle, or an advanced override, which would break rule 7.
3. **Consent:** one consent when the endpoint is added. It covers every task run with that endpoint and is withdrawn by removing the endpoint (proposed). The alternative is a disclosure on every task, which matches web lookup but means a prompt on nearly every task, since most prompts contain file text.
4. **Unreachable endpoint:** stop and offer a one-click retry on the local model (proposed). The alternative is falling back to the local model automatically, which hides the switch and changes quality without saying so.
5. **Rule 7 wording in AGENTS.md:** "Local inference only: the model runs on this device, or on a machine the user added on their private network (docs/design/network-model-provider.md). No call to any external AI service." (proposed)

## Work plan (3 PRs, all cloud-built)

| PR | What | Checked by |
| --- | --- | --- |
| 1 | `OpNetwork`: `.modelEndpoint` initiator, `PrivateAddress`, policy rules, per-request timeout, resolver check. New portable module `OpInferenceRemote` (`OpenAICompatibleProvider`, endpoint test). `op-eval --runtime openai`. AGENTS.md rule 7, `docs/network-boundary.md`. | Unit and adversarial tests on Linux; integration job with llama-server in a container; eval subset against SmolLM2 |
| 2 | Mac: Settings > Models "Network model" section (add, test, choose, remove, consent), Keychain key, `ModelHost` picks the provider, task card label and run-on-this-Mac retry, Local Network usage string | macOS CI build; Gagan's optional NAS check |
| 3 | Windows: bridge calls for endpoints, Credential Manager, WinUI Settings page, task card label | Windows CI build and bridge tests |

The new module sits in the root package and depends only on `OpInference` and `OpNetwork`. That way the Mac app, the Windows bridge and the eval tool all get it without pulling MLX or llama.cpp. Estimated owner time: about 3 hours (this review, two PR reviews, an optional NAS test).

## Not in this step

- Streaming tokens to the UI.
- TLS with self-signed certificate pinning.
- Several endpoints in use at once, or routing some steps to the local model and others to the network model.
- Discovery (Bonjour scan for servers). The user types the address.
- Apple Foundation Models (proposal 5), which needs the Mac.
