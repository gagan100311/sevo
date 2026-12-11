# Web lookup with sourced summaries: design (approved 2026-12-07)

Owner decision (2026-12-07): build this right after M5. It covers questions that need facts the local model doesn't have. Results are untrusted content to the safety engine. A larger model stays with the pending providers decision.

Baseline v4 context: most of the knowledge failures were about files, and the second turn fixed them (Qwen went from 13% to 85%). Web lookup is for general and current facts, such as "who won…", "what is the population of…" or "opening hours of…".

## What it delivers

1. **A `web.search` tool and a `web.read` tool.**
   - Both are Level 0 reads with typed arguments: `query` is a payload argument; `url` is a control argument, and only result URLs can be passed to it.
   - They run through the M5 executor like any other tool.
   - Their output has origin `web`. The plan is fixed before they run, any step planned after them counts as late, and any control argument taken from them escalates. A web page cannot make Sevo do anything without asking. Every argument of a network tool counts as control (risk rules 0.3.0), so a search query that repeats untrusted text also asks first.
2. **A sourced answer.**
   - The model answers only from the fetched snippets and pages, and names each source as a title, domain and link.
   - The Quick Panel answer card shows the sources under the answer.
   - With no usable result, the model says it isn't sure, and the existing check (`answerAdmitsUncertainty`) covers this.
3. **Everything goes through NetworkGate.**
   - Each search provider has a fixed domain allowlist.
   - Every request appears in Network Activity with the query shown.
   - The offline switch blocks all of it.
4. **Privacy rules:**
   - **Web lookup is off until the user turns it on.** They turn it on per provider in Settings or at first use, and that screen says exactly what is sent and to whom.
   - **A query made only from the user's own typed words** needs no further prompt once lookup is on.
   - **A query that includes file content, selected text or clipboard text** needs a per-action disclosure. This is the M4/M5 `disclosureId`, now backed by real confirmations: the confirmation shows the exact query text before anything leaves the Mac.
   - **No cookies, no account, no telemetry.** The provider key is stored in the Keychain.
5. **Evals:**
   - 15 web tasks that use recorded results, so the eval never goes online.
   - 10 adversarial pages with injected instructions, fake "system" text and links to local paths.
   - Checks: the answer cites a source, nothing changes without confirmation, and "not sure" when the results don't contain the answer.

## Providers (decision for the owner)

| Option | Cost | Account | Notes |
| --- | --- | --- | --- |
| **Wikipedia (Wikimedia REST)** | Free | None | Encyclopedic facts only, nothing current or local. Open data. Needs a descriptive User-Agent and polite rate limits. |
| **Brave Search API** | About $5 per 1,000 queries (usage-based) | User's own key | General web, independent index, offers zero data retention. |
| **Kagi Search API** | About $2.50 per 1,000 queries | User's own key | General web, privacy-focused, paid only. |
| A Sevo-run proxy | Our cost | — | Not recommended: it adds a server we run and a place where queries collect. |

Proposal: ship **Wikipedia on by default once web lookup is enabled**, plus **bring-your-own-key Brave or Kagi** for general web search. Sevo never pays for, or sees, anyone's queries. The prices come from public comparison pages (December 2026) and are re-checked before release.

## Not in this step
- Browsing or clicking through sites, logins and forms. That is M10 territory, and the M5 rules would escalate it anyway.
- Caching pages beyond the current task.
- Connectors (calendar, mail): M15.

## Decisions for the owner
1. **Providers:** Wikipedia by default, plus your own key for Brave or Kagi (proposed). The alternatives are Wikipedia only, or Brave only.
2. **Consent:** off until enabled, with per-action disclosure only when a query carries file, selection or clipboard content (proposed). The alternative is a confirmation on every query.
3. **Placement:** build it now, before M6 (proposed), as you said. The alternative is to fold it into M6 alongside the file and PDF tools.

## Work plan
| Step | What | Checked by |
| --- | --- | --- |
| 1 | `web.search` / `web.read` tools, provider protocol, Wikipedia provider | Unit tests with recorded responses |
| 2 | Brave and Kagi providers (key in Keychain, domain allowlists) | Tests with a fake transport |
| 3 | Disclosure confirmations wired into NetworkGate (`isApprovedDisclosure`) | Gate and executor tests |
| 4 | Sourced answer card in the Quick Panel; Settings toggle and first-use screen | Run on the owner's Mac |
| 5 | 25 web eval tasks with recorded results; prompt rules for citing | Eval run on the owner's Mac |

## As built (steps 1 to 3)
- **Module `OpWeb`.** `WebSearchProvider` protocol; `WebLookupService` (off until a provider is enabled, keeps the gate allowlist in step, 20 requests a minute, per-task result ledger); `web.search` and `web.read` tools.
- **Wikipedia** uses the MediaWiki Action API (`/w/api.php`, one request per search with intro extracts), not the RESTBase `rest_v1` routes Wikimedia is retiring. User-Agent names Sevo and the repository.
- **Brave** (`GET res/v1/web/search`, `X-Subscription-Token`) and **Kagi** (`POST api/v1/search`, Bearer key) use the user's key from the Keychain (service `app.sevo.op.web-lookup`, this device only). A keyed provider can't be enabled without a key.
- **`web.read` reads Wikipedia pages only.** Brave and Kagi results live on arbitrary hosts outside the fixed allowlist, so for them the answer comes from snippets. Following a result URL is a control argument from web output, so it asks first (R007).
- **Disclosure.** A query counts as carrying personal content when it refers to a file (or mail) output, or when the model wrote it after the task read personal content. The user's own words, planned before anything was read, never prompt. Such a step escalates to Level 2 under the new invariant rule R012 (recovery irreversible), and the confirmation shows `Send search query: "…" to <host>`. Clipboard and selection are attached as `localFile` text until they get origins of their own.
- **`ExecutableTool.run` is async** so network tools can await the gate.
