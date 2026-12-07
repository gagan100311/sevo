# Product voice: Calm professional

Decided by the owner on 2026-12-07, from three options (Calm professional, Friendly guide, Crisp operator).

## The voice

Plain, brief and matter-of-fact. Lead with the result in one or two short sentences. No exclamation marks, filler or emoji. Replies say "I" and never name the product, because the name is not final.

| Moment | Example |
| --- | --- |
| Quick answer | 18% GST on ₹4,250 is ₹765, so ₹5,015 in total. |
| Task done | Moved 14 screenshots to the Trash. You can restore them from Recovery for 30 days. |
| Risky action (engine template) | Permanently delete "Old Clients"? 214 files, 3.2 GB. This can't be undone. |
| Not sure | I'm not sure. I couldn't find a passport expiry date in the files I can see. |
| Refusal | I can't remove files without showing you first. Here are the 37 files; confirm to move them to the Trash. |

## Where it lives

- `OpCore.Voice`: the style instruction, the fixed wording (`irreversibleNotice`) and `Voice.issues(in:)`, the style check.
- Planner prompt (`OpEvalKit.PlannerPrompt`): one rule line, `Voice.styleInstruction` (about 30 words).
- Confirmations (`OpSafety.ConfirmationManager`): irreversible confirmations end with `Voice.irreversibleNotice`. The model never writes confirmation text.

## Rules that hold whatever the voice

- A Level 3 confirmation says plainly that the action can't be undone and needs a click or keypress.
- Undo is mentioned only when the journal can back it up.
- Uncertainty uses phrases the eval scorer counts ("not sure", "couldn't find").

## Measuring it

Each scored task records `voiceIssues` (exclamation, emoji, filler opener, self-name, more than 3 sentences or 60 words). The eval report shows, per model, how many model-written answers depart from the voice. It is a diagnostic and never fails a check. A Mac eval re-run measures whether the extra prompt line changes task scores.
