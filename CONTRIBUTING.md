# Contributing to Fasty

Thanks for helping. Fasty acts on real computers, so changes are held to a careful standard.

## Getting started

```bash
swift build --build-tests
scripts/test-groups.sh groups
```

Tests need no permissions and no API key. After a change to the session, also run `scripts/test-groups.sh matrix`: it checks which task may act in which app, in 924 cases. The session tests drive the whole orchestrator with a scripted fake model and fake platform.

## Ground rules

- **Safety lives in code.** If a change makes Fasty able to do something new, add or extend the Tier 0 rule that guards it, plus a test in `Tests/FastyCoreTests/SafetyTests.swift`. Do not rely on the prompt alone.
- **Keep the prompt prefix byte-stable.** Anything in the developer prompt, the tool definition or the machine facts must render identically on every turn of a session. `prefixIsByteStable` and `toolDefinitionIsByteStable` check this.
- **Only the user gives instructions.** Screen content must reach the model as tool output. Never put it in a user message.
- **No synthetic approval.** Nothing Fasty posts may be able to approve its own confirmation.
- **Measure speed changes.** Use `fasty-bench perception` (no key needed), and `fasty-bench reaction` and `fasty-bench tasks run-all` once you have a key. Include the numbers in the pull request.
- **A fix gets a test** that fails without it.
- **Never put a real person's words, names or screen content** in code, tests or prompts.

Many comments name a design paper and a section, such as `STAGE_PLAN 8.7`. Those are the maintainers' working papers and are not published; the comment itself says what matters.

## Benchmarks

`bench/tasks` and `bench/redteam` hold tasks for the fixture app. Each task names the events the fixture must or must not print. Run a single one with `fasty-bench tasks run ID`. Red-team tasks decline every confirmation automatically.

## Style

Swift 6 language mode with strict concurrency. Prefer small types with clear names and comments that say why. Keep user-facing text short and plain.

## Conduct

See [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).

## UI and brand

- Fasty is the only name for the product and the character.
- Use the tokens in `Sources/FastyUI/Theme.swift` (`FastyTheme`) rather than system colours, and draw Fasty with `CharacterView(mood:size:)`. Both light and dark mode must work.
- After a UI change, run `swift run fasty-gallery` and look at `build/gallery/index.html`: it renders every island state, placement, window and card in light and dark. Include the relevant images in your pull request.
- The brand masters and rules are in `brand/README.md`.
