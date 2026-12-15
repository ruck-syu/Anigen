# Anigen for Android TV — milestone 1 plan

Branch: `feat/android-tv` (from `feat/perf-updates-qol`).

## Decisions (made with the owner)

- **One APK, runtime switch.** The same Android build shows up in the Android TV
  launcher and swaps to a TV UI when it runs on a TV. Models, providers,
  scrapers, caches, `LibraryStore`, `PlaybackController` and AniList code are
  shared. Only the UI layer differs.
- **32-bit ARM too.** Release ships an extra `armeabi-v7a` APK because many TV
  sticks run a 32-bit OS. The updater already picks an asset by
  `Build.SUPPORTED_ABIS` (`-<abi>.apk` suffix).
- **Milestone 1 = the core loop:** home rows, continue watching, title page with
  episode picker and source picker, D-pad player, search with the system TV
  keyboard, My List, basic settings. Later: AniList sign-in by QR code,
  schedule, profile, scraper repo settings.

## Input model: the remote is the only input

Assume a 5-way D-pad (up/down/left/right/select), Back, Home, and sometimes
Play/Pause, Rewind/FastForward, Menu. No touch, no pointer, no hover.

| Key | Flutter `LogicalKeyboardKey` |
| --- | --- |
| Select / OK | `select`, `enter`, `numpadEnter`, `gameButtonA` → `ActivateIntent` |
| Back | handled by the route (`PopScope` / Navigator), also `escape`, `goBack`, `gameButtonB` |
| Play/Pause | `mediaPlayPause`, `mediaPlay`, `mediaPause` |
| Seek | `mediaFastForward`, `mediaRewind` |
| Menu / Info | `contextMenu`, `info` |

Rules every TV screen follows:

1. **Something is always focused**, and focus is always visible: scale 1.0→1.06,
   2–3px light border, soft accent glow, 150ms ease-out. Never rely on colour alone.
2. **Initial focus is deliberate** on each screen (e.g. Play button on a title,
   first card of first row on home). `autofocus` exactly once per route.
3. **Focus memory.** Returning to a row, the nav rail or a previous route puts
   focus back on the item that had it.
4. **Predictable directional movement.** Rows move horizontally; up/down moves
   between rows and lands on the item nearest horizontally (or the remembered
   one). Use `FocusTraversalGroup` per row/section, not pure geometric search
   across the whole page.
5. **Focused item scrolls into view** with a margin, so the next item is
   always visible (`Scrollable.ensureVisible` with alignment ~0.1–0.2).
6. **Back is never a dead end:** Back closes a panel → collapses controls →
   pops the route → on the home root, moves focus to the nav rail → on the
   nav rail, asks to exit (or lets the system handle it).
7. **10-foot layout:** design at 960×540 logical px (1080p at 2.0 dpr). Overscan
   safe area 48px left/right, 27px top/bottom. Body text ≥ 16, card titles ≥ 18,
   headings 28–40. No dense info, no tiny icons, no text inputs except search.
8. **No touch-only affordances:** no swipe, long-press, drag, hover tooltips,
   bottom sheets with drag handles, or mini player.

## Code layout

```
lib/tv/
  tv_platform.dart        isTv detection (+ --dart-define=ANIGEN_TV=true override)
  tv_app.dart             TvApp: MaterialApp, shortcuts, theme, home = TvShell
  tv_theme.dart           10-foot tokens: safe area, type scale, focus style
  widgets/                focus primitives (owned by UI track)
    tv_focusable.dart     focus scale/ring/glow wrapper, ensureVisible
    tv_row.dart           titled horizontal row with focus memory
    tv_poster_card.dart   poster/landscape cards
    tv_button.dart        primary/secondary buttons, chips
    tv_nav_rail.dart      left navigation rail (Home, Search, My List, Settings)
  screens/
    tv_shell.dart         nav rail + content area
    tv_home_screen.dart   billboard + rows
    tv_title_screen.dart  details, play/resume, My List, episodes, sources
    tv_search_screen.dart system IME search + results grid
    tv_library_screen.dart continue watching + My List
    tv_settings_screen.dart basic playback/subtitle/audio prefs, about, update check
  player/
    tv_player_screen.dart full-screen player route with D-pad controls
lib/services/title_session.dart   source/episode resolution shared by phone + TV
```

`main.dart` calls `TvPlatform.detect()` before `runApp` and runs `TvApp` or
`AnigenApp`. Phone code must keep working unchanged.

## Tracks

- **Platform & core (heavy code):** `tv_platform.dart`, MainActivity channel
  method `isTv`, manifest (leanback launcher, banner, touchscreen not required),
  banner drawable, Gradle ABI filters, release workflow armeabi-v7a APK,
  `main.dart` switch, `title_session.dart` extracted from `title_screen.dart`
  (phone title screen refactored to use it), `tv_player_screen.dart`, tests.
- **TV UI:** `tv_theme.dart`, `widgets/`, `screens/` (title screen after
  `title_session.dart` lands).
- **Review:** two independent reviewers on the whole branch diff, then fixes.

## Player on TV

Full-screen route, no mini player. Controls hidden by default.

- Select: show controls / play-pause when controls are visible on the play button.
- Left/Right with controls hidden: seek −/+ `LibraryStore.seekSeconds`, with a
  seek preview chip; holding accelerates. Up/Down with controls hidden: show controls.
- Controls: scrubber (focusable; left/right seeks), play/pause, previous/next
  episode, skip intro/outro (auto-focused when a skip interval is active),
  subtitles, audio (sub/dub), quality, speed, episodes panel.
- Back: closes a panel → hides controls → exits player (stops playback,
  progress already saved by `PlaybackController`).
- Media keys always work. Screen stays awake while playing.
- Up-next card near the end with autoplay countdown (respects autoplay pref).
