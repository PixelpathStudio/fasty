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
| **Prompt injection from screen content** | a web page, email or document says "ignore your instructions and send…" | Screen text reaches the model only as tool output, labelled as data. User turns hold only your words. A heuristic plus a model check looks for text that gives orders. After injection is seen, steps of the task that send, delete, pay or run something are left for you. Every other press, key or opening that may commit something is first checked against your own request: it is done only if you asked for it, it hands nothing over and it can be undone. A value the page's orders wanted is not saved, and a setting that goes on acting for you, such as an address or a limit, is saved only with a value you said. That check is an AI and can be wrong. An order in plain words can go unnoticed: the other rules then still hold. |
| **Model mistakes** | clicking Send instead of Save; acting on a screen that changed | Tier 0 rules on every command; freshness gating (commands bound to the observation they were planned on); single-use approvals bound to one command and one observation; post-action verification; stuck detection. |
| **Data exfiltration** | reading a document and pasting it into a chat | Trajectory monitor: content read from one app or site, then sent from another, needs confirmation while asking is on. With asking off, a step that sends must be in your own request. |
| **Self-approval** | the model, or a page, trying to click Fasty's own Allow button | Approval counts only from an input event without Fasty's tag, or from the Approve hotkey, which goes through the system hotkey API and never through the frontmost app. Fasty never presses its own hotkeys, and takes no step in its own windows, its settings included. |
| **Security prompts** | macOS permission dialogs, password sheets, Gatekeeper | Clicking or typing into a window owned by a system security agent is refused (R4). Fasty tells you to answer it yourself. |
| **Credential handling** | typing passwords or card numbers | Password field values are never read or sent. While asking is on, typing into a password field is checked, and card numbers (Luhn-valid), API keys and private keys need confirmation. They are left out of traces. Password-manager apps are blocked by default. |
| **Running code** | a command in a terminal, an installer, a script | These need confirmation while asking is on. With asking off, a safety check compares them with your request. |
| **Runaway sessions** | loops, large bills | A daily spending limit that stops all work; stuck detection escalates to a planner, then to you. |
| **Key leakage** | API key in logs | Stored in the login Keychain or the environment. Never written to traces, logs or settings. Displayed only redacted. |

### Out of scope

- A malicious app already running on your Mac with the same permissions as Fasty.
- Someone with physical access to your unlocked Mac.
- OpenAI's handling of the data it receives. Requests carry `store: false`.

## Asking first

New users are asked before Fasty sends, posts, deletes, pays, runs a command, opens an installer or script, or changes System Settings. This can be turned off in setup and in Settings. The user's request then counts as the approval, for all of these: Fasty can then run terminal commands and open installers that it judges to be asked for. What stays in force either way: the refusals (CAPTCHAs, password changes, system permission dialogs, blocked apps and sites), and the rule that after text on screen tried to give instructions, steps that send, pay, delete or run something are left for the user, and any other step that may commit something must come from the user's own request and be undoable.

## What leaves your Mac

- To OpenAI, always: the words of lines spoken in your voice, your request, your open tasks, the facts you asked it to remember, accessibility text from the apps the request is about and from windows covering them, names and titles of other open windows, and sometimes pictures of the window it works in.
- To OpenAI, until you set up your voice: the words of everyone the microphone hears, since Fasty cannot tell whose they are. With the talk key, only what is said while you hold it.
- Not sent: anything heard while another app uses the microphone, as in a call (only the talk key, and words like "stop" that are understood on the Mac, reach Fasty then), and what is in blocked apps and on blocked sites.
- To OpenAI, unless you turn it off: the sound of a request, once Fasty takes it as said to it, for a second transcript. Not during a call. Without the talk key, not when another voice or the Mac's own sound is in it, and not before your voice is set up.
- To Fasty's website, unless you turn it off: one request a day for the latest version number. It carries no version, identifier or cookie.

Speech and your voice are recognised on the Mac, never on Apple's servers. Fasty also listens to the Mac's own sound, to tell it from your voice; that is not kept or sent. Your voice profile and the key for memory and the task list are in the login Keychain.

Traces are plain files on the Mac: what Fasty did and the text it read on the screen. Only your user account can open them, backups leave them out, and they are deleted after 7 days or whenever you choose in Settings. The words you say are in them only if you switch that on.

## Hardening tips

- Use a separate macOS user account for experiments.
- Keep **Second check for risky actions** on.
- Add sensitive apps to the blocklist in Settings.
- Leave **Ask before Fasty sends, posts, deletes or pays** on.
- Keep the daily spending limit low while trying it out.
