# Manga Reader

## Goal
Read manga and books on Mac, iPhone and iPad. Start with an empty library, import a book or search for a series, then pick up at the last page.

## Status
Version 1.1 compiles for Mac and iOS. The 24 core tests cover local library isolation, merging, downloads, page layout and preloading. Physical device interaction and performance with live providers still need verification.

## Decisions
The library and progress stay on this device. The selected catalog can show chapters while other catalogs resolve. The series page prepares the next reading position without recording a page turn. Files already downloaded and restored reading sessions take priority. The iOS archive requires personal signing.

## Parked
Measure cold open and resume on real devices with slow sources. Capture a new chapter and a two-page spread on the same title for the Mac and phone demo.
