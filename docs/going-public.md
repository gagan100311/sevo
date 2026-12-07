# Going public: audit and checklist (7 December 2026)

The repository must be public before the first Mac alpha: Sparkle reads the appcast and
DMGs from GitHub Releases, and a private repository's release assets need a login.
This file records what was checked, what was found, and what the owner does to flip it.

## What was checked

All 115 commits on all 25 branches (every blob ever committed, not just `main`), commit
messages and authors, the 22 pull requests with their bodies and comments, the workflows,
and the current repository settings.

| Check | Result |
| --- | --- |
| Secrets: cloud keys, GitHub tokens, private keys, certificates, API keys, passwords | **None found** in any commit. The only matches are a random keychain password made at run time in `release-mac.yml` and a print statement in vendored qpdf. |
| Release secrets | None committed. `Apps/OpMac/Packaging/release.env` holds only public values; the signing and notary keys live in GitHub secrets (none set yet). The Sparkle public key is empty. |
| Personal email addresses | None. Every commit uses the GitHub `noreply` address. Emails in `THIRD_PARTY_NOTICES.md` are upstream authors' copyright lines and must stay. |
| Absolute paths from the owner's machine | None. The `/Users/...` strings are test fixtures (`/Users/g/Work`), injection test inputs (`/Users/me/.ssh/id_rsa`) or paths the model invented in eval results (`/Users/username/...`). One doc named the owner's local folder; this PR changes it to a neutral example. |
| Machine and network details | None (no host names, IP addresses or NAS details). `docs/feasibility/app-store-sandbox.md` names "the owner's MacBook Pro, macOS 27.2.1", which is harmless. |
| Large files | Largest blobs: vendored `sqlite3.c` (9.6 MB) and three eval result JSONs (1.6 to 2.1 MB). Fine for GitHub; no LFS needed. |
| Workflows | Safe for a public repo: `contents: read` by default, release signing never runs on pull requests, and GitHub does not pass secrets to workflows from forks. |

## Things that will become visible (owner's call, nothing changed)

1. **The old palette brand name.** "LTM" appears in history only: 3 files in older commits
   (`QuickPanelTheme.swift`, `Apps/OpWin/README.md`, `Theme.xaml`), the messages of commit
   `94090b4` / `34f67c7` and PR 1, the PR 1 and PR 5 bodies, and the branch
   `claude/quick-panel-ltm-style`. `main` is clean. The owner chose to leave history as is.
   Deleting that branch removes it from the branch list; the merged PR and commits remain.
2. **Full name in 11 commits.** Eleven early commits (M3, 6 December) carry the author name
   "Gagan Malhotra" (with the `noreply` email); later ones use `gagan100311`. Only a
   history rewrite would change this.
3. **The owner's first name in docs and comments.** Decisions are recorded as "(Gagan,
   2026-12-07)" in `docs/release/mac-alpha.md`, `docs/network-boundary.md`,
   `docs/licensing-review.md`, `Apps/OpMac/Package.swift`, `UpdateController.swift` and
   `release.env`. Normal for an open-source project; can be changed to "the maintainer".
4. **Session links.** 121 commit messages and most PR bodies link to claude.ai sessions or
   the project thread. They only open for the owner, so nothing leaks, but readers will
   see them.
5. **Eval results.** `evals/results/*.json` hold full model outputs for synthetic tasks.
   No personal data: the files and folders in them are fixtures.
6. **Planning references.** Code comments cite "PRD" section numbers; the PRD itself is not
   in the repository.

A history rewrite (to drop items 1, 2 or 4) is possible with `git filter-repo`, but it
changes every commit id, breaks links from the merged PRs, and needs every open branch and
clone to be redone. Not recommended unless one of these is a real problem.

## Added in this PR

`README.md` (rewritten), `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md`
(Contributor Covenant 2.1), issue forms (bug, feature, security link), a pull request
template, and `.github/dependabot.yml` (Actions weekly; Swift and NuGet monthly).

## Owner checklist to make it public

Before the switch:

- [ ] Put a contact email on your GitHub profile, or give one for `CODE_OF_CONDUCT.md`
      (it points to your profile).
- [ ] Merge or close open work on `main` you would not want half-finished in public.
- [ ] Delete old branches on the Branches page: every other branch is a merged pull request or already
      in `main` (cloud sessions cannot delete them). Turn on **Automatically delete head
      branches** in Settings, General.
- [ ] Decide on the history items above (default: leave them).

Flip it: Settings, General, Danger Zone, **Change visibility**, Public.

Right after (status 7 December 2026; the repository went public that day):

- [x] Settings, Code security: **Private vulnerability reporting**, **Dependabot alerts** and
      **security updates**, **Secret scanning** and **Push protection**, and **CodeQL default
      setup** are on.
- [x] Settings, Rules, Rulesets: ruleset `main` (active, default branch): blocks force pushes
      and deletion, requires the `lint-and-contracts`, `linux` and `macos` checks from the `CI`
      workflow. Repository admins bypass it, so the owner can still merge alone. It does not
      require a pull request. The Windows shell check (`opwin`) can be added once every pull
      request runs it (it skips docs-only changes as a passing check).
- [ ] Settings, Actions, General: **Require approval for all outside collaborators** on
      fork pull request workflows, and keep the default workflow token read-only (not
      checkable from cloud sessions).
- [ ] Settings, General: turn on **Automatically delete head branches**; keep only **squash
      merging** if you like the current history style; turn on **Discussions** if you want
      questions out of Issues.
- [ ] Add a description, website and topics (`macos`, `swift`, `local-first`, `ai-agent`,
      `llm`) on the repository page.
- [ ] Before the first signed release: the 7 release secrets are added; the Sparkle public key
      goes into `Apps/OpMac/Packaging/release.env` with PR 37 (see `docs/release/mac-alpha.md`).

Done after going public: the third-party actions (`compnerd/gha-setup-swift` in the three
Windows workflows, `signpath/github-action-submit-signing-request` in the release workflow) are
pinned to commit SHAs with the tag or branch in a comment. Dependabot's weekly Actions update
proposes new SHAs. GitHub's own `actions/*` stay on major tags.
