# OGTV Next verification

The automated workflow builds the tvOS simulator target and runs the Foundation policy tests. It cannot prove Siri Remote behavior, provider availability, subtitle dialogue sync, Metal shader appearance, frame rate or television output. Those checks need a physical Apple TV and the live server.

## On Apple TV

- Home: wait on the featured hero. It should rotate every 15 seconds when rotation is on and no hero control has focus. Check the page dots, Next feature button, Details / My List secondary action, and Continue Watching progress. Hold Select on a Continue Watching card and remove it; the journal updates.
- Popular Today: check the Top 10 ranked shelf. Theater releases should use wide cards and new episodes should show their season/episode label. Open each shelf.
- Hero focus: after closing detail, Back returns focus to the dock. Up from Movies, Series, Collections and My List reopens the saved card. On an empty My List, Up focuses Browse films.
- My List: add a film and a series from their detail screens. Both should appear in the Home shelf and the My List tab with the dock count. Remove one with a long press. Force-quit and reopen: the list persists. Clear My List in Settings and confirm the shelf empties.
- Profiles: open the profile button in the Home header and switch profiles. Confirm Continue Watching, hero resume, My List and search recents change. Play or mark an episode watched under one profile, switch, and confirm it stays out of the other profile's history. Force-quit and reopen: the selected profile and per-profile lists persist. Open Settings and confirm Switch profile opens the picker.
- Movies and Series: scroll several pages; use the Default, Top rated, 7+ and 8+ chips and the genre row. Hold Select on a poster for the quick filter menu. Confirm filters reset cleanly, pagination still loads and focus returns to the first card after a filter applies.
- Series: open a partly watched show. Start on the first available unfinished episode with the left-column Continue action. Move Left/Right through seasons, Down from a season into episodes, and through completed/locked rows. Completed rows expand in place with Restart. Check cyan focus, not a white system plate, and confirm the season poster follows the focused season.
- Movie gallery: on a film with extra backdrops, focus a still and press Select. The background should switch to that still and the ON SCREEN tag should follow it. Press Select again to return to the default backdrop.
- Artwork: navigate quickly between titles, and let a detail background change twice. Posters must belong to the correct title; episode focus must not restart the slideshow. Brief server failures should retry without replacing a loaded same-title background with a spinner.
- GPU effects: open Settings from the dock. Switch between Cinematic, Balanced and Off. Cinematic should show flowing light, a horizontal flare, dust and grain; Balanced should be calmer and lower frame rate; Off should leave static artwork. Toggle background drift. Turn on Reduce Motion in tvOS settings and confirm the atmosphere freezes and hero rotation stops. Confirm effects pause while video, search, settings, a collection match picker or a nested detail is open.
- Ambient mode: open the wand button in the Home header. Confirm backdrops rotate, the clock ticks, Next backdrop advances and Menu exits to the dock. Check that video or audio does not continue underneath.
- Search: open Search from the dock. Confirm it fills the screen and result cards are larger than the catalog cards. Pick a recent or popular suggestion and confirm the query fills and results appear. Search for a missing title, use Search beyond your library and import a result. Check that a library result opens detail and that search closes.
- Resume: exit mid-film/episode and resume from Home. Finished films disappear from the journal, not from the library. Confirm completed films offer Start rather than Continue.
- Playback: pause, seek, finish an episode, cancel Up Next, and resume. Disconnect the API while playing; a failed or prolonged stalled stream should offer Retry. Retry must use a fresh resolve and preserve position.
- Up Next: in Settings set automatic next episode on with 3, 5 and 8 seconds; finish an episode and confirm the countdown matches and the ring fills. Turn automatic next episode off, finish an episode, and confirm the Up Next card waits for Play now. Press Menu to dismiss the card without leaving detail.
- Sleep: pause a film or trailer, sleep Apple TV, then wake. Return to Home, not black playback.
- Subtitles: test provider English and fallback English separately. Off must stay off; native and custom subtitle controls must agree. Change subtitle size to Large and Huge, start a fallback-subtitle session, and confirm the text scales and stays inside the safe area. Reopen a title to check its remembered preference. Check actual dialogue sync near the start, middle, and end. File validation alone is not sync verification.
- Settings data actions: clear the artwork cache and confirm posters reload; clear My List and confirm the result message. Confirm Back returns to the dock. Check the About card shows the live server address and library totals.

## API diagnostics

The resolve response includes a `diagnostics_url`. Its subtitle section reports source, release/file ID when available, selection version, and whether session timing is frozen. `timing_verified: false` is intentional: selection and structural checks do not prove dialogue alignment.

Metadata repairs and playback probes remain in the separate catalog maintainer. They do not run inside the scraper. A successful probe checks manifest/media availability and subtitle structure, not full-film playback or lip/dialogue synchronization.
