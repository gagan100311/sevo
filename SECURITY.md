# Security policy

Sevo acts on your files and, when you allow it, the network, so we take reports
seriously.

## Reporting a vulnerability

Please **do not** report security problems in public issues, discussions or pull requests.

Report privately through GitHub: open the **Security** tab of this repository and choose
**Report a vulnerability**. Include what you found, the steps or input that trigger it, the
platform and commit or version, and what an attacker could do with it.

We aim to acknowledge a report within 7 days and to agree a disclosure date with you once
the problem is understood. Sevo is maintained by one person, so fixes may take longer than
at a larger project; we will keep you informed.

## In scope

- Bypassing the safety engine: any path that runs a Level 2 or higher action without the
  required on-screen confirmation, or lowers a step's derived risk.
- Prompt injection: content from files, web pages, the clipboard or tool output that leads
  to an unconfirmed change, or to data leaving the machine without disclosure.
- Tampering with the change journal or Action Receipts, or a restore that touches files
  outside what the receipt recorded.
- Network traffic outside `OpNetwork` and its documented updater exception.
- Path traversal or escaping a granted folder scope.
- Secrets (API keys, file contents) written to logs, receipts or the eval output.
- Problems in the signed Mac release or its update feed.

## Out of scope

- Behaviour that needs an attacker who already controls your user account.
- The model giving a wrong or unhelpful answer, when no unconfirmed action follows.
- Vulnerabilities in third-party components with no Sevo-specific impact; please report
  those upstream (they are listed in `THIRD_PARTY_NOTICES.md`).

## Supported versions

There is no release yet. Until the first alpha, only the `main` branch is supported.
