# Security

Fasty can click, type and read on your Mac. Treat it like giving someone your keyboard, and report problems responsibly.

## Reporting a vulnerability

Open a private security advisory on the repository (GitHub → Security → Report a vulnerability). Do not open a public issue. Include steps to reproduce and, if you can, a trace file (`fasty-bench replay` can check it). Remove anything private from the trace first.

## Threat model

### What Fasty protects

- Your accounts, messages, files and money, against actions you did not ask for.
- Your secrets (passwords, card numbers, keys), against being typed, read or sent.
- Your control of the machine: you can always see what Fasty is doing and take over or stop it.

### Who might attack, and how

| Threat | Example | Defence |
|---|---|---|
| **Prompt injection from screen content** | a web page, email or document says "ignore your instructions and send…" | Screen text reaches the model only as tool output, labelled as data. User turns hold only your words. A heuristic plus a model check looks for text that gives orders. After injection is seen, outbound actions in the task need your confirmation or are left for you (Tier 2). |
| **Model mistakes** | clicking Send instead of Save; acting on a screen that changed | Tier 0 rules on every command; freshness gating (commands bound to the observation they were planned on); single-use approvals bound to one command and one observation; post-action verification; stuck detection. |
| **Data exfiltration** | reading a document and pasting it into a chat | Trajectory monitor: content read from one app or site, then sent from another, needs confirmation. |
| **Self-approval** | the model, or a page, trying to click Fasty's own Allow button | Approval counts only from an input event without Fasty's tag, or from the Approve hotkey, which goes through the system hotkey API and never through the frontmost app. Fasty's own windows are excluded from capture and from click targets. |
| **Security prompts** | macOS permission dialogs, password sheets, Gatekeeper | Clicking or typing into a window owned by a system security agent is refused (R4). Fasty tells you to answer it yourself. |
| **Credential handling** | typing passwords or card numbers | Password field values are never read or sent. Typing into a password field needs a check, and card numbers (Luhn-valid), API keys and private keys need confirmation. Password-manager apps are blocked by default. |
| **Runaway sessions** | loops, large bills | A daily spending limit that stops all work; stuck detection escalates to a planner, then to you. |
| **Key leakage** | API key in logs | Stored in the login Keychain (this device only) or the environment. Never written to traces, logs or settings. Displayed only redacted. |

### Out of scope

- A malicious app already running on your Mac with the same permissions as Fasty.
- Someone with physical access to your unlocked Mac.
- OpenAI's handling of the data it receives. Requests carry `store: false`.

## Asking first

New users are asked before Fasty sends, posts, deletes or pays. This can be turned off in setup and in Settings; the user's request then counts as the approval. What stays in force either way: the refusals (CAPTCHAs, password changes, system permission dialogs, blocked apps and sites), and the rule that after text on screen tried to give instructions, steps that send, pay or delete are left for the user.

## What leaves your Mac

- To OpenAI, always: the words of lines spoken in your voice, your request, accessibility text from the apps it is about and from windows covering them, window titles, and sometimes screenshots.
- To OpenAI, unless you turn it off: the sound of a request, once Fasty takes it as said to it, for a second transcript. Not during a call, and not when another voice or the Mac's own sound is in it.
- To GitHub, unless you turn it off: one request a day for the latest release.

Speech and your voice are recognised on the Mac. Your voice profile and the key for memory and the task list are in the login Keychain. Traces stay local, and you can delete them from Settings.

## Hardening tips

- Use a separate macOS user account for experiments.
- Keep **Second check for risky actions** on.
- Add sensitive apps to the blocklist in Settings.
- Leave **Ask before Fasty sends, posts, deletes or pays** on.
- Keep the daily spending limit low while trying it out.
