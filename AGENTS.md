# AGENTS.md — sdtv

Guidance for humans and coding agents working in this repo.

## Product

- **sdtv** = Steam Deck–first, controller-only IPTV player (TiviMate-like UX).
- App ID: `org.wangcow.SDTV`
- Player only — never ship playlists, channels, or credentials.
- **Product of the Wangcow Corporation** must remain in NOTICE and About UI.

## Stack

- Flutter Linux desktop + packages monorepo
- Playback: external mpv process over JSON IPC (`packages/sdtv_player`)
- Xtream Codes API client in `packages/sdtv_core`

## Hard rules

1. **Controller-first** — every new screen must be fully focus-navigable without a mouse.
2. **No live Xtream in CI** — use the mock fixtures in `apps/sdtv/assets/mock_xtream/` only.
3. **Never commit credentials** — `.env`, passwords, real server URLs stay gitignored.
4. **Attribution** — keep Apache-2.0 LICENSE + NOTICE; About footer shows Wangcow line.
5. Prefer small, focused diffs; do not expand scope past the current phase.

## Layout

| Path | Role |
|------|------|
| `apps/sdtv` | Flutter app entry + UI |
| `packages/sdtv_input` | Gamepad → intents (product differentiator) |
| `packages/sdtv_core` | Models, Xtream client, fixtures parsers |
| `packages/sdtv_player` | Playback wrapper |
| `branding/` | App icon (SVG + 256px PNG); `steam/` Steam library art |
| `docs/` | Controller map, Steam Deck install |

## Commands

```bash
source tool/bazzite-flutter-env.sh   # ~/.sdk/flutter, else ~/sdk/flutter
dart pub get
cd apps/sdtv && flutter run -d linux
cd packages/sdtv_core && dart test
```

## Phase focus

Daily watch is **external mpv** (`vo=gpu`). Flutter is the guide. On-video chrome is the Flutter `PlayerChrome` rasterized onto that mpv with bitmap `overlay-add` (not ASS, not `show-text`). Do **not** chase Flutter-texture FPS for live TV — Deck embed is 7–15fps and cannot match mpv picture quality. Video must **never** go through a Flutter texture; the embedded media_kit player was removed.

- **Now:** Home tab (Continue watching, favorites, recently added; with the user's TMDB key, Trending / Because you watched / Popular matched to the provider's catalog) · Live tab is the EPG grid · external mpv + Flutter HUD bitmap · Movies / TV Shows poster grid · title landing · seasons/episodes · provider art cache · guide and movie / show lists cached on disk per provider (`~/.cache/sdtv/epg`, `~/.cache/sdtv/catalog`; the fresh lists replace the saved ones only if changed) · Search covers live, movies, and TV shows · ★ Favorites on live, movies, and TV shows · IMDb / Rotten Tomatoes / Metacritic scores on title pages (user's own OMDb key; optional TMDB key) · CC fetches subtitles from OpenSubtitles when a movie / episode has none (user's own key; `~/.cache/sdtv/subs`), Sync −/+ beside CC
- **Next:** one AppImage for Deck and desktop, updatable by users. No Flatpak and no Flathub: Flathub's policy bars AI-written packaging.
  1. `AppRun` sets the Deck's VA-API (radeonsi) env the way `run-sdtv.sh` does, only when that driver is present; test on a real Deck before switching.
  2. Embed `gh-releases-zsync` update info and attach the `.zsync` to each release, so Gear Lever / AppImageUpdate can update it. Sign releases.
  3. In-app "new version available" check against GitHub's latest release (mocked in tests; a setting turns it off).
  4. `docs/STEAM_DECK.md` installs via AppImage + Gear Lever; ship the tarball for a release or two while Deck users switch, then drop it.
  - Keep option 3 (in-app download, swap and relaunch of `$APPIMAGE`) possible: one file at a fixed path, `.prev` kept for rollback. Not this phase.
- Later: program search in Search overlay · catch-up if the panel supports it · a clear corner in the same bitmap so the guide can scroll over a live picture · paid Wangcow Continuity (host the timestamped `UserLibrary` JSON across signed-in devices — merge with `UserLibrary.merge`; do not add a second watch store — see [docs/LIBRARY.md](docs/LIBRARY.md))
- Gamescope Game Mode is one nest. Do not chase X11 `--wid` / stacked windows, and do not write a second video presenter unless `overlay-add` cannot take the bitmap.
