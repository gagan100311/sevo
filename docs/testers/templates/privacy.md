# Privacy and network

## What stays on your computer

- **Your requests, task history and settings**, in a local database
  (Mac: `{{MAC_DATA_DIR}}/{{STORE_FILE}}`, Windows:
  `{{WIN_DATA_DIR}}\{{STORE_FILE}}`).
- **Your files.** The model runs on your computer and reads files there. {{APP_NAME}} does not
  upload them.
- **The model.** Downloaded once, then loaded from disk. It makes no network connections.
- **Action receipts and the undo journal**: a record of each change and what is needed to undo
  it, on the Mac in the same Application Support folder.
- **The Network Activity log**, kept for 30 days, on your computer only.

{{APP_NAME}} sends no telemetry, no analytics and no crash reports, and calls no cloud AI
service. Settings > Privacy shows "Telemetry: None". If you want us to see a problem, you send
it to us yourself (see [Reporting problems](reporting.md)).

## When the Mac app uses the network

It makes no requests until you start something that needs one. Only these can use the network:

| What | Goes to | When |
| --- | --- | --- |
| Model download | `huggingface.co` and its file servers (`*.hf.co`) | When you choose Download. Each file is checked against a fingerprint stored in the app |
| Web lookup | Wikipedia, or Brave Search or Kagi with your own API key | Only after you turn a provider on in Settings > Web lookup, and only for questions you type |
| Update checks | `github.com` and `githubusercontent.com` | Release builds, at most daily if you allow it, or when you choose Check for Updates |
| Network model | A model server you added in Settings > Network model, on your own network only | When you press Test, and for tasks once you turn on Use for tasks |

Some more rules hold for every request:

- Only HTTPS, and only to the hosts listed for that feature. Anything else is refused.
- File contents, clipboard text or other personal content can only be sent after a card shows
  you the exact text and where it would go, and you confirm.
- Web lookup sends only the question you typed. API keys are sent to the provider only and
  never written to the log.
- A network model is the one exception to HTTPS: a model server on your own network (an
  address such as 192.168.x.x or 10.x.x.x) may use plain HTTP, and Settings marks it "Not
  encrypted". Sevo refuses any address outside your own network, so it can't reach a cloud AI
  service. When you add the server you agree that tasks run with it send their text, including
  the contents of files Sevo reads for them, to that server. Remove it in Settings to stop.

## Network Activity

Choose **Network Activity** from the menu to see every request: time, outcome, which part of
the app made it, why, the host, the path (with query values hidden), and the bytes received.
Blocked requests are listed too. You can filter the list and **Export…** it.

The log is a record of the app's own network activity. It is not proof that no data can leave
your Mac, and an independent check is planned for version 1.0. The full technical description
is in [network-boundary.md](../network-boundary.md).

## The Offline switch

Turn on **Offline** in the menu or in Settings > Network to block every request: model
downloads, web lookup and update checks. Blocked attempts are still listed in Network Activity.
Tasks, calculations and everything that runs on your computer keep working. Offline starts
off, and stays as you set it after a restart.

## Windows

The Windows edition follows the same rules: model downloads you start and update checks you allow
are its only requests, Offline blocks them, and Network Activity lists them. Web lookup is not on
Windows yet. See [Windows: data and network](windows.md#data-and-network-on-windows).
