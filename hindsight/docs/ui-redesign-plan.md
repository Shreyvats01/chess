# Hindsight UI/UX rebuild plan

Goal: a premium, calm, minimal game reviewer. A player should finish a review knowing three things — how well they played, where the game turned, and what to do differently — without ever facing a wall of numbers.

## 1. Why the current UI feels generic

Looking at the current build screen by screen:

- **Default-looking colour.** A purple accent and a cool-grey Material dark theme are the look of a starter template. The accent is used for buttons, the logo, banners and selection alike, so it means nothing.
- **Everything in a card.** Header, coach, graph, accuracy, table, rating, phases and opening are each a rounded card of equal weight. With no hierarchy, the eye has nowhere to land.
- **Everything at once.** The summary shows about 60 numbers before the user does anything: ten classification rows for both players, intervals, phase icons, ECO codes and book depths.
- **System typography.** Default font, default weights and no numeral treatment. Big numbers like accuracy don't feel designed.
- **Text-heavy coach.** The review screen's coach panel is a paragraph plus an engine line plus evals. It competes with the board instead of supporting it.
- **Generic icons and controls.** Material icons, default segmented buttons and default list tiles.

## 2. What we take from Chess.com's Game Review, and what we change

Chess.com's flow is the reference the spec asks for. Its redesign keeps the coach "always at the top of the screen, guiding you through the key moments of the game". Key Moves and Retry are the centre of the experience, and classification icons and arrows can be toggled.

**Kept:**

| Pattern | Why it works |
| --- | --- |
| Report first, then move-by-move | A verdict before the details |
| Coach pinned above the board, one short headline per move | The board stays the hero; the coach is a caption |
| Classification badge on the destination square, with a pop | Instant, glanceable feedback |
| Eval bar beside the board; eval graph in the report | The game's shape at a glance |
| Best / Retry / Next as the action row | Learning by doing, not reading |
| Key moves as the default path | Users skip the 40 forgettable moves |
| Warm, dark, low-contrast surfaces | Long sessions without glare |

**Changed:**

- **Less on screen by default.**
  - The report shows highlights only; the full classification table moves into a sheet.
  - Engine lines appear only on request.
  - Intervals, book depth and ECO codes sit one tap away.
- **Key moves are reachable directly.** A Chess.com critique describes "scrolling slowly through a horizontal list of moves" and "guessing which move was critical". Our report lists key moves as tappable rows, and the review screen has Previous/Next key move controls.
- **Our own identity.**
  - Ivory on warm graphite, with no brand hue competing with the classification colours.
  - Our own typeface, icon set, board themes, piece sets and logo.
  - No Chess.com names, colours, coach characters or icons.

## 3. Principles

1. **One focal point per screen.** Report: your accuracy. Review: the board. Home: your last game.
2. **Colour means classification.** Chroma appears only where it carries meaning: badges, graph dots, eval bar. Everything else is neutral, and primary actions are ivory.
3. **Disclose on demand.** Default views answer "how did I do / what happened". "Why" and "show me the line" are a tap away, in sheets.
4. **Numbers are typography.** Tabular figures, tight tracking, and weight reserved for the numbers that matter.
5. **Motion explains.** Animate only to show cause and effect: a piece moves, a badge pops, the eval bar shifts, accuracy counts up once.
6. **Short copy.** Headlines of six words or fewer, and at most two sentences of body text.

## 4. Design system

### Colour (original palette, warm graphite)

| Token | Value | Use |
| --- | --- | --- |
| `bg` | `#121110` | App background |
| `surface` | `#1A1917` | Grouped areas, list backgrounds |
| `raised` | `#23221F` | Sheets, inputs, pressed rows |
| `overlay` | `#2E2C29` | Selected chip, hover |
| `hairline` | `#FFFFFF` at 8% | Dividers, outlines |
| `text` | `#F4F1EA` | Primary text (ivory) |
| `textSecondary` | `#ABA59C` | Secondary text |
| `textTertiary` | `#77716A` | Hints, disabled |
| `primary` | `#F4F1EA` on `#121110` text | Primary buttons |
| `win` / `loss` / `draw` | `#6DBE45` / `#D93838` / `#9AA0A6` | Result marks only |

- Classification colours stay as specified (Best `#6DBE45` … Forced `#9AA0A6`).
- The eval bar uses ivory for White and `#3A3835` for Black.
- Contrast: `text` and `textSecondary` exceed 7:1 on `bg`. `textTertiary` is used only for non-essential hints.

### Typography

Geist (SIL Open Font License), bundled so it works offline. All numerals are tabular.

| Style | Size / line | Weight | Tracking | Use |
| --- | --- | --- | --- | --- |
| Display | 48 / 52 | 600 | −1.5 | Accuracy on the report |
| Title 1 | 28 / 34 | 600 | −0.6 | Screen titles (large) |
| Title 2 | 21 / 28 | 600 | −0.3 | Coach headline, section heads |
| Headline | 17 / 24 | 600 | −0.1 | Row titles, buttons |
| Body | 15 / 22 | 400 | 0 | Coach body, descriptions |
| Callout | 14 / 20 | 500 | 0 | Secondary row text |
| Caption | 12 / 16 | 500 | +0.1 | Meta (dates, ratings) |
| Overline | 11 / 14 | 600 | +0.8, upper case | Section labels only |

### Spacing, shape, elevation

- **Spacing:** a 4-pt grid (4, 8, 12, 16, 20, 24, 32, 48). Screen margins are 20 on phones and 32 on tablets.
- **Radius:** 12 for buttons and inputs, 20 for sheets (top corners), 8 for chips, 6 for the board.
- **Elevation:** no shadows. Depth comes from surface tone and hairlines.
- **Tap targets:** at least 44 × 44.

### Iconography

Phosphor icons (MIT licence) in the Regular weight, at 20–24 px, in `textSecondary` unless active. The classification glyphs are our own: a filled circle in the class colour with a white symbol (!!, !, ★, ✓, ✓, book, ?!, ?, ✕, ??).

### Motion

| What | Duration | Curve |
| --- | --- | --- |
| Piece slide | 160 ms | easeOutCubic |
| Badge pop | 150 ms | easeOutBack (scale 0.4 → 1) |
| Eval bar | 220 ms | easeOutCubic |
| Coach text change | 180 ms | fade + 6 px rise |
| Report numbers | 700 ms count-up, once | easeOutExpo |
| Sheets | 260 ms | emphasized decelerate |
| Page transitions | 300 ms | fade-through (shared axis on phones) |

Reduced motion (system setting) turns all of these into instant changes.

### Haptics and sound

- A selection click when stepping through moves.
- A light impact when a Mistake, Miss or Blunder badge lands, and a medium impact for Brilliant.
- Sounds: move, capture, correct and wrong. They can be switched off in Settings.

### Voice

The coach speaks in the second person, with no exclamation marks except for Brilliant. For example:

- "Qe7 lets White in." (headline)
- "Your queen leaves the d-file, and Bg5 wins the exchange." (body)

## 5. Navigation

```
Home ──(+ New review)──► Import sheet ─► Paste / Files / Chess.com / Lichess
  │                                        │
  └─(recent game)──► Report ◄── Analyzing ◄┘
                       │
                       └─(Start review / key move / graph tap)──► Review
                                                         │
                                                         └─(drag a piece)──► Explore
Settings: from Home (gear) and from Review (sliders icon)
```

## 6. Screens

### Home

- **Top bar:** the small Hindsight wordmark on the left and a settings icon on the right. No large title.
- **Hero: your latest review**, a single card.
  - A mini board of the final position.
  - "You vs Magnus · Lost".
  - Your accuracy, large.
  - "Continue review".
- **Recent reviews:** quiet rows with a 40-px mini board, the opponent, a result dot, your accuracy and a relative date ("2d"). Swipe left to delete.
- **Primary action:** an ivory "New review" button pinned at the bottom.
- **Empty state:** a centred board silhouette, the line "Review your games. Learn from every move.", and the same button.

### New review (bottom sheet)

Four large rows with icons:

1. Paste PGN
2. Open a file
3. From Chess.com
4. From Lichess

Splitting the username fetch by site removes the site toggle from the next screen.

### Paste PGN

- A full-height editor, with a "Paste from clipboard" button in the centre while empty.
- Validation runs live, with an inline error under the editor: "Illegal move 5.Bxe8 · line 5".
- An ivory "Review" button.

### Fetch by username

- A large text field, prefilled with the last username used, and a "Find games" button.
- **Results:** a list of game rows.
  - A result bar on the left edge (green/red/grey).
  - The opponent name and rating.
  - The time-control icon and the date.
  - The user's side shown as a small white or black square.
- Tapping a row starts the review. There's no picker step for a single game.

### Analyzing

- Calm and centred: a mini board replaying the game at the top, a thin progress line, and "Reviewing your game · move 24 of 61".
- The report opens automatically once the quick pass finishes. The full pass continues in the background, shown as a thin line under the report's top bar.

### Report (summary), redesigned for hierarchy

Top to bottom:

1. **Top bar:** back, a flip icon (switches the "you" side), and an overflow menu (re-run, PGN, debug).
2. **Players:** two compact rows ("● Deep Blue 2700" and "○ Kasparov 2795") with the result between them in Title 2.
3. **Accuracy hero:**
   - Two numbers side by side, Display style, counting up once.
   - Each sits on a white or black side swatch, and the reviewed side is emphasised.
   - Under each, its Game Rating in Caption: "Played like 2750". Tapping it shows the 80% range.
4. **Coach line:** the avatar mark and one sentence (the overview headline). "Read more" expands to the full overview.
5. **The game:** the eval graph, 120 px tall, borderless, with classification dots. Tapping it opens Review at that move.
6. **Highlights:**
   - A horizontal row of chips for the reviewed side, nonzero counts only: Brilliant, Great, Best, Mistake, Miss, Blunder.
   - "All moves" opens a sheet with the full two-column table.
7. **Key moves:** 3–5 rows, each with a badge, "14…Qe7", a short phrase ("Lost the exchange") and the eval swing. Tapping one opens Review there.
8. **Phases:** one row of three cells (Opening, Middlegame, Endgame), each with an icon. Tapping a cell shows that phase's accuracy and summary in a sheet.
9. **Opening:** a single row with the name. Tapping it shows the report (ECO code, book depth, who left book, eval at the end of theory).
10. **Pinned bottom:** an ivory "Start review" button, and "Key moves only" as a secondary text button.

The numbers visible by default drop from about 60 to about 12.

### Review (move by move), board first

Portrait, top to bottom:

1. **Top bar:** back, "Move 14", a key-move stepper (◀ ★ ▶), and a settings (sliders) icon.
2. **Coach strip**, fixed at two lines:
   - The badge, the headline ("Qe7 is a mistake"), and the eval change on the right ("+0.8 → +2.1").
   - Tapping it expands a sheet with the explanation, the best move, and "Show line" (plays the best line on the board).
3. **Opponent strip:** name, rating, clock at this move (if the PGN has clocks), and captured material.
4. **Board:** full width, with a 6-px eval bar on the left; the number appears on tap. The last move is highlighted, with a badge at the corner of the destination square and a best-move arrow when the move wasn't best (if enabled).
5. **Player strip.**
6. **Move strip:** a horizontal list of compact chips, one per move, with the class dot and the SAN. The current move is centred, and key moves are marked with a small star.
7. **Action row:** "Best" and "Retry" as ghost buttons, "Next" as the ivory primary. While retrying, the coach shows "Find a better move for Black" and the actions become "Hint" and "Show".
8. **Gestures:** swipe left or right on the coach strip for the next or previous move; long-press the board to flip it.

**Explore:** dragging any piece enters Explore. A chip appears at the top: "Exploring · Back to game". The coach strip shows the live eval and the top line, in one line.

**Landscape and tablets:** the board is on the left; the coach, move list and graph are on the right, with the action row pinned at the bottom of the right column.

### Settings

- Grouped lists with plain rows; each choice opens a sheet, not an inline segmented control.
- **Groups:**
  - Analysis: strength, threads, memory.
  - Review: rating-aware, rate my moves as, strictness, Brilliant/Great, opening book.
  - Board: theme with swatches, pieces with previews, coordinates, badges, best-move arrow, eval format.
  - Sound & haptics.
  - Data: clear cache, reset.
- A change that makes cached reviews stale shows one inline note with "Re-run".

## 7. Accessibility

- Every move is announced as "Knight to f3, blunder".
- Badges always pair colour with a symbol.
- Supports system text size up to 200%: layouts reflow and chips grow.
- Respects reduced motion.
- 44-pt targets, and contrast above 4.5:1 for all essential text.

## 8. Implementation plan

1. **Foundations.**
   - `lib/design/`: tokens (colour, type, spacing, motion), the Geist font assets and theme.
   - Components: `HButton` (primary, ghost, text), `HSheet`, `HRow`, `HChip`, `HSwitchRow`, `PlayerStrip`, `MiniBoard`, `ResultMark`, `CountUp`.
2. **Report.** Accuracy hero, coach line, graph, highlights, key moves, phases, opening, and the sheets for the table, phases and opening.
3. **Review.** Coach strip and sheet, player strips with clocks and material, move strip with key-move markers, action row, key-move stepper, gestures, haptics.
4. **Home and import.** Latest-review hero, recent rows with mini boards, the New review sheet, paste, fetch per site.
5. **Analyzing and Settings.**
6. **Brand.** Ivory-on-graphite logo and launcher icons.
7. **Verification.**
   - Screenshots of every screen at 1× and 1.6× text, portrait and landscape.
   - Widget tests for the report's progressive disclosure.
   - `flutter analyze` and all tests.
   - A rebuilt APK.
