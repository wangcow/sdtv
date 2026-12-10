# Steam Deck setup — sdtv

**Product of the Wangcow Corporation**

> sdtv is a media player only. You supply your own Xtream Codes credentials. No channels are included.

## Install from GitHub releases

1. **STEAM** → Power → **Switch to Desktop**.
2. Install **mpv** (sdtv plays video through it): open **Discover**, search
   **mpv**, install it.
3. Download `sdtv-deck.tar.gz` from the latest
   [GitHub release](https://github.com/wangcow/sdtv/releases).
4. In **Konsole**:

   ```bash
   mkdir -p ~/sdtv
   tar -xzf ~/Downloads/sdtv-deck.tar.gz -C ~/sdtv
   ```

   To update later, run the same two lines again; settings and favourites
   are kept (they live outside `~/sdtv`).

### Add to Game Mode

1. In Desktop Mode, open **Steam**.
2. **Add a Game** → **Add a Non-Steam Game** → **Browse…** → pick
   `~/sdtv/run-sdtv.sh` (always launch this, not `./sdtv`).
3. Optional: in the shortcut's **Properties**, set the icon to
   `~/sdtv/sdtv.png` and rename it **sdtv**.
4. Return to Game Mode and launch **sdtv** from your library.

## Controller settings

1. Highlight sdtv → controller options (or STEAM button → Controller settings while running).
2. Set template to **Gamepad** (not Desktop / mouse & keyboard).
3. Confirm D-pad moves UI focus and A activates items.

See [CONTROLLER.md](CONTROLLER.md) for the full button map.

## Dock / TV resolution

When launching from **Game Mode**, **Gamescope** owns the nest size for the whole sdtv process.

1. **STEAM** → sdtv → **Properties** → **General**  
   - Resolution (external display): **Native** (recommended) or **Default** — not a fixed 1280×800.
2. **Settings → Display** (while docked): external resolution / scaling as you prefer for the TV.

### Why “almost full screen” until you restart sdtv

**Native / external resolution is applied when the game starts**, not when you dock mid-session.

| What you do | What you get |
|-------------|--------------|
| Launch sdtv **already docked** | Nest = TV (e.g. 1920×1080) → video can fill the screen |
| Launch **handheld**, then dock | Nest often stays **1280×800 (16:10)** letterboxed on the TV → looks *almost* full |
| **Exit sdtv** (Steam) and open again while docked | New nest at Native → full screen |

mpv cannot paint outside the Gamescope nest. Restarting only the player (or “respawning” mpv) does **not** fix this — only a **full sdtv relaunch** does.

sdtv detects that case and shows an on-screen / snack hint to exit and reopen.

Channels that are actually 720p will still look soft when the window correctly fills 1080p.

### Blocky text or spinner on the TV

Jagged edges with a dark outline round the guide's text mean a small sdtv
window is being stretched up to the TV. Older builds of sdtv opened at
1280×720 in Game Mode, and mpv played at that size too; it now opens at the
size Steam gives it (`SDTV_FULLSCREEN=0` in `sdtv.env` turns that off).

1. Check: **☰ → Settings → About sdtv** shows *drawn at W×H*. On a 1080p TV
   it should read 1920×1080; 1280×800 means it is being stretched.
2. **STEAM** → sdtv → **Properties** → **General** → resolution (external
   display): **Native**. Quit sdtv and open it again **while docked**; the
   size is chosen at launch.
3. Leave **…** → **Performance** → **Scaling mode** on **Auto**.

On screens taller than 800 px, sdtv scales its whole interface so it is
the same size as on a 720p screen, drawn sharp at the screen's own
resolution. **☰ → Settings → Interface size → Small** fits more on screen.

## Watching

**A** on a channel, movie or episode opens it full screen in **mpv**, which
decodes in hardware (VA-API). sdtv's controls are drawn on top of the
picture and hide after a few seconds; **B** hides them, and **B** again goes
back to the guide. The full button map is in [CONTROLLER.md](CONTROLLER.md).

Watching two games at once: **Y** flips between this channel and the last
one, from any category (while watching, Y no longer stars; the overlay's
Favourite button does). The overlay shows the last channels you watched
above its buttons: **↑** goes into the strip, **A** switches. **Settings →
Player** picks the button (Y, View or X) and whether the strip is always
shown or behind a Recent button.

mpv from **Discover** is the Flathub app `io.mpv.Mpv`. That is a Flatpak,
not `/usr/bin/mpv`, which is normal: sdtv finds either.

## Sleep and the TV

Turning a docked TV off usually puts the Deck to sleep (HDMI-CEC). sdtv
pauses whatever is playing just before it sleeps and stays paused when the
Deck wakes, so nothing plays while the TV reconnects. Press **A** on Play
to carry on: a live channel reconnects at the live point; a movie or
episode continues where it paused.

Some TVs don't send that standby, so the Deck stays awake and moves the
picture to its own screen. sdtv pauses then too, and Play carries on the
same way. Docking doesn't pause anything.

## Ratings (IMDb, Rotten Tomatoes, Metacritic)

Movie and show pages can show IMDb, Rotten Tomatoes and Metacritic scores.
They come from OMDb, which needs a free key of your own:

1. Get one at <https://www.omdbapi.com/apikey.aspx> (free, 1,000 lookups a
   day). The key arrives by email; click the activation link in it.
2. **☰ → Settings → Ratings → OMDb key**: type it with the Steam keyboard
   (**STEAM + X**) or paste it, then **Enter** or **B**. The row reads
   *Set · ••••abcd · works* once it checks out.
3. Optional: a free TMDB key (<https://www.themoviedb.org> → Settings → API,
   the *API Key*) in **TMDB key** finds the exact title when your provider
   sends TMDB ids (without it, sdtv matches on title and year), and adds
   TMDB rows to Home (below).

Scores are looked up when you open a title and kept for two weeks in
`~/.cache/sdtv/ratings.json`. Clear a key to turn ratings off.

### Trending and popular on Home

With a TMDB key, Home also shows **Trending movies this week**, **Trending
shows this week**, **Popular movies** and **Popular shows**, in TMDB's
order, with only the titles your provider has. sdtv matches a TMDB title to
the provider's by TMDB id when the provider sends one, else by title and
year (language and quality tags such as `EN -` or `4K` ignored). A row needs
at least 3 matches to show, and a popular title already in the trending row
is not repeated. The lists (the top 60 of each) are kept in
`~/.cache/sdtv/tmdb_lists.json` and fetched again after 12 hours.

**Because you watched X** rows (up to two) follow the trending rows: TMDB's
recommendations for the movies and shows you watched most recently, again
only the ones your provider has, minus the title itself and anything you've
finished. sdtv finds the watched title on TMDB by the provider's TMDB id, or
by searching its cleaned-up name and year; titles TMDB can't find are
skipped (and asked again after 3 days). Recommendations are kept 3 days.

## Subtitles from OpenSubtitles

For movies and episodes that come without subtitles, sdtv can fetch them
from [OpenSubtitles.com](https://www.opensubtitles.com) with your own
(free) key.

1. Sign up at opensubtitles.com, then **Profile → API consumers → New
   consumer**, and copy its API key.
2. In sdtv: **Settings → Subtitles → OpenSubtitles key**.
3. Optional: your OpenSubtitles username and password. Without them
   downloads are anonymous and the daily allowance is small; signed in,
   it's larger (see their site for current limits).

While a movie or episode plays, press **CC**. If the file has no subtitles
in your language (Settings → Player → Subtitle language), sdtv finds the
best match and turns it on. Files are kept in `~/.cache/sdtv/subs`, so
watching again or resuming doesn't spend another download.

Online subtitles are timed to a particular release, so they can be a little
off. **Sync −** and **Sync +** either side of CC move them a quarter second
per press. If they're badly off (another cut), ☰ → **Other subtitles**
tries the next file.

## Connecting to your provider

**Connect to provider** asks for:

- **Server:** `http://host:port`, the panel root (no `/player_api.php`)
- **Username** and **password** from your provider

M3U playlist URLs work too (Live TV only). Saved playlists can be switched
in **☰ → Settings**.

## Troubleshooting

**Settings file.** `~/sdtv/sdtv.env` (create it yourself) is read at launch:

```bash
# Use a specific mpv (the default finds a system or Flatpak mpv):
SDTV_MPV_PATH=flatpak:io.mpv.Mpv
# SDTV_MPV_PATH=/usr/bin/mpv
```

All variables are listed in the [README](../README.md#environment-variables).
Re-extracting a release keeps it; `deploy-deck.sh` (below) replaces `~/sdtv`
and does not.

**Logs**, in `~/sdtv`:

| File | What's in it |
|------|--------------|
| `.sdtv-runtime.txt` | Paths and settings of the last launch (mpv, VA-API) |
| `.sdtv-last-run.log` | The last launch's log (`.sdtv-prev-run.log` is the one before) |
| `.sdtv-play.log` | Stream start timings and retries across launches; URLs keep only the host |

**Stuttering video** usually means software decoding. sdtv bundles no mpv,
codecs or drivers and uses the Deck's VA-API driver
(`/usr/lib64/dri/radeonsi_drv_video.so`). `run-sdtv.sh` points a system mpv
at it (`LIBVA_DRIVERS_PATH`, `LIBVA_DRIVER_NAME=radeonsi`); a Flatpak mpv
finds it through its own runtime.

**A channel won't start.** sdtv waits, retries the same stream, then tries
the HLS version before showing an error card with **Retry**. Some panels
start a channel only when the first viewer asks, so the first open can be
slow.

## Testing your own builds on a Deck

For development: build on a Linux PC and push to the Deck over SSH while it
stays in Game Mode. Building needs the toolchain in the
[README](../README.md#development).

**One-time setup**

1. On the Deck, in Desktop Mode (Konsole):
   ```bash
   passwd                              # if user deck has no password yet
   sudo systemctl enable --now sshd
   ```
2. On the PC:
   ```bash
   ssh-copy-id deck@DECK_IP
   export SDTV_DECK_HOST=deck@DECK_IP  # or add it to ~/.bashrc
   ./tool/deploy-deck.sh
   ```
3. On the Deck, add `/home/deck/sdtv/run-sdtv.sh` as a non-Steam game and
   set its controller template to **Gamepad**.

**Every change:** run `./tool/deploy-deck.sh` on the PC, then quit and
relaunch sdtv on the Deck.

| Flag | Effect |
|------|--------|
| *(none)* | Build the tarball, upload it, extract to `~/sdtv` |
| `--no-package` | Upload the existing `dist/sdtv-deck.tar.gz` only |
| `--package-only` | Build the tarball only |
| `--host deck@IP` | Target Deck (else `$SDTV_DECK_HOST`) |

`tool/package-deck.sh` builds the release bundle (no mpv, codecs or Mesa
inside), rewrites library paths to prefer the system's, and writes
`run-sdtv.sh`. Always launch `run-sdtv.sh`, not `./sdtv`.

**Building on Bazzite (or another immutable Fedora):** install the toolchain
with Homebrew and `source tool/bazzite-flutter-env.sh`. If the app builds
but no window appears (`libEGL warning: … failed to create dri2 screen`),
Homebrew's Mesa is overriding the GPU driver: make sure `LD_LIBRARY_PATH` is
unset (the script does this), and try `export GDK_BACKEND=x11`.

## Network tips

- Docked Ethernet reduces live-stream buffering.
- Wi‑Fi is fine for testing UI; stress-test streams when ready.

## Screensaver during playback

In Game Mode, Steam shows a library slideshow after a few idle minutes, and
it does not notice video in non-Steam apps on its own. sdtv asks Steam to
hold the screensaver off while a video plays (`org.freedesktop.ScreenSaver`
Inhibit, which Steam provides in Game Mode). Pause, open ☰, or go back to
the guide and the normal screensaver timer applies again.

## Privacy

- Credentials stay on-device (local app data under `~/.local/share`).
- No Wangcow cloud login is required for core playback.
- With an OMDb key set, opening a title sends its IMDb id (or title and year)
  to omdbapi.com, and with a TMDB key its TMDB id to themoviedb.org. With a
  TMDB key, Home also fetches TMDB's public trending / popular lists (the
  key and a page number; nothing about your catalog), and for "Because you
  watched" the names of your two most recently watched titles (to find
  them on TMDB) and their recommendations. Matching to your
  provider happens on the Deck. Nothing else about you or your provider is
  sent.
- With an OpenSubtitles key set, pressing CC on a movie or episode with no
  subtitles sends its IMDb / TMDB id (or title and year, or show, season and
  episode) and your subtitle language to opensubtitles.com, plus your
  username and password if you set them. The password is kept in sdtv's
  local settings on this device.
