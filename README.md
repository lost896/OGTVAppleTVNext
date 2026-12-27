# OGTV Apple TV Next — v2 Cinema

A rebuilt tvOS experience for the OGTV unified API/resolver. Version 2.0 keeps the existing server contract and adds a GPU-lit cinema layer, a richer Home, a private My List, catalog shelves and playback refinements.

## Cinema layer

- **Metal atmosphere** (`CinemaEffects.swift`): flowing aurora ribbons, drifting light pools, an anamorphic lens streak, floating bokeh dust, subtle interference and film grain. The shader is compiled once per GPU device, cached, and rendered at 50-72% resolution through a transparent `MTKView`, leaving GPU headroom for SwiftUI and video.
- **Artwork palettes**: each poster or backdrop is sampled into a small vivid palette. The atmosphere eases toward the active title's colours as artwork changes.
- **Tasteful controls**: Settings offers Cinematic, Balanced and Off GPU levels. Reduce Motion and scene phase pause or freeze animation automatically. Backgrounds stop rendering while a player, search, settings or nested detail covers them.
- **Ambient mode**: a full-screen drifting gallery of featured artwork with the clock, title facts and automatic backdrop changes. Open it from the wand icon in the Home header; Menu leaves it.

## Experience

- **Home**: auto-rotating featured hero with progress, My List toggle and pager; Continue Watching cards with progress and a remove action; Top 10 ranked Popular shelf; wide theater cards; episode cards; and a My List shelf.
- **Detail**: animated artwork background with a tappable movie gallery, genre line, My List and Trailer actions, a series Continue action, per-episode progress bars and an Up Next card with countdown or manual start.
- **My List**: a device-local shelf persisted in `UserDefaults`. Saving a title stores a compact snapshot so the shelf opens before the server answers.
- **Profiles**: local OGTV profiles can be switched from the Home header or Settings. Watch progress, continue watching, history, My List and search recents stay separate for each profile.
- **Catalog**: visible sort and genre chips (Default, Top rated, 7+, 8+ and the most common genres) in addition to the remote hold-to-filter menu, with pagination, loading and empty states.
- **Search**: a full-screen native tvOS search with larger artwork cards, recent searches, popular suggestions, library results, provider discovery and import progress.
- **Settings**: profile switching, playback and next-episode countdown (3/5/8 seconds), subtitle defaults and size (Standard, Large, Huge), GPU level, background drift, featured rotation and backdrop pace, cache and My List cleanup, plus library and server diagnostics.

## Playback

Playback still uses the native tvOS `AVPlayerViewController`. Progress is saved on pause, every ten seconds, on close and on completion. A fresh resolve is used for every retry and every next episode. English native subtitle tracks take precedence; resolver-provided English WebVTT is rendered as a fallback with the selected subtitle size. Up Next can play automatically or wait for the viewer. Sleep and background interruptions return to Home rather than an expired stream.

## Build

Open `OGTVAppleTVNext.xcodeproj` on a Mac with Xcode and select the `OGTV` scheme (tvOS 17 or newer). The app discovers `_ogtv._tcp` and falls back to the configured API address.

The GitHub Actions workflow runs `swift test` for the Foundation models and compiles the tvOS Simulator target with `xcodebuild`.

See `DEVICE-VERIFICATION.md` for the checks that still require a physical Apple TV and the live server.

The old project remains at `C:\Dev\OGTVAppleTVFixed`; this project is independent so it can be tested without risking the current build.
