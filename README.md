# GR Transfer

Copies photos from a Ricoh GR to a Mac over USB-C (or Wi-Fi), and develops them on simulated film.
Written in [Blood](https://blood-lang.org), with Objective-C for macOS services and Metal for pixels.

    ./build.sh --install     # builds and copies "GR Transfer.app" to ~/Applications
    blood test               # model, parsing and film physics tests
    tools/fault_tests.sh     # imports from a misbehaving simulated camera and a full disk
    ./release.sh             # signed, notarised DMG (needs a Developer ID certificate)
    packaging/icon/make.sh   # redraws the icon
    GR_LABTEST=1 "build/GR Transfer.app/Contents/MacOS/gr-transfer"   # walks the Film Lab, saves /tmp/gr-lab-*.png
                             # GR_LABTEST=library does the same for the library, on copies in /tmp/gr-roll

## Film Lab

Each pixel goes through the photographic process at 41 wavelengths: light exposes three layers, they develop along
the stock's characteristic curves while holding each other back, the negative is printed onto paper by a balanced
enlarger, and the print is viewed. Halation, dye-cloud grain and development edge effects happen inside the film.

| Part | Where it comes from |
|---|---|
| Colour stocks and papers: sensitivity, dyes, curves | spektrafilm profiles by Andrea Volpato |
| Tri-X, T-Max, HP5, FP4, Delta curves; Multigrade grades | digitised from Kodak and Ilford datasheets (`data/bw.json`) |
| Grain | published RMS, Kodak Vision3 granularity curves, Print Grain Index ratios; each stock's basis is in `data/grain.json data/process.json` |
| Halation distance and strength, inhibitor strengths, Ilford grain | not published anywhere: estimates or conventions |

Cropping and straightening happen before the film stage, so a tight crop enlarges the grain as it would on a real negative.
Exports: full size in Display P3, and Instagram shapes at 1080 px wide in sRGB, cropped to fill or with a border.

Library: favourite photos, take them off the roll (the files stay until you move them to the Trash from Removed), filter by
All, Favourites, Edited or Removed, and see everything in the grid. Marks and looks live in
`~/Library/Application Support/gr-transfer/lab.json`.

Keys: arrows change photo, `.` favourite, Delete remove, G grid, C crop, B original, Z actual size, F full view, Cmd-A select all, Cmd-Z undo, Cmd-E export,
Cmd-1 and Cmd-2 switch halves. Double-click a control's name to reset it.

`resources/films.json` is built by `tools/build_films.py`.

Colour film profiles: copyright (c) 2026 Andrea Volpato, <https://github.com/andreavolpato/spektrafilm>, CC BY-SA 4.0
(`resources/FILM_DATA_LICENSE.txt`). `films.json` is a modified form (resampled to 10 nm) under the same licence.

## Film processes

Film exposure, push and pull, scene light, lens filters, bleach bypass, cross-processing, split grade, diffusion, edge burning
and dodge and burn spots all act on the simulated film, chemistry or enlarger, not on the finished picture.
Figures and sources are in `data/process.json`. These parts are estimates because nobody publishes them: slide push contrast,
extra grain per stop of push, diffusion spread, the grain of Verita 200D and Vision3 200T, push for colour films other than
Portra 800 (they borrow its measured change), and cross-processing for films other than Elite II.

`tools/calibrate.py` compares the model with real pictures: `camera FILE.DNG FILE.JPG` measures the camera's own tone curve, and
`film RENDER.jpg SCAN.jpg --chart-render ... --chart-scan ...` compares a render with a scan of real film.
