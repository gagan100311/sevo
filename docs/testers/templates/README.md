# {{APP_NAME}} alpha: guide for testers

Thank you for testing {{APP_NAME}}. This guide covers installing, a first task, removing the
app, what is not finished yet, how your data is handled and how to report a problem.

{{APP_NAME}} is an early alpha. It runs a language model on your computer, plans small file
and document tasks, shows you what will change before anything risky runs, and lets you undo
most changes. Please use it on copies of files you can afford to lose.

## Pages

| Page | What it covers |
| --- | --- |
| [Mac](mac.md) | Requirements, install, first run and model download, the Quick Panel, the task folder, confirmations and Undo, uninstall |
| [Windows](windows.md) | Requirements, unzipping and running an unsigned build past SmartScreen, the included model, tasks, confirmation and Undo, Settings, updating, removing |
| [Privacy and network](privacy.md) | What stays on your computer, what uses the network, Network Activity and the Offline switch |
| [Known limitations](known-limitations.md) | What does not work yet in this alpha |
| [Reporting problems](reporting.md) | Bug reports, security reports, what to include |

## Quick start on a Mac

1. Open the DMG and drag {{APP_NAME}} to Applications, then open it from Applications.
2. In the welcome window, download the model ({{MODEL_NAME}}, {{MODEL_SIZE}}, once).
3. Make a test folder with copies of a few files, then choose it in Settings > Tasks > Task folder.
4. Press Option+Space, type a request such as "merge a.pdf and b.pdf into combined.pdf", and
   press Return.
5. Check the card that appears, then confirm or cancel. Use Undo on the result card to put
   things back.

## The short version on privacy

The model runs on your computer. {{APP_NAME}} sends no telemetry and calls no cloud AI service.
It uses the network only for things you start, such as the model download, web lookup (off
until you turn it on) and update checks, and it lists every request in Network Activity. The
Offline switch blocks all of them. Details: [Privacy and network](privacy.md).
