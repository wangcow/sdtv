# Steam library artwork

Artwork for sdtv's non-Steam shortcut in the Steam library (Game Mode / Big
Picture). Each image has an SVG source and a PNG to use.

| File | Steam slot | Notes |
|------|------------|-------|
| `capsule_600x900.png` | Capsule (portrait grid tile) | |
| `wide_920x430.png` | Wide capsule (recent games row) | |
| `hero_3840x1240.png` | Hero (game page banner) | No text: Steam draws the logo over it |
| `logo.png` | Logo | Transparent, cropped to the artwork |
| `icon_256.png` | Icon | Same as the app icon |

**Setting them by hand:** in Steam (Desktop Mode), right-click the sdtv
shortcut → **Manage** → **Set custom artwork** for the capsules (the portrait
one from the library grid, the wide one from the Recent Games row); on the game
page, right-click the banner for **Set Custom Background** and **Set Custom
Logo**; the icon is in the shortcut's **Properties**.

**Regenerating:** edit `make_steam_art.py`, then

```bash
pip install fonttools   # in a venv
python3 branding/steam/make_steam_art.py
```

It needs ImageMagick with librsvg and the Montserrat font (SIL Open Font
License) installed. Text is converted to outlines, so the SVGs render the
same without Montserrat.
