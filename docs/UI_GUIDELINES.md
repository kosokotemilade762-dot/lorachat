# LoRaChat Front-End Design Guidelines

Read this before building or changing any UI in this app. These rules apply to every screen and widget.

## Context

LoRaChat is an off-grid messenger used at **concerts**. The phone talks to an ESP32-C3 + LoRa board over BLE; the board relays text over LoRa to other boards.

Design for the venue:
- **Dark, loud, crowded.** Users can't hear the phone, and they glance at it with one hand while getting bumped.
- **Sound is useless.** Motion and haptics are the primary feedback channels, not decoration.
- **Dark theme is the default**, light mode is a choice (DECISIONS #90). High contrast in both, minimum 48dp tap targets, large readable text.
- **Connection status is always visible** (board connected, LoRa signal/RSSI, board battery) in a compact top status bar.

Platform: **Flutter, Android first.** Cross-platform code, but test and tune on Android.

---

## Packages

Use the latest stable versions.

| Purpose | Package |
|---|---|
| Multi-step / chained animations | `flutter_animate` |
| Page transitions (slide-overs, list → thread) | `animations` (`SharedAxisTransition`, `OpenContainer`) |
| Spring physics | Built-in `SpringSimulation` / `SpringDescription` |
| Animated mascot | `rive` |
| Simple tap haptics | Built-in `HapticFeedback` |
| Custom vibration patterns + strength | `vibration` |
| Background message alerts | `flutter_local_notifications` |
| Keep BLE alive during a show | `flutter_foreground_task` (or equivalent foreground service) |
| Icons | `phosphor_flutter` |
| Custom SVG icons | `flutter_svg` |
| Map (Phase 6c, owner-approved) | `flutter_map` (map widget only; all colors/icons still from `lib/theme/`) |

Do not add other UI/animation/icon packages without asking.

---

## Token files (single source of truth)

All styling lives in `lib/theme/`. **Never hardcode** colors, durations, curves, haptics, or icons inside screens or widgets. Import from these files.

- `app_colors.dart` — `AppPalette.dark` and `.light`; semantic names. Getters follow the palette in use, so never put one in a `const` or a field. Text needs 4.5:1 on its surface in both (`test/ui/theme_test.dart`). Names (`surface`, `bubbleOutgoing`, `bubbleIncoming`, `success`, `error`, `warning`, `signalStrong/Medium/Weak`).
- `app_motion.dart` — named durations (`fast` ~150ms, `normal` ~250ms, `slow` ~400ms), curves, and spring descriptions (`springSnappy`, `springBouncy`).
- `app_haptics.dart` — a static `AppHaptics` class with one method per event (see Haptics table). Screens call `AppHaptics.delivered()`, never `Vibration.vibrate(...)` directly.
- `app_icons.dart` — every icon the app uses, as named getters. Screens never reference `PhosphorIcons` or `Icons` directly.

---

## 1. Animations

### Principle
The app is small enough to afford real motion. Animations should **reflect real system state** (especially radio state), not just look nice.

### Message delivery states (core animation of the app)

Each outgoing message bubble moves through these states:

| State | Meaning | Visual |
|---|---|---|
| `queued` | Sending from phone to board over BLE | Bubble at ~60% opacity, send arrow shrinks slightly |
| `transmitted` | Board sent it over LoRa | Small ripple pulses outward from the bubble once |
| `delivered` | ACK received from other board | Arrow rotates into a check mark, spring-expanding background behind it, full opacity, `AppHaptics.delivered()` |
| `failed` | No ACK after timeout | Bubble shakes horizontally, turns `error` color, shows "Tap to retry" |

### Other required animations
- **Pairing / scanning:** concentric radio-wave rings pulsing out from a board icon while scanning; a quick "snap" scale + `AppHaptics.connected()` when a board connects.
- **Signal bars (RSSI):** animate smoothly between levels, never jump.
- **Navigation:** conversation list → thread uses `OpenContainer` or `SharedAxisTransition` (horizontal). No default instant route swaps.
- **Tab bar:** a floating glass pill; a bubble slides to the selected tab. The selected icon switches light → fill with a small spring scale bounce (~1.0 → 1.15 → 1.0).
- **Incoming message:** bubble slides up and fades in from the bottom.

### Message effects (DECISIONS #91)
`message_effects.dart` holds them all. An effect plays once, has a Replay button and a haptic. Shapes move and fade; **never flash more than 3 times per second**. With reduced motion, a bubble fades and a full-screen effect is one soft tint.

### Glass (DECISIONS #90)
Bars, menus and sheets use `GlassSurface` / `showGlassSheet`. Nothing else does: no glass on bubbles, list rows or anything with much text. "Reduce glass" and low-end phones get a solid surface.

### Pictures of people (DECISIONS #93)
Always `PersonAvatar` (people) or `ConversationAvatar` (chats), never an icon. Avatars are drawn in `avatar_art.dart`: original shapes only.

### Mood rings (DECISIONS #140)
Always `MoodRing` around the picture. It is a painted glow, not glass. In lists `RingMotion.onChange`, in a chat header `once`; `always` only for one big picture on a screen. Color is never the only sign: the symbol is on the ring, and big views also say the mood in words.

### Accessibility
If `AppMotion.reduced(context)` is true (Android "Remove animations" or the iPhone's "Reduce Motion"), replace springs, shakes, and ripples with simple short fades. State changes must still be clear without motion (color + icon change).

### How to build animations (instructions for Claude Code)
**Do not one-shot complex animations.** Build them in granular steps and verify each before moving on:
1. Build every state as a static widget first (e.g. four bubble variants side by side).
2. Add the transition between two states only.
3. Add the remaining transitions.
4. Tune timing and springs using values from `app_motion.dart`.
5. Hook in haptics from `app_haptics.dart`.
6. Add the reduce-motion fallback.

Keep animation logic in its own widget (e.g. `DeliveryStatusIndicator`, `ScanPulse`), not inline in screens.

---

## 2. Illustrations & Empty States

### Principle
Never show plain "No data" / "No messages" text. Every empty or error state gets the **mascot** plus one short, friendly line and (when relevant) one action button.

### Mascot
One consistent character with a radio/antenna theme. Final art will come later (generated variations, then possibly a commissioned illustrator, animated in Rive).

### Required states

| Screen state | Mascot pose | Copy idea | Action |
|---|---|---|---|
| No board paired | Holding antenna up, searching | "Let's find your radio" | Pair board |
| Scanning | Antenna wiggling | "Looking for nearby boards..." | Cancel |
| No conversations | Waiting with empty speech bubble | "Nobody's said anything yet" | New message |
| Board disconnected / out of range | Lost in a crowd silhouette | "Lost the signal" | Reconnect |
| Board battery low | Sleepy | "Your board needs a charge" | — |
| First message delivered (onboarding) | Celebrating | "You're on the air" | — |

### Implementation
- Build a reusable `EmptyState` widget: `illustration`, `title`, optional `actionLabel` + `onAction`.
- **For now, use placeholder art** (a simple Phosphor icon in a large circle, or a placeholder image asset). Keep the asset path swappable so final art drops in with no code changes.
- Later the mascot becomes a single `.riv` file with a state machine. Plan for a `MascotView` widget that takes an enum (`searching`, `waiting`, `lost`, `sleepy`, `celebrating`) and maps it to Rive state machine inputs. Connection state should drive the mascot live (e.g. `searching` → `celebrating` when a board connects).

---

## 3. Haptics

### Principle
Haptics make taps feel physical, and in a loud venue they are the **main notification channel**. Weight varies by importance.

### Haptic map (implement each as a method in `AppHaptics`)

| Event | Method | Feel |
|---|---|---|
| Tap send | `AppHaptics.send()` | Light impact |
| Message delivered (ACK) | `AppHaptics.delivered()` | Soft, short success tick |
| Incoming message | `AppHaptics.incoming()` | **Strong double pulse** (must be felt in a pocket) |
| Message failed | `AppHaptics.failed()` | Error pattern (two sharp pulses) |
| Board disconnected | `AppHaptics.disconnected()` | Warning, three medium pulses |
| Board connected | `AppHaptics.connected()` | Single rigid click |
| Tab change | `AppHaptics.tabChange()` | Medium impact |
| Toggles / selections | `AppHaptics.selection()` | Selection click |

### Rules
- Use built-in `HapticFeedback` for simple taps; use `vibration` (pattern + intensities) for multi-pulse events. Check `Vibration.hasAmplitudeControl()` and fall back to plain patterns if unsupported.
- Don't fire haptics on scroll, typing, or rapid repeated events.
- Add a settings toggle to disable non-essential haptics (keep `incoming` on unless explicitly disabled).

### Background alerts (Android)
- Run the BLE connection in a **foreground service** so the app stays connected for a whole show.
- Incoming messages while backgrounded post a local notification on a dedicated channel (e.g. `messages`) with a **custom `vibrationPattern`** matching the `incoming` double pulse.
- Note: Android notification channel settings are fixed once created. If the pattern changes, create a new channel ID.

---

## 4. Icons

### Principle
No mixed icon sets, no default Material icons. One pack, one stroke weight, weight changes communicate state.

### Rules
- **Only `phosphor_flutter`.** Do not use `Icons.*` (Material) anywhere.
- **Inactive / default:** `PhosphorIconsStyle.light`.
- **Active / selected:** `PhosphorIconsStyle.fill`.
- Never mix weights inside the same component (a toolbar, a list row, the tab bar).
- Standard size 24dp; 20dp in dense rows; 28dp in the tab bar.
- All icons accessed through `app_icons.dart`.

### Icons the app needs (suggested Phosphor names, verify they exist)
Chats (`chatsCircle`), send (`paperPlaneRight`), check (`check`), retry (`arrowClockwise`), Bluetooth (`bluetooth`, `bluetoothConnected`, `bluetoothSlash`), signal (`cellSignalHigh/Medium/Low/None`), broadcast (`broadcast`), battery (`batteryFull/Medium/Low/Warning`), settings (`gear`), user/contact (`user`).

### Custom icons
Anything Phosphor lacks (the LoRa board, the antenna) is drawn as SVG on Phosphor's 256×256 grid with matching stroke width and round caps, in both light and fill variants, and loaded via `flutter_svg` through `app_icons.dart`.

---

## Testing workflow

Development happens in GitHub Codespaces (no emulator); APKs build in GitHub Actions.

- **Layout and animations:** preview with `flutter run -d web-server` in Codespaces. Fast iteration.
- **Haptics, BLE, notifications, foreground service:** only work on a real Android phone. Build the APK in Actions and sideload. Batch these tests.
- Don't wrap web-incompatible calls in ways that crash the web preview: guard platform-only features (vibration, BLE, notifications) with `kIsWeb` checks so the UI still runs in the browser.

---

## Build order

1. Token files (`app_colors`, `app_motion`, `app_haptics`, `app_icons`) + dark `ThemeData`
2. Chat thread with delivery-state animation
3. Pairing flow + persistent status bar
4. `EmptyState` widget + all empty states with placeholder art
5. Tab bar with icon weight switching
6. Real-device pass: haptics, notification vibration, foreground service
7. Rive mascot + final illustrations

## Checklist for every UI change
- [ ] No hardcoded colors, durations, haptics, or icons
- [ ] Only Phosphor icons, correct weight for state
- [ ] Empty/error states use `EmptyState`, never bare text
- [ ] Animations reflect real state and have a reduce-motion fallback
- [ ] Haptics go through `AppHaptics`
- [ ] Works in dark theme with 48dp+ tap targets
- [ ] Still runs in the web preview
