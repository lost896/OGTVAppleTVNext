# OGTV Next verification

The automated workflow builds the tvOS simulator target and runs the Foundation policy tests. It cannot prove Siri Remote behavior, provider availability, subtitle dialogue sync, or television appearance.

## On Apple TV

- Movies and Series: scroll several pages; hold Select to sort; the whole catalog should sort and focus should return to the top. Back/Menu returns to the dock; Up restores the saved card.
- Series: open a partly watched show. Start on the first available unfinished episode. Move Left/Right through seasons, Down from a season into episodes, and through completed/locked rows. Completed rows expand in place with Restart. Check cyan focus, not a white system plate.
- Artwork: navigate quickly between titles, and let a detail background change twice. Posters must belong to the correct title; episode focus must not restart the slideshow. Brief server failures should retry without replacing a loaded same-title background with a spinner.
- Resume: exit mid-film/episode and resume from Home. Finished films disappear from the journal, not from the library. Confirm completed films offer Start rather than Continue.
- Playback: pause, seek, finish an episode, cancel Up Next, and resume. Disconnect the API while playing; a failed or prolonged stalled stream should offer Retry. Retry must use a fresh resolve and preserve position.
- Sleep: pause a film or trailer, sleep Apple TV, then wake. Return to Home, not black playback.
- Subtitles: test provider English and fallback English separately. Off must stay off; native and custom subtitle controls must agree. Reopen a title to check its remembered preference. Check actual dialogue sync near the start, middle, and end. File validation alone is not sync verification.

## API diagnostics

The resolve response includes a `diagnostics_url`. Its subtitle section reports source, release/file ID when available, selection version, and whether session timing is frozen. `timing_verified: false` is intentional: selection and structural checks do not prove dialogue alignment.

Metadata repairs and playback probes remain in the separate catalog maintainer. They do not run inside the scraper. A successful probe checks manifest/media availability and subtitle structure, not full-film playback or lip/dialogue synchronization.
