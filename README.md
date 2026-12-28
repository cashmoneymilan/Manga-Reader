# Manga

A native manga and book reader for Mac, iPhone and iPad. Version 1.1.1 prioritizes visible covers and separates chapter counts from extras.

[Download Manga for Mac](https://github.com/cashmoneymilan/Manga-Reader/releases/latest/download/Manga.dmg) · [iPhone and iPad · unsigned](https://github.com/cashmoneymilan/Manga-Reader/releases/latest/download/Manga-iOS-unsigned.ipa) · [All downloads and checksums](https://github.com/cashmoneymilan/Manga-Reader/releases/latest)

## First read

On macOS 15 or later, open the disk image, drag Manga into Applications and launch it. The library starts empty.

* For a book you own, switch to **Books**, choose **Import** and select an EPUB or PDF. Read a few pages and reopen it from the library.
* To read online, search for a title, choose a result, open a chapter and follow the series. For a new series from a single catalog, you can browse its chapters while Manga checks other sources. Opening a series can request the first image or your resume page before you press Read. This does not mark the chapter as read. Only use sources and content you have permission to access.

The app stores your library, downloads and reading progress on each device. Online search, metadata, image requests and chapters go to the relevant third-party services. An online catalog can change, require access or be unavailable. The included adapters make direct requests and may fail when a site requires a browser challenge.

## Build

Use recent Xcode and XcodeGen. Inside either **MangaMac** or **MangaPhone**, run `xcodegen generate` and open the resulting project. Choose the scheme of the same name. Xcode resolves the local MangaCore and BooksCore packages. Select your signing team and a unique bundle identifier for device builds.

Run `swift test --package-path MangaCore` from the repository root to exercise page layout, preloading, downloads, library merging and search.

## Credits

The reader uses [SwiftSoup](Notices/SwiftSoup.txt) and [ZIPFoundation](Notices/ZIPFoundation.txt). Third-party content belongs to its respective owners.

## iPhone download

The iOS 18+ IPA is unsigned. It requires your own signing and provisioning before installation. It has been built and archive-checked, but has not been run on a physical device. The source project is the easiest route for Xcode users.
