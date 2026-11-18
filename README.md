# Folio — Native iOS Calibre Ebook Reader (SwiftUI)

Folio is a zero-dependency native iOS 17+ ebook reader written in Swift 6 and SwiftUI for connecting to a Calibre Content Server, downloading EPUBs locally, and reading offline with persistent progress.

## Key Capabilities

- **Automatic Calibre Detection & Connection**: Uses `NWPathMonitor` and `NWBrowser` (`_calibre._tcp` Bonjour discovery) plus an automatic `/ajax/library-info` heartbeat probe to detect and connect automatically whenever your Calibre server is running.
- **Digest & Basic Authentication**: Handles Calibre's default HTTP Digest Authentication (`NSURLAuthenticationMethodHTTPDigest`) and HTTP Basic Auth via `URLSessionTaskDelegate`, storing credentials in the iOS Keychain (`Security`).
- **Offline EPUB Storage & Progress Sync**: Downloads `.epub` files and cover art into `Application Support/` and persists chapter/character-offset progress and bookmarks with `SwiftData`.
- **Zero-Dependency EPUB Unpacker & CoreText Paginator**: Unpacks EPUB ZIP archives via Apple's native `Compression` (`COMPRESSION_ZLIB`) and `XMLParser` frameworks, slicing chapters into exact screen-sized pages with `CTFramesetter`.
- **Swipe Left & Right Page Turning**: Wraps `UIPageViewController` for native ProMotion horizontal swipe gestures alongside Light/Dark mode, 5 reading palettes, 5 typefaces, font sizing, line spacing, margins, and brightness controls.

## Opening in Xcode

1. **With XcodeGen (fastest)**:
   ```bash
   cd ios-swift/FolioCalibre
   xcodegen generate
   open FolioCalibre.xcodeproj
   ```
2. **Manual Xcode Target**:
   - In Xcode, choose **File → New → Project → iOS → App** (Interface: **SwiftUI**, Storage: **SwiftData**).
   - Drag the `Models`, `Networking`, `Reader`, `Views`, `FolioApp.swift`, and `Info.plist` keys (`NSLocalNetworkUsageDescription`, `NSBonjourServices`, `NSAllowsLocalNetworking`) into your target and press **Cmd + R**.
