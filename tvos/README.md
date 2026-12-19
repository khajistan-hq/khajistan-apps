# Khajistan for Apple TV

Native SwiftUI application for the Khajistan Receiver and Khajistan Transmission, targeting tvOS 17 and later. Open **tvos/KhajistanTV.xcodeproj** in Xcode 26 or newer. The app has no third-party dependencies and uses no keys beyond the public Supabase anon key.

It is drawn in the house style measured from the website, recorded in [`DESIGN.md`](DESIGN.md): the yellow ground and green bands of the day skin, grove at night and smut at dawn and dusk, the system font at the website's weights, and focus drawn as the website's hover, a green plate with yellow text.

## What v1 carries

**The chrome.** The animated pigeon and KHAJISTAN head every screen, with RECEIVER, TRANSMISSION, READING ROOM, PICS/VIDS and ACCOUNT beside them. There is no system tab bar. The App Store build (`KJ_APP_STORE`, set only when archiving for the store) carries RECEIVER, TRANSMISSION, SCREENING ROOM and ACCOUNT (owner, 2026-10-29). PICS/VIDS stays out because part of its feed has never been screened for adult material; CHAT until a server word filter exists; the READING ROOM, and the Bazaar, Madrassa and databases, by the same ruling. The ROOMS door is then the Screening Room itself.

**The skin.** Account offers Automatic, Day, Grove and Smut. Day, Grove and Smut are the names on the website's switch; Automatic follows the sun, as the website does (Day above +6°, Smut between ±6°, Grove below, from the Apple TV's time zone), and is the default. The choice is kept on the Apple TV and applies at once.

**The Receiver.** The front is the region map, drawn from the website's own geometry and colour rules. At its left, Surf with one row of choices (All, TV, Radio), the live count and the "Beyond the atlas" switch; at its right, every region with channels, A to Z, with its live count. The remote walks the list, and the region focused is outlined on the map and carries its plate with the native name and live count (simplified 2026-11-17: no title, no genre row, no picture strip). The switch adds the Islamicate extensions, including the two Indian doors the website keeps behind it. A region opens on its figures and a grid of television, radio and cameras. The lists come from the public files the website's receiver reads: the receiver index, the per-region shards, the denylist, and the off-air and health feeds. Each stream is resolved through `/api/frequency` at tune time and played by AVPlayer, under the status band (KHAJISTAN RECEIVER, BROADCASTING FROM …). A channel change is the website's wing wipe. Surf tunes a live channel at random, drawn by how much each region has live; under the front lie one row of themes (News to Children, names only) and the CCTV shelf; Transmission and the Screening Room each have their own door in the top bar (owner, 2026-11-19), and a region is shelves too, one for each medium it carries. Every card lifts and casts a soft shadow under focus, as the TV app's do (DESIGN.md, Cards and shelves).

**Khajistan Transmission.** A station page shows every channel the month's schedule names (seven since 2026-11-04, Channel 1 · Cinema to Channel 7 · Macabre), the show each is carrying now with its hours, and the next three strips on each, in Pakistan time. Off air, a card says when the channel is back and with what. Channel Up and Down on the remote step through them in number order and go round. The channels are tuned by the station clock, which runs on Pakistan Standard Time, the same clock as the website. Once per launch the player signs on with the wing and the ident, as the website does.

- Tuning joins the programme on air at the point it has reached.
- A handover starts the next programme inside the slot's roster.
- A channel with nothing on shows an off-air state that names when the channel returns.
- The panel carries what is on now, its hours and the show's line, kind, origin, and the custodian and transfer lines, beside the next three strips. In the last minute of a slot a notice names what is up next. When a slot ends the channel moves to the next one, as the website does.
- Playback needs a free account, signed in with email and password. `tv-play` refuses anonymous requests (owner ruling 2026-09-09, recorded in the function's source). INTENT §5 still says Khajistan TV is open with no account; the server decides. Accounts made on the website with a password sign in here. An account that has only ever signed in through emailed links has no password, and no public page on the website sets one.
- Until launch the schedule sits behind the site's preview password, which the app asks for.

**Khajistan Radio.** The mixes are not on the TV (owner, 2026-10-06). They play as programmes on Transmission's music channel (Channel 3 since 2026-11-04), as they do on the website. `Core/Mixes.swift` and `Services/MixesStore.swift` stay, because the iPhone app links them.

**Reading Room.** The website's READING ROOM door (`/reading-room.html`). The shelf is the `reading_room_catalogue()` RPC (the view `rr_catalogue_mv` behind it), paged 1,000 rows at a time and grouped into titles by the passes `reading-room-app.js` runs in `boot()` (absorbed per-issue collections, declared families, title splitting). Languages and shelves come from `data/rr-modules.json`, which needs the preview password. Pages come from the `reading-room-page` edge function with the viewer's token when signed in and the public key otherwise: it is the gate, and its status and body are what the app shows (a page, a sign-in, the members' gate, 451, 404). Live page numbers come from `rr_issue_pages`, rights-held titles from `digital_archive_collections.rights_pending`, custodian lines from `provenance_source`, and content warnings from the `public_warning` pages the site's reader reads. All of it is read-only; nothing here calls `kj_claim_membership`, which links a subscriber row.

**Pics/Vids.** The website's PICS/VIDS door (`/browse-archive.html`, Born Digital Media). It reads the same Supabase view and function the page reads, with the anon key: `pnv_accounts` for the roster of vetted accounts, `pnv_media` for rows of those accounts only (ordered `feed_rank`, then `corpus`, 60 to a page), and `rpc('pnv_facets')` for the summary line. The page is one shelf for each region the roster carries, west to east, each paged on its own as focus nears its end; the one filter above them is the page's Everything / Pictures / Videos, which applies to every shelf. Rows become URLs by `kj-media.js`'s rules (Supabase storage, R2, and Khajistan TV's poster bucket and `tv-play`), tested against that file. The entry notice is the site's, in its words, with its three states. Khajistan TV rows show their poster to anyone; their video needs the same account `tv-play` asks for on the Transmission page, and the viewer opens the sign-in sheet in place.

**The Top Shelf.** While the icon has focus, tvOS shows a carousel the extension in `TopShelf/` draws from live data, in the skin of the sun: the receiver's live count over its map, and what each Transmission channel is carrying now (or, without the schedule, the station's own description). Each slide opens the app at its screen through a `khajistan://` link. When the extension cannot draw a slide, tvOS shows the static masthead. DESIGN.md has the layout and the reasons.

**The Screening Room.** The films of `data/khajistan-tv/vod.json`, read as the website's receiver reads them (`filmChannel()`, `marqueeOffer()`, `broadcastRegionFor()` in `scripts/open-frequencies.js`). They are reached through the Screening Room's own door in the top bar (owner, 2026-11-19), and a region that files films carries them as an **On Demand** shelf, as the site's switch calls it: Indus 11, Persia 19, and the two Spasial programmes, which carry no region, in the Screening Room only. An App Store submission (`KJ_APP_STORE` without `KJ_FRIENDS`) leaves those Spasial tapes, and any other film whose advisory is adults-only or explicit, out of the catalogue (Guideline 1.1.4); Friends TestFlight and device builds keep them. Each card is the poster at its own shape, the title, the offer line the site builds from the film's record (*Rent $N · 48 hours to finish* where the record carries a rent, else *Institutional licence · by inquiry on the film's page* where it carries a licence, else nothing; since the owner took the films off sale on 2026-10-05 no film carries a rent, so 24 show the licence line and 8 show none), and runtime, languages and country where the record has them. A film opens on its public sixty-second preview from Cloudflare Stream; a preview that ends stops there. *Watch the full film* asks the `vod-token` function with the viewer's session, as the site does, and plays the token it mints; a refusal is shown in the site's own words, with a code for the film's own page (`/film/<handle>`), where a film is rented or licensed. `vod.json` is in `LAUNCH_RESTRICTED` in `_worker.js`, before launch and after it. When it refuses, the app reads `vod-public.json`, the same films reduced to the shelf and the public preview (no stream uid, price or rights note), which the gate opens when the site launches (owner, 2026-10-29). Before launch both need the preview password.

**Assets.** The pigeon master GIF is a byte-identical copy of the website's. The channel change is the website's own wing wipe, hard cut, with only the sound fading out and in (see DESIGN.md, Motion). The pigeon is used only where the owner's ruling of 2026-10-04 allows it: waiting states and changeovers.
**The dancer.** The website's dancer, ported from `kj-scope.js`, dances full screen over the ground to receiver radio and to Khajistan Transmission's sound-only programmes, most of the music channel included, when what is playing carries a beat. He reads the real signal and is never shown on a recitation channel, over a picture, on an HLS carrier or with Reduce Motion on. A live radio mount is played by the app itself so its samples can be read. The rules are in [`DESIGN.md`](DESIGN.md) under The dancer.

**Subtitles and live captions.** One caption view draws all three, as the site's `kj-captions.css` draws its plate: semibold type at 2.7% of the frame, centred, one opaque plate in the skin's caption colours (black on yellow by day, yellow on `#002800` in grove and on `#6E003F` in smut). Each line is laid out on its own direction, so Urdu, Persian and Arabic read right to left. It sits above the strip or the film's panel while that is up and drops when it hides.

- *Khajistan Transmission*: a programme's `subtitle_url` (WebVTT), read through the site's gate as the schedule is, timed to the programme's file, on by default as `video.html` has it.
- *The Screening Room*: the tracks the film's HLS manifest announces, one per language, labelled from `subtitle_languages`, starting on the choice remembered for that film, then the device's language, then English, else none (the receiver's `desiredSubtitle()`). A Subtitles button in the panel cycles them and Off. In the picture-in-picture window AVPlayer draws the chosen track itself.
- *Live captions on receiver television, radio and cameras*: `kj-captions-live.js` on the television. A signed-in, confirmed account; info@ and saad@ uncapped, everyone else ten minutes once, which `request-captions` enforces and the app only reports, in the site's words. Start, a heartbeat inside the 90-second lease, stop on leaving; lines arrive on the realtime subscription to `live_caption_wire` with the site's thirty-second REST read as recovery, English only, and are placed on the media clock with the picture held back. Khajistan's own channels and the films never ask. Rows the site places by HLS fragment number are placed by the clock here, because AVPlayer does not expose fragment numbers.
- *The control* is the last thing in the strip: right lights it, Select turns it over, left lets it go. Focus never leaves the picture: on a real Apple TV, moving focus onto the control as it appeared did not take, so Select fell through and captions could not be turned on (owner, 2026-10-06). Up and down still change channel, and disarm it.

## What it does not carry

- **The Reading Room's region map, search, bookmarks, spreads, downloads and the seeded names.** The shelf is not ranked (rare, then Khajistan-scanned, then the rest), the 24 hand-typed seed names and issue labels are not read, and a title that is only in `magazines-index.json` and not in the catalogue feed is not added. Reading is read-only and signs nothing: membership is whatever the page server answers.

- **Pics/Vids search, the account and hashtag lists, Shuffle and the makers.** Search needs a keyboard, and the lists run to 81 accounts and 300 hashtags. Make a GIF, Make an emoji, Make a sticker and Save to the Wall are browser tools with nowhere to go on a television.
- **Buying a film in the app.** The Screening Room's films are listed and play here (above), but renting, buying and licensing happen on the film's own web page, which the app offers as a code. Apple's in-app-purchase rules for that are the open question in INTENT §6 and `STORE.md`.
- **From the site's captions menu:** the spoken-language picker, "Not this language?" (a vote is a write), "How accurate?" and "Get an hour of captions · $5". The hour is bought on the website.
- **Interstitials and idents.** The station-id audio, the ads and the sign-on ident stay on the website.
- **The rainbow TV bug.** It is not used on the live site and has no ruling for a new surface.
- **Open Sans.** The system font is used.
- **Magic-link sign-in.** The Supabase magic-link email template carries no `{{ .Token }}` code, so a television cannot complete it. Adding that token to the template is a one-line change that would enable "email me a code".

## Source and publish doors

The source is `tvos/` on branch `app/tvos-20261004` of the private `khajistan/khajistan-archive` repository. The local worktree is `/Users/home/CZURImages/filmart/.worktrees/tvos-app`.

Both publish doors leave `tvos/` out of the website. `.gitattributes` marks it `export-ignore`, which covers the `git archive` export that `deploy.sh` publishes, and the rsync in `.github/workflows/deploy-pages.yml` carries `--exclude '/tvos/'`. The app ships nothing to the website.

The INTENT sections cited here are in `INTENT.md` at the filmart root, outside this repository.

## Build and run

Building needs full Xcode 26 or newer with the tvOS simulator runtime. The Command Line Tools alone cannot build the app.

1. Open `tvos/KhajistanTV.xcodeproj` in Xcode.
2. Choose the **KhajistanTV** scheme and an Apple TV simulator.
3. Run with **⌘R**. The simulator needs no paid signing team.
4. Run the UI tests with **⌘U**.

The command-line equivalent, from the repository root:

```sh
xcrun simctl list devices available | grep 'Apple TV'
xcodebuild test -project tvos/KhajistanTV.xcodeproj -scheme KhajistanTV \
  -configuration Debug -destination 'platform=tvOS Simulator,id=<UDID from the list>' \
  -derivedDataPath tvos/.ci/DerivedData CODE_SIGNING_ALLOWED=NO
```

`xcodebuild build` with `-destination 'generic/platform=tvOS Simulator'` builds without running the tests.

### Core tests

```sh
sh tvos/scripts/test-core.sh
```

The script compiles the Foundation-only core and runs its checks:

- The Swift station clock agrees with the website's `kj-station-clock.js` on roughly 500 instants, taken from a fixture that Node generates (`tvos/scripts/station-clock-fixture.mjs`).
- The mixes register (read by the iPhone app) decodes and every mix in it plays; the refusals (hidden, http, localhost, private ranges) and the clock format have negative cases.
- The Pics/Vids URL builders agree with the site's `kj-media.js` on 44 rows, 36 of them real rows of the view, taken from a fixture that Node generates (`tvos/scripts/pnv-media-fixture.mjs`).
- The Reading Room groups the site's feed as the site's own code does: field by field on a checked-in sample (`Tests/Fixtures/rr-sample-*.json`) and, with `KJ_RR_FEED` and `KJ_RR_EXPECTED` set, on the whole 1,481-collection feed (`tvos/scripts/rr-grouping-fixture.mjs` writes the expected cards by running the site's functions). The page server's answers, the access lines and the refusals have negative cases.
- The models decode the real feed files.
- The carrier and auth requests have the expected shapes.
- A skin choice resolves: Automatic follows the sun, Day, Grove and Smut hold at every hour, and an unknown stored value is Automatic.
- What is up next walks the schedule across midnight and stops where the month's grid ends, and the countdown to a slot's end is nil once the slot is over.
- The WebVTT reader takes the site's seven prepared files cue for cue and skips malformed timing; the caption plate matches `kj-captions.css`; live-caption eligibility, the server's refusals in the site's words, the request shapes, the English gate, the 42-character blocks, the clock and the realtime frames each have negative cases.

UI tests that need the schedule run without the preview password: a DEBUG build takes `-kjschedulefile <path>` and reads the month from the checkout's `data/khajistan-tv/`, and opens the Transmission player with no account and no picture. `-kjskin` sets the skin, `-kjhandoverlead` stretches the up-next notice's lead and `-kjsubtitlefile <path>` gives whatever is on air that WebVTT file, Stream programme or not. None of these exist in a Release build.

### Typecheck without Xcode

```sh
sh tvos/scripts/typecheck-catalyst.sh
```

The script typechecks the SwiftUI layer as Mac Catalyst against the UIKit and SwiftUI interfaces in the Command Line Tools SDK, which catches most compile errors before a CI run. It does not build for tvOS. An API that exists on iOS but not on tvOS passes it, and the UI tests are not checked. The script's header lists its two stand-ins.

### Generated files

After adding or removing Swift files, regenerate the Xcode project:

```sh
python3 tvos/scripts/generate-project.py
```

Redraw the app icon from the pigeon mark:

```sh
swift tvos/scripts/make-brand-assets.swift \
  tvos/KhajistanTV/Resources/Assets.xcassets/Pigeon.imageset/pigeon.png \
  tvos/KhajistanTV/Resources/Assets.xcassets
```

The app icon is a two-layer stack: the pigeon on a transparent front layer over a solid house-yellow back layer, at 400×240 (with a 2x) and at the 1280×768 App Store size.

Redraw the two static top shelf images, 1920×720 and 2320×720 (each with a 2x), with the extension's own drawing code; `--slides <dir>` draws the carousel slides from this checkout's data files in all three skins, for review:

```sh
sh tvos/scripts/make-top-shelf.sh
sh tvos/scripts/make-top-shelf.sh --slides /tmp/slides
```

## CI

The **tvOS app** workflow (`.github/workflows/tvos.yml`) runs on a GitHub macOS runner (`macos-26`). It starts on pushes to `main` and `app/tvos-*` and on pull requests that touch `tvos/`, and it can be started by hand. It runs the core tests, boots an Apple TV simulator, builds the app, runs the UI tests, and uploads the `khajistan-tvos-simulator` artifact for 14 days: screenshots exported from the test results, the xcodebuild log, the test result bundle and the unsigned simulator app.

The workflow holds no signing secrets and never deploys the website. A simulator app cannot be installed on a physical Apple TV or uploaded to App Store Connect.

This Mac has no Xcode, so the app is checked here in two ways before CI. `sh tvos/scripts/test-core.sh` runs the core. `sh tvos/scripts/typecheck-catalyst.sh` typechecks the SwiftUI layer as Mac Catalyst against the real UIKit and SwiftUI interfaces in the Command Line Tools SDK, with stand-ins only for `@State` (a macro whose plugin ships with Xcode) and the tvOS-only remote and focus modifiers listed in the script's header; a planted wrong member and a planted missing unwrap were both reported. APIs that exist on iOS but not on tvOS were checked for by name. Neither check builds for tvOS. The first build passed on 2026-10-05, in run 37310699348: Xcode 26.6, an Apple TV 4K (3rd generation) simulator on tvOS 26.5, three UI tests, and no compiler warnings from the app's sources. Its screenshots show the region list, the Indus channel grid, ABN Urdu playing with its attribution line, the Khajistan TV preview-password screen and the Account tab.

## Cost plan (INTENT §6)

- **Apple Developer Program:** US$99 a year. One membership covers iOS and tvOS. It is needed for a physical Apple TV and for the App Store, and is not needed for the simulator or this CI.
- **Xcode:** free. About 12 GB, plus about 4 GB for the tvOS simulator runtime. This Mac had 80 GB free on 2026-10-05.
- **In-app purchase:** none in v1, because broadcast is free (INTENT §5), so Apple's commission does not arise. If the Screening Room ever comes to the television, Apple requires its in-app purchase for digital content, at 15% under the Small Business Program (under US$1M a year) or 30% above. This app does not answer that question.
- **App Review:** Apple says most submissions are reviewed within 24 hours. Allow a few days per cycle. tvOS submissions need the layered icon, the top shelf images, a privacy policy URL and an age rating.
- **CI minutes:** the archive repository is private, so a macOS runner minute counts as 10 included minutes. The repository belongs to the user account `khajistan`; GitHub Free includes 2,000 minutes a month and Pro 3,000, and the CLI token here cannot read which plan the account is on. The iOS workflow's passing run on 2026-09-14 took 8 minutes, which is 80 included minutes, so the Free allowance covers about 25 runs a month across both apps. The default spending limit is US$0, so an exhausted allowance stops runs and bills nothing.
- **Hosting:** streams come from the broadcasters' own servers and Khajistan TV's existing carriers through tv-play, so there is no new hosting line.
- **Not costed here:** the iOS/Android plan of INTENT §6 (push, offline reading, subscriptions) is a different app.

## Owner follow-ups

- Install Xcode on this Mac to run the app in the Apple TV simulator.
- Join the Apple Developer Program when the app should go on a physical Apple TV.
- Add `{{ .Token }}` to the Supabase magic-link email template to allow sign-in by emailed code.
- At launch, the launch switch makes the schedule public and the preview-password step disappears.
