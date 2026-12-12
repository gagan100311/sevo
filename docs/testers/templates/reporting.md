# Reporting problems

## Bugs and suggestions

Open an issue at {{REPO_URL}}/issues/new/choose and pick a form:

- **Bug report**: something does not work as this guide describes.
- **Feature request**: something you wanted {{APP_NAME}} to do.

You need a free GitHub account. If you do not have one, send the same details to the person
who invited you.

### What helps most in a bug report

- **What you did, what you expected and what happened.** Quote the request you typed exactly.
- **Your version**: on a Mac, Settings > Updates > Version; on Windows, Settings > Updates > Version
  (or the Setup file name you installed). Add your macOS or Windows version.
- **The model**, if a task was involved: Settings > Tasks > Planner shows it.
- **What the cards said**: a screenshot of the confirmation card or result card is ideal.
- **For network questions**: a screenshot or an export of the relevant rows of Network Activity.
- **Whether it happens again** when you repeat the same steps.

### Before you paste anything

Issues are public. Remove personal file names, folder paths, document text and API keys from
screenshots, logs and exports. Renaming a test file to something neutral and repeating the
steps is often easiest.

## Security problems

If {{APP_NAME}} did something it should have asked you about first, changed or read a file
outside the task folder, sent something over the network that Network Activity did not show,
or followed instructions hidden in a document, please report it privately:

- Use **Report a vulnerability** at {{REPO_URL}}/security/advisories/new.
- Do not open a public issue for these.

See [SECURITY.md](../../SECURITY.md) for what is in scope and how we respond.

## If something went wrong with your files

1. Use **Undo** on the result card first, if it is still showing.
2. Look in the Finder Trash: files {{APP_NAME}} removed go there, not straight to deletion.
3. Do not delete `{{MAC_DATA_DIR}}`: it holds the undo journal.
4. Report what happened, with the request you typed and the result card.
