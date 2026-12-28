# Manga Reader

## Goal
Read manga and books on Mac, iPhone and iPad. Start with an empty library, import a book or search for a series, then pick up at the last page.

## Status
The public Mac and phone targets compile. All 26 core tests pass. In a fresh Mac sandbox the featured cover appeared in the first capture. Blue Lock showed 459 entries, including 372 chapters and 87 other entries, on the folded iPhone Duo simulator. Version 1.1.1 packages both fixes. Release archives use the public reader only. The universal Mac build passed notarization and Gatekeeper. iOS requires signing.

## Decisions
The first four artwork URLs take priority. On Mac, the first trending shelf can appear before the other shelves arrive. The heading counts all displayed rows, with a breakdown for mixed lists. The library and progress stay on this device. The selected catalog can show chapters while other catalogs resolve. The series page prepares the next reading position without recording a page turn. Files already downloaded and restored reading sessions take priority. The iOS archive requires personal signing.

## Parked
Measure cold open and resume on real devices with slow sources. Capture a new chapter and a two-page spread on the same title for the Mac and phone demo.
