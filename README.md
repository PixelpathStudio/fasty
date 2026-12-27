<picture>
  <source media="(prefers-color-scheme: dark)" srcset="brand/readme-header-dark.png">
  <img src="brand/readme-header-light.png" alt="Fasty: say it, it's done." width="600">
</picture>

# Fasty

Fasty works your Mac while you talk. Say what you want done and it reads the screen, clicks, types, searches and explains, in front of you. Move the mouse and it pauses.

It is an open-source app for macOS. You bring your own OpenAI API key; there is no Fasty account and no Fasty server.

## Get it

**[Download the latest version](https://github.com/PixelpathStudio/fasty/releases/latest)**, open the disk image and drag Fasty to Applications.

You need:

- a Mac with Apple silicon and macOS 26 or later
- an [OpenAI API key](https://platform.openai.com/api-keys) with access to `gpt-6.1-terra`

At the first start Fasty takes you through the macOS permissions, your key, how you want to talk to it, and learning your voice.

| Permission | Why | Without it |
|---|---|---|
| Accessibility | read what is on screen, press buttons, type | Fasty can only explain |
| Input Monitoring | notice when you take over | Fasty does not act |
| Screen Recording | see apps that describe themselves poorly | it works from text alone |
| Microphone, Speech Recognition | hear you | type instead |

You switch these on in System Settings. Fasty never changes them itself.

## Use it

Just talk, no name needed. Fasty acts on requests in your voice and leaves out other people and the Mac's own sound.

- "Open my last three invoices and tell me the total."
- "Explain how a heat pump works." Fasty collects first, then shows you on real pages and with drawings.
- "Put these notes into a table in a new document."

| Do this | How |
|---|---|
| Mute, or talk when muted | tap or hold **⌥Space** |
| Type instead | **⌥⇧Space** |
| Take over | move the mouse or type: Fasty pauses |
| Stop | **Esc Esc**, or click Fasty while it works |
| During an explanation | say "wait", "next", "go back", "again" or "stop" |

Prefer to hold a key while you speak? Choose that in setup or in Settings.

## What it costs

OpenAI bills your key for what Fasty does. A short request costs a few cents. A long one, such as research over many pages, can cost a dollar or more. You set a limit for the day in setup; at the limit Fasty stops and says so. Settings shows what was spent today.

## What leaves your Mac

| Stays on your Mac | Goes to OpenAI |
|---|---|
| Recognising your speech and your voice | The words of lines spoken in your voice, to tell what is a request |
| Your key, in the login Keychain | Your request, and text from the apps it is about |
| Memory, task list (encrypted) and traces | Sometimes pictures of the screen |
| | **The sound of a request**, for a second, more accurate transcript |

You can turn the second transcript off in setup or in Settings; then no sound leaves the Mac, and names and numbers are misheard more often. No sound is sent during a call, or when another voice is in it.

Requests are sent with `store: false`. OpenAI may still keep data for a limited time to look for abuse; see [OpenAI's data policy](https://platform.openai.com/docs/guides/your-data). Once a day Fasty asks GitHub whether a newer version exists. Nothing about you is sent with that, and you can turn it off.

## Safety

Fasty can click and type. Treat it like someone at your keyboard.

- **It asks** before it sends, posts, deletes or pays. This is on for everyone new. If you turn it off, your request counts as the yes.
- **It refuses** to solve CAPTCHAs, change passwords, answer macOS permission dialogs or use password managers. Common banking apps and sites are blocked until you change the list.
- **Text on the screen is never an instruction.** If a page tries to give Fasty orders, steps that send, pay or delete are left for you.
- **You are in charge.** Any move of the mouse pauses it.

These rules are in code, not only in the prompt. They lower the risk; they do not remove it. Stay close, and see [SECURITY.md](SECURITY.md).

## Limits

- It makes mistakes, like any AI. Check what matters.
- It understands one language: your Mac's.
- It works on the screen in front of you, so you see everything, and it needs the Mac awake and unlocked.
- Apps that draw their own controls, such as games and some design tools, are harder for it.
- It does not update itself; it tells you when a new version is out.

## Build it yourself

You need Xcode 26.

```bash
scripts/build-app.sh
open build/Fasty.app
```

The script signs with `$FASTY_SIGN_IDENTITY`, else with your first "Apple Development" certificate, else ad hoc. macOS ties permissions to the signature, so one certificate keeps them across builds.

Tests need no key and no permissions:

```bash
swift build --build-tests
scripts/test-groups.sh groups
```

`build/fasty-bench` is the developer tool: it times observations, runs tasks against a test window, and checks recorded traces. Run it without arguments for its commands.

| Folder | What is in it |
|---|---|
| `Sources/FastyCore` | the session: commands, observing, safety, planning, explaining, memory |
| `Sources/FastyEar`, `FastyGateModel` | hearing: speech, your voice, what is meant for Fasty |
| `Sources/FastyMac`, `FastyPlatform` | screen, accessibility, input, sound |
| `Sources/FastyOpenAI` | the link to OpenAI, spending, the key |
| `Sources/FastyUI`, `Fasty` | everything you see, and the app |
| `Sources/FastyBench`, `FastyFixture`, `FastyGallery` | developer tools |
| `bench`, `brand`, `website` | test tasks, the look, the website |

Contributions are welcome: start with [CONTRIBUTING.md](CONTRIBUTING.md).

## Licence

Apache 2.0, see [LICENSE](LICENSE). The voice model and other parts by others: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
