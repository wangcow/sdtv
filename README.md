# sdtv

**A TV app for your IPTV subscription, built for the couch.** sdtv turns a
Steam Deck (docked to a TV or in your hands) or a Linux PC into a
TiviMate-style TV box: a home screen of things to watch, a channel guide,
movies and TV shows. Everything works from a game controller.

> **sdtv is a player only.** It does not provide, host or sell any channels,
> playlists or streams. You sign in with the IPTV provider account you
> already have.

**Product of the Wangcow Corporation** · [Apache-2.0](LICENSE)

---

## Contents

- [What you can do](#what-you-can-do)
- [What you need](#what-you-need)
- [Install](#install)
- [First launch](#first-launch)
- [Controls](#controls)
- [Optional extras: ratings, trending, subtitles](#optional-extras-ratings-trending-subtitles)
- [Settings](#settings)
- [Your data and privacy](#your-data-and-privacy)
- [Troubleshooting](#troubleshooting)
- [What's next](#whats-next)
- [For developers](#for-developers)
- [License](#license)

---

## What you can do

### Home

The first tab collects what you're likely to want next, in rows you scroll
through like a streaming app:

- **Continue watching:** movies you stopped part-way through, and shows
  with an episode up next. Press **X** on one to mark it watched and clear
  it off the row.
- **Favorite channels**, one press from playing.
- **Trending this week**, **Because you watched …** and **Popular**
  movies and shows, limited to what your provider actually has (needs a
  free TMDB key, see [Optional extras](#optional-extras-ratings-trending-subtitles)).
- **Recently added** movies and **New episodes & shows** on your provider.
- **Your movies & shows:** the ones you starred.

### Live TV

- A **TV guide**: channels down the side, programmes along a timeline, the
  focused programme's details at the bottom. Jump back to "now" any time.
- Channel **categories** from your provider, plus a **★ Favorites** list.
  Hide categories you never watch and move the ones you do to the top.
- **Channel up / down** with the shoulder buttons while watching, with a
  short "now / next" card on each change.
- **Previous channel** on one button (**Y** by default). Press it to flip
  back to the channel you were watching before, again to flip back: handy
  for following two games at once. It works across categories and
  remembers between sessions.
- **Recent channels**: the last channels you watched, as logos above the
  on-screen buttons. Pick one to jump straight to it.

### Movies and TV Shows

- **Poster grids** by category, and a **title page** for each: plot, cast,
  genre, runtime, trailer, and IMDb / Rotten Tomatoes / Metacritic scores
  (with a free OMDb key).
- **Resume** where you stopped, or **start over**. Mark titles **watched**
  or unwatched.
- **Seasons and episodes** for shows. **Next ep** plays the following
  episode, across seasons.

### While watching

Video plays full screen in [mpv](https://mpv.io), a fast player with
hardware decoding, so the picture is as smooth and sharp as your device
allows. sdtv draws its controls on top and hides them after a few seconds.

- Play / pause, ±10 s seek (movies and shows), channel up / down, previous
  channel, recent channels (live).
- **Subtitles** and **audio tracks**. One press of **CC** turns on
  subtitles in your language. If a movie or episode has none, sdtv can
  fetch them from OpenSubtitles, with **Sync −** / **Sync +** buttons to
  fix their timing.
- **Volume** on the D-pad, **mute** on X.
- If a stream stalls or fails, a card explains what happened and offers
  **Retry** or the next channel.

### Search and favorites

- **Search** across live channels, movies and TV shows at once.
- **Star** channels, movies and shows. They show up on Home and in the
  ★ Favorites lists.

### Made for the Steam Deck

- Runs in **Game Mode** like a game, from your Steam library.
- Looks right on the Deck's screen and on a TV (with an **Interface size**
  setting if you want more on screen).
- **Turning the TV off pauses** what's playing when the Deck goes to
  sleep, and nothing restarts by itself when it wakes.
- Keeps Steam's screensaver away while video plays.
- **Several playlists:** keep more than one provider account and switch
  between them in Settings.
- **Demo mode** to try everything without an account.

---

## What you need

- A **Steam Deck**, or a **Linux PC** (x86_64) with an Xbox or PlayStation
  controller (or a keyboard).
- **mpv**, the video player sdtv uses. It's free: on the Deck, install it
  from **Discover**; on a PC, from your app store or package manager.
- An **IPTV subscription** that gives you either:
  - an **Xtream Codes** login (server address, username, password), or
  - an **M3U playlist** link.
- Optional, all free: an **OMDb** key (ratings), a **TMDB** key (trending
  and recommendations on Home), an **OpenSubtitles** key (subtitles for
  titles that have none). See
  [Optional extras](#optional-extras-ratings-trending-subtitles).

---

## Install

### Steam Deck

1. Press **STEAM** → **Power** → **Switch to Desktop**.
2. Open **Discover**, search for **mpv**, and install it.
3. Download `sdtv-deck.tar.gz` from the latest
   [release](https://github.com/wangcow/sdtv/releases).
4. Open **Konsole** and run:

   ```bash
   mkdir -p ~/sdtv
   tar -xzf ~/Downloads/sdtv-deck.tar.gz -C ~/sdtv
   ```

5. Open **Steam** → **Add a Game** → **Add a Non-Steam Game** →
   **Browse…** and pick `~/sdtv/run-sdtv.sh`. Optionally rename it to
   **sdtv** and set its icon to `~/sdtv/sdtv.png`.
6. Go back to **Game Mode**. In sdtv's controller settings, choose the
   **Gamepad** template.

To update, download the new release and repeat step 4. Your settings,
favorites and watch history are kept.

Full walkthrough, TV and docking tips, and troubleshooting:
[docs/STEAM_DECK.md](docs/STEAM_DECK.md).

### Linux PC

Download `sdtv-<version>-x86_64.AppImage` from the latest
[release](https://github.com/wangcow/sdtv/releases), make it executable
(right-click → Properties → "Allow executing", or
`chmod +x sdtv-*.AppImage`), and run it. Install mpv first. It works on
most distributions from 2022 on (glibc 2.35 or newer).

sdtv isn't on Flathub: Flathub doesn't accept AI-written packaging, and
sdtv is largely written with AI.

---

## First launch

sdtv opens on a sign-in screen with three choices:

- **Xtream Codes:** enter the server address your provider gave you (like
  `http://example.com:8080`), your username and your password.
- **M3U playlist:** paste your playlist's web address.
- **Demo:** a small built-in sample catalog, to look around first.

To type on the Deck, press **STEAM + X** for the on-screen keyboard.
sdtv remembers your login. You can add more playlists later in
**Settings → Playlist**.

The first load of a big provider can take a little while. After that, the
guide and your movie and show lists are kept on the device, so sdtv opens
quickly and refreshes them in the background.

---

## Controls

sdtv is made for a controller: Steam Deck, Xbox and PlayStation pads all
work, with the same button in the same place doing the same thing. A
keyboard works too.

| Steam Deck / Xbox | PlayStation | Browsing | Watching |
|-------------------|-------------|----------|----------|
| **D-pad / left stick** | **D-pad / left stick** | Move | Move along the on-screen buttons · **↑ / ↓** volume on live TV |
| **A** | **✕** | Open / play | Press the highlighted button (shows the controls if hidden) |
| **B** | **○** | Back, one step at a time toward Home | Hide the controls, then back to the guide |
| **LB / RB** | **L1 / R1** | Switch tabs: Home · Live TV · Movies · TV Shows | Channel − / + (live) · back / forward 10 s (movies, shows) |
| **Y** | **△** | Star (favorite) | Previous channel (live) |
| **X** | **□** | Mark watched (on Home) | Mute |
| **☰** (Menu / Start) | **Options** | Search · Settings · Exit | Menu (pauses): subtitles, audio, mute, back to the guide, Exit sdtv |
| **View** (⧉) | **Create** / **Share** | Menu, like ☰ | Menu, or previous channel if you choose it |

- While watching, star a channel with the **Favourite** button on screen.
  Y / △ no longer stars during playback, because it was too easy to hit.
- The previous-channel button can be **Y / △**, **View / Create** or
  **X / □** (Settings → Player).
- The triggers (LT / RT, L2 / R2) and stick clicks do nothing.
- On the Steam Deck, any controller you pair (Xbox, DualSense, DualShock 4)
  goes through Steam Input and works the same way. Set its Steam
  controller template to **Gamepad**.
- Keyboard: arrows, Enter (select), Esc (back), PageUp / PageDown
  (channel), Space (pause), L (previous channel), M (mute), Tab (menu).

Every button, screen by screen: [docs/CONTROLLER.md](docs/CONTROLLER.md).

---

## Optional extras: ratings, trending, subtitles

These use free accounts with outside services. Each is optional, and each
key is yours, stored only on your device. Enter them in **Settings**.

| Key | Where to get it | What it adds |
|-----|-----------------|--------------|
| **OMDb** | [omdbapi.com/apikey.aspx](https://www.omdbapi.com/apikey.aspx) (arrives by email) | IMDb, Rotten Tomatoes and Metacritic scores on title pages |
| **TMDB** | [themoviedb.org](https://www.themoviedb.org) → Settings → API (use the "API Key") | Trending, Because you watched and Popular rows on Home; exact title matching for ratings |
| **OpenSubtitles** | [opensubtitles.com](https://www.opensubtitles.com) → Profile → API consumers → New consumer | **CC** finds subtitles for movies and episodes that have none. Add your OpenSubtitles username and password too for more downloads a day |

**About online subtitles:** they're timed to a particular release, so they
can be slightly early or late. Use the small **−** / **+** either side of
**CC** (0.1 second per press). If they're far off, it's probably a different cut:
**☰ → Other subtitles** tries the next one. Downloaded subtitles are kept,
so resuming or rewatching doesn't use up your daily downloads.

---

## Settings

Press **☰** → **Settings**. Use **LB / RB** to jump between sections.

| Section | What's there |
|---------|--------------|
| **Playlist** | Add or switch provider accounts and playlists |
| **Guide** | Hide and reorder categories (Live TV, Movies, TV Shows) |
| **Display** | Interface size |
| **Player** | Subtitles on / off by default, subtitle and audio language, Live TV picture (Sharp, or Smooth if live channels stutter), Recent channels (always shown, or behind a Recent button), Previous channel button (Y / △, View / Create, or X / □) |
| **Ratings** | OMDb and TMDB keys |
| **Subtitles** | OpenSubtitles key and account |
| **About** | Version |
| **Account** | Sign out |

---

## Your data and privacy

- **Everything stays on your device.** Your provider login, keys,
  favorites, watch history and settings are stored locally. There is no
  sdtv account and nothing is sent to Wangcow.
- sdtv talks to **your provider** to load the guide and play streams.
- Only if you add the optional keys:
  - **OMDb / TMDB** receive the id or name of titles you open, and the
    names of the two titles you watched most recently (for "Because you
    watched").
  - **OpenSubtitles** receives the id or name of a title when you ask for
    its subtitles, and your OpenSubtitles login if you set one.
- Nothing else about you or your provider is sent anywhere.

Where things live, on Linux:

| What | Where |
|------|-------|
| Settings, logins, favorites, watch history | `~/.local/share` (sdtv's app data) |
| Guide, catalog, artwork, ratings and subtitle caches | `~/.cache/sdtv` (safe to delete) |

---

## Troubleshooting

- **Video doesn't start:** make sure mpv is installed (on the Deck, from
  Discover). sdtv finds either the Discover (Flatpak) mpv or a system one.
- **On the TV the picture doesn't fill the screen:** start sdtv after
  docking, or quit and reopen it once docked. Steam sets the app's size
  when it starts.
- **A live channel stutters:** Settings → Player → Live TV picture →
  **Smooth**.
- **Controller does nothing:** in sdtv's Steam controller settings, pick
  the **Gamepad** template.

More in [docs/STEAM_DECK.md](docs/STEAM_DECK.md#troubleshooting).

---

## What's next

Plans, not promises:

- **One download for Deck and desktop** that updates itself (an AppImage
  that works with Gear Lever), with an in-app "new version available"
  notice.
- **Android TV** (Google Play): the same guide and controls with a TV
  remote or gamepad.
- **Wangcow Continuity**, an optional paid sync between your devices:
  continue watching, watched marks, favorites, Home, and your settings and
  keys, so you set things up once and pick up on any device. sdtv stays
  fully usable without it.
- Searching programmes in the guide, and catch-up TV where providers
  support it.

---

## For developers

sdtv is a Flutter app for Linux, organized as a pub workspace:

```text
apps/sdtv/              The app: screens and session state
packages/sdtv_core/     Xtream / M3U clients, models, guide, ratings and subtitle clients
packages/sdtv_input/    Gamepad → focus and actions
packages/sdtv_player/   External mpv: launch, JSON IPC, on-video controls overlay
tool/                   Run, package and deploy scripts
docs/                   Controller map, Steam Deck guide, library format
```

Video always plays in mpv; the on-screen controls are drawn by Flutter and
handed to mpv as a bitmap overlay.

**You need:** Flutter (stable) with Linux desktop support, the Linux
toolchain (`clang`, `cmake`, `ninja`, `pkg-config`, GTK 3 headers) and
`mpv`.

```bash
dart pub get                 # from the repo root
./tool/run.sh                # or: cd apps/sdtv && flutter run -d linux
```

On Bazzite or another immutable Fedora, install the toolchain with
Homebrew and `source tool/bazzite-flutter-env.sh` first (it finds Flutter
in `~/.sdk/flutter` or `~/sdk/flutter`).

**Tests** use mock data only and never contact a real provider, OMDb, TMDB
or OpenSubtitles:

```bash
cd packages/sdtv_core && dart test
cd packages/sdtv_input && flutter test
cd packages/sdtv_player && flutter test
cd apps/sdtv && flutter analyze && flutter test
```

[CI](.github/workflows/ci.yml) runs `flutter analyze` (any finding fails,
infos and deprecations included) and all four suites on every push to
`main` and on pull requests.

**Trying a build on a Deck:** `./tool/deploy-deck.sh` packages the app and
copies it to a Deck over SSH (see
[docs/STEAM_DECK.md](docs/STEAM_DECK.md#testing-your-own-builds-on-a-deck)).

### Environment variables

| Variable | Effect |
|----------|--------|
| `SDTV_FORCE_MOCK=1` | Connect uses the mock catalog instead of a real provider |
| `SDTV_MPV_PATH` | mpv to use: a path, or `flatpak:io.mpv.Mpv` |
| `SDTV_ENABLE_GAMEPAD=0` | Turn off the joystick reader |
| `SDTV_PAD_ALL=1` | Read every joystick, even when Steam Input's virtual pads are present |
| `SDTV_DEMO_STREAM` | Stream URL for demo mode |
| `SDTV_PLAY_LOG` | File for stream start diagnostics (`run-sdtv.sh` sets it) |

On the Deck, put these in `~/sdtv/sdtv.env`; for the AppImage, in
`~/.config/sdtv/sdtv.env` (logs go to `~/.local/state/sdtv/`).

### Rules for contributors

- Every screen must work with a controller alone.
- Never commit credentials, provider URLs, API keys or playlists. Use the
  fixtures in `apps/sdtv/assets/mock_xtream/`. Automated traffic can get a
  real account banned.
- Video always plays in mpv, never through a Flutter texture.
- Keep the "Product of the Wangcow Corporation" attribution.

More in [AGENTS.md](AGENTS.md).

### Releasing

```bash
bash tool/package-deck.sh      # → dist/sdtv-deck.tar.gz
./tool/package-appimage.sh     # → dist/sdtv-<version>-x86_64.AppImage
```

The AppImage is built in an Ubuntu 22.04 container with podman, so no
local Flutter is needed. Attach both files to a tagged GitHub release.
Neither bundles mpv.

---

## License

Copyright 2026 Wangcow Corporation. Licensed under the Apache License 2.0;
see [LICENSE](LICENSE) and [NOTICE](NOTICE).

**Product of the Wangcow Corporation:** this attribution must be kept in
redistributions and is shown in the app's About screen.
