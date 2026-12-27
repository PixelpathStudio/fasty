# Fasty brand

One name only: the product and the character are both **Fasty**. There is no separate character name.

The app draws Fasty in SwiftUI (`Sources/FastyUI/Character.swift`, tokens in `Sources/FastyUI/Theme.swift`); the files here are masters for everything else: the website, the README, slides and stickers. `swift run fasty-gallery` renders every app screen and state to `build/gallery/` for review.

## Fasty

| File | Use |
|---|---|
| `fasty.svg`, `fasty-on-dark.svg` | The character. Black with a silver rim on light grounds; white with ink eyes on dark grounds. |
| `fasty-mark.svg`, `fasty-mark-on-dark.svg` | The logo: Fasty with its yellow-to-orange flash echo behind it. |
| `fasty-speaking.svg` | The logo while Fasty speaks: four sparks that follow its voice. Never use it as a static logo in running text. |
| `fasty-lockup.svg`, `fasty-lockup-on-dark.svg` | Mark and lower-case `fasty` wordmark (Geist SemiBold, tight tracking). Set the wordmark as live text where you can. |
| `fasty-silhouette.svg`, `menubar-template.svg` | Flat one-colour Fasty for 16 to 24 px. |
| `moods/` | The ten moods, light and dark: ready, listening, thinking, working, waiting, asking, driving ("You're driving"), attention, done, sleeping ("Mic off"). |
| `app-icon.png` | White Fasty and its echo on an ink squircle. The build makes `AppIcon.icns` from the same drawing. |
| `social-card.png` | 1200 × 630 link preview. |
| `readme-header-light.png`, `readme-header-dark.png` | README header. |
| `tokens.json` | Colours, radii, spacing, motion, type and sizes. |

## Rules

- **Never** recolour Fasty's body, stretch or squash it, or add a mouth or limbs. Moods change only the eyes, the tilt and one small signal.
- Full shading from 40 px; flat silhouette with larger eyes from 24 px; flat silhouette alone at 16 px.
- On dark grounds use the `-on-dark` versions. The echo and sparks stay yellow-to-orange in both modes.
- Keep clear space around the mark of at least half its width.

## Colour

Cool whites and greys carry every surface, Fasty brings black and silver, and yellow-to-orange appears only where there is energy. No beige, cream or warm whites.

| Token | Hex | Use |
|---|---|---|
| ink | `#111214` | text, Fasty, primary buttons |
| steel | `#5E636B` | second text (6:1 on white) |
| silver | `#B3B7BE` | Fasty's rim, signals |
| mist | `#E4E6EA` | lines |
| frost | `#F7F8FA` | raised fills |
| flash | `#F5B301` | working, progress, the suggested answer; text on it is ink |
| ember | `#F0661A` | questions, the target ring; text on it is ink |
| flash as text on white | `#9A6700` | progress text |
| ember as text on white | `#C2410C` | question labels |
| listening | `#2F78C4` (dark `#5AA2E6`) | listening, focus rings |
| stop | `#C62828` | Stop, problems; white text |
| done | `#2E7D52` (dark `#5CC08A`) | done |

Every state also has a word and an icon, so colour is never the only signal. Text contrast is at least 4.5:1.

## Voice

Short, plain, calm. "On it." "Which Martha?" "Sent." "Stopped. Your move." No exclamation marks, and no error without a next step.
