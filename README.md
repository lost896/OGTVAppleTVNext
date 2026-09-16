# OGTV Apple TV Next

A rebuilt tvOS experience for the OGTV unified API/resolver.

OGTV Next uses the existing server contract with an independent interface. Home opens on full-screen artwork with a large right-aligned title and a floating navigation dock. The viewing journal uses wide backdrop cards; discovery and the catalog use posters. Movie details sit in the lower third and lead into connected-film timelines and cast portraits. TV details place a season poster deck beside a full-height episode browser. Completed episodes collapse in place and expand to show their synopsis and Restart action. Future episodes use slim locked rows with full release dates.

Playback preserves progress, resumes the recent episode, and offers a cancelable five-second next-episode countdown. English native subtitle tracks take precedence; resolver-provided English WebVTT is rendered as a fallback. Caption visibility, background motion, and slideshow pace are remembered. The Apple TV simulator build is verified by the GitHub Actions workflow; physical remote navigation and subtitle timing must still be exercised against the live server.

Open `OGTVAppleTVNext.xcodeproj` on the Mac and select the `OGTV` scheme. The app continues to discover the local `_ogtv._tcp` service and uses the existing API/resolver endpoints.

The old project remains at `C:\Dev\OGTVAppleTVFixed`; this project is independent so it can be tested without risking the current build.
