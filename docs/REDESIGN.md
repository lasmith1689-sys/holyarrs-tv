# Afterglow redesign (Luke, 29 Nov 2026)

The mockups are in `docs/redesign/` (Apple TV at 1920x1080, iPhone at 402x874 points). They use sample data. Team
names, channels and times are placeholders, and coloured blocks stand in for TMDB art.

## Phase 1: the look (branch `afterglow-look`, done)

- **Palette, taken from the icon** (`Theme` in `Sources/Components.swift`):

  | Colour | Hex | Use |
  |---|---|---|
  | Petrol | `#04161C` | Background (the icon's darkest ray) |
  | Petrol surface | `#0E3340` | Cards, rows, guide cells |
  | Cream | `#F7E7C8` | Text, selected tab (the play button) |
  | Gold | `#F5A30F` | Main buttons, progress bars, selection |
  | Orange | `#DA4C01` | Live, the shared stream in use, the focus glow |
  | Aqua | `#3DB3A5` | Ready, In library, on the PC, away |
  | Kraft | `#F7C67F` | Wordmark (the icon's paper) |

- **Liquid Glass goes on controls only:** buttons, pills, panels over the picture, sheets and alerts. Posters, cards and
  rows stay solid, because Apple's HIG (Materials) says "Don't use Liquid Glass in the content layer".
- **The glass helpers:**
  - `prominentButton()` is gold-tinted glass with petrol text.
  - `glassButton()` is clear glass with cream text. Put it on a container to cover any button inside that has no style
    of its own.
  - `glassPanel(_:)` is for floating pills and panels.

  All three are tvOS/iOS 26 only, with the old frosted or bordered styles as the fallback. That fallback covers
  tvOS/iOS 18, and the Apple TV HD, which tvOS 26 shows without glass.
- **The icon's rays:** `Rays` is drawn faintly behind the top of every page (`Backdrop`), so the glass above it has
  colour to bend.
- **Focus:** a focused poster or card gets a white rim, a glass sheen (`FocusSheen`) and an orange glow.

## Phase 2: screen layouts (needs no change on the PC)

Apple TV first. iPhone gets the same screens, scaled, unless something below says otherwise.

1. **Home (tv-01, phone-10)**
   - The hero picks what matters, in this order:
     1. One of your teams live now (`/tv/sports`)
     2. A new episode of a show you follow, just arrived
     3. A film whose 4K warm-up is ready (Phase 3)
     4. Trending, as today
   - A glass pill shows who has the live stream when another screen is using it: "Live stream: Basement · NFL
     RedZone", from `rtx.otherStream()` (GET `/tv/active`). Show it on Home and on Live.
   - The hero's Watch button says what it will stop ("Watching here stops NFL RedZone in the Basement").
2. **Ask first before taking the live stream (tv-08).** Before any live channel, game or On Demand starts, if another
   screen has the stream, show a glass alert: "<what> is on in <place>". The text says the house gets one live stream
   at a time, with the buttons **Watch here** and **Not now**. This already exists for On Demand from Continue
   Watching (`ContinueWatching.swift`, `play(_:)`). Reuse it for Live tiles, the Guide, Sports live cards and the hero.
3. **Live, Now (tv-02)**
   - Channel tiles lead with text: the show's name large, its times, a progress bar, and "Next: ..." under the tile.
     The plan's one stream rules out live picture previews, and provider logos are unreliable.
   - The tile of the channel playing on another screen gets an orange rim and a room tag ("BASEMENT").
4. **Guide (tv-03)**
   - A strip at the top shows the focused show: channel, name, times, feeds, and **Watch**, plus **Record** for games
     the PC can record.
   - Favourites come first.
5. **Sports (tv-04)**
   - A "No scores, ever" tag beside the title.
   - An unwatched replay or recording shows no length on its card. Apple's player still shows the length once it
     plays; that can't be hidden.
   - A recording that's set up gets a "REC" tag.
6. **Movies and TV Shows (tv-05)**
   - An "Arriving" strip at the top lists downloads in progress, each with progress and its finish time, or Queued.
   - Badges: `4K UPSCALE` (1080p file), `4K`, `NEW`, `WATCHED`.
7. **Title page (tv-06)**
   - For PC films, a line under Play: "4K starts in about 15 seconds, up to 4 minutes if the PC is busy" (from
     `Recovery.slowLine`).
   - "In library" or "On the PC" in aqua (done in Phase 1).
8. **Player, swipe-down panel (tv-09)**
   - Add a **Channels** tab to the Apple TV player's info panel (`customInfoViewControllers`) listing your channels
     with now and next. Picking one tunes through the PC's existing path.
   - Nothing is drawn over the picture unless the viewer opens it. Other feeds, Record and Play outside stay in the
     transport bar menu.
9. **iPhone Play on (phone-11).** One sheet replaces the separate AirPlay and Cast buttons. It lists:
   - this iPhone
   - each Apple TV with the quality it really shows (the workout room's Apple TV HD shows 1080p)
   - Outdoor TV (the PC casts)
   - Download, with its size

   Leave out "starts now at 1080p" for this iPhone until Phase 3 checks it on the PC.
10. **iPhone Away (phone-12).** What's on this iPhone comes first, with sizes. A game being downloaded shows a
    percentage, not a size, because the size hints at its length. Then what streams from the PC at 1080p.

## Phase 3: needs the PC (rtx-upscale-stream) changed first

- **Warm-up you can leave (tv-07).** After Play on a 4K film:
  - Show the warm-up screen; its ray fan lights up as the upscale progresses.
  - "Keep browsing" leaves it running, and a banner says "<film> is ready in 4K · Play".
  - Today, Back stops a start in progress. The PC has to keep upscaling with no player attached, and stop after a few
    minutes if nobody plays.
- **Start now in 1080p, switch to 4K when ready.** Check that the PC can serve the 1080p file stream (the away stream)
  alongside a 4K job, and at home.
- **iPhone at home plays the 1080p stream from the file.** It starts at once and leaves the 4K upscaler free. This
  needs the same check.

## Rules carried over

- No scores, anywhere.
- Nothing over a playing picture unless the viewer asks for it.
- No upload to TestFlight without a green Screen check on the same commit.
