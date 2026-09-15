# OGTV Apple TV Next

A rebuilt tvOS experience for the OGTV unified API/resolver.

OGTV Next keeps the existing server contract but replaces the crowded screen composition with a cinematic, calm browsing model: artwork-led Home with slow cancellable Ken Burns motion, shared glass surfaces and focus styling, real API-backed catalogs and search, richer detail pages, season and episode rows with locked future releases, and a shared artwork pipeline with memory/disk caching and in-flight request deduplication.

Open `OGTVAppleTVNext.xcodeproj` on the Mac and select the `OGTV` scheme. The app continues to discover the local `_ogtv._tcp` service and uses the existing API/resolver endpoints.

The old project remains at `C:\Dev\OGTVAppleTVFixed`; this project is independent so it can be tested without risking the current build.
