# Changelog

## v0.3.2 - 2026-12-20

### Bug Fixes

- Replace Unicode symbols in website buttons and links with inline vector SVGs

## v0.3.1 - 2026-12-15

### Bug Fixes

- Resolve timestamps from remote annotated tags
- Verify signed launcher in tagged releases
- Normalize synthetic tag fixture on macOS
- Show the release and deployment time together

## v0.3.0 - 2026-12-15

### Bug Fixes

- Close failed streams and confirm rendered video output
- Clarify Mac runtime requirements on Downloads
- Map active displays to capture selectors
- Roll back interrupted macOS upgrades
- Preserve permissions during upgrades
- Omit unused FFmpeg postprocessing library
- Test pipe-only media runtime and cache builds
- Use blocking accepted sockets on macOS
- Sign and verify the Finder app bundle

### Features

- Authenticate sessions, pace capture and report decoder health
- Use one navigation bar and native scrolling for product pages
- Add a localized Ubuntu Sans desktop dashboard
- Install the Rust host on Intel and Apple Silicon Macs
- Feature Linux and Mac streaming to Meta Quest
- Bundle the Intel runtime and install a Finder app
- Stream secondary macOS displays

### Tests

- Verify platform selection and repeat installation
- Isolate the Debian package fixture
- Cover bundled Intel runtime
- Tolerate deadline peer closure on macOS

## v0.2.1 - 2026-12-15

### Bug Fixes

- Align responsive navigation and show desktop tabs directly
- Link the experimental Apple Silicon download

## v0.2.0 - 2026-12-15

### Bug Fixes

- Build the preview against Homebrew FFmpeg 7
- Preserve menu input above package downloads
- Validate host binaries on the current macOS runner
- Ship the Linux daemon and its desktop runtime dependencies

### Features

- Support wired Quest sessions and independent monitor windows
- Route product tabs and distribute Linux and Quest downloads

### Previously integrated changes

### 🚀 Features

- *(landing_page)* Created a flutter project web for landing page
- *(landing_page)* Adjusted logos icon
- *(streaming)* Refine host and receiver streaming session and packaging
- *(page)* Align landing page with Asodya design, add theme switch, i18n, and prod deploy
- *(page)* Refine spatial design, use official Asodya icon, and integrate Meta Quest 3S assets

### 🐛 Bug Fixes

- *(ui)* Fixed host error

### ⚙️ Miscellaneous Tasks

- *(deploy)* Implemented install process
- *(deploy)* Implemented install process for .deb
- *(deploy)* Implemented install process for curl
- *(deploy)* Implemented install process for curl to query on main
- *(deploy)* Implemented install process for curl to query on main
- *(deploy)* Implemented open two screen
- *(web)* Remove custom loading shell from index.html
- Update CHANGELOG.md
## [0.0.1] - 2026-02-07

### 🚀 Features

- *(stream)* Fixed some minimal bugs for x11 capture and encode h264
- *(stream)* Initial test run sucessful
- *(stream)* Initial android app started
- *(stream)* Port and host changed
- *(ui)* Fullscreen stream with overlay controls
- *(stream)* Depacketize PRLX UDP frames
- *(ui)* Improved the design of the ui
- *(ui)* Improved the design of the ui 2
- *(ui)* Adjusted the size of the qr code

### 🐛 Bug Fixes

- *(ui)* Drop rememberSaveable dependency
- *(stream)* Log receiver errors with metadata
- *(ui)* Remove unsupported keyboard options
- *(stream)* Wait for render surface before streaming
- *(stream)* Create surface while connecting
- *(borrow)* Fixed a borrow error
- *(ui)* Added some debug message on ui for debug
- *(ui)* Fixed the streaming not starting
- *(ui)* Fixed the streaming not starting
- *(btn)* Import error

### ⚙️ Miscellaneous Tasks

- *(env)* Created the initial rust env for development
- *(env)* Adjusted the initial rust env for development
