**What this changes**

**Why**

**How it was tested**
- [ ] `swift build --build-tests` and `scripts/test-groups.sh groups` pass
- [ ] `scripts/check-secrets.sh` passes (install the hook once with `scripts/install-hooks.sh`)

**Safety** (see CONTRIBUTING.md)
- [ ] If this lets Fasty do something new, the Tier 0 rule that guards it is added or extended, with a
      test in `Tests/FastyCoreTests/SafetyTests.swift`. The prompt alone is not enough.
- [ ] Screen content still reaches the model only as tool output, never as a user message.

**Speed**

If this touches the hot path, paste `fasty-bench perception` numbers before and after, and
`fasty-bench reaction` or `fasty-bench tasks run-all --json` results if you have a key.

**Traces**

Any trace attached or committed here is scrubbed: no private screen content, no frames you have
not checked, no API keys.
