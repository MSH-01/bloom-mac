# GR Transfer

Copies photos from a Ricoh GR to a Mac over USB-C (or Wi-Fi), and develops them on simulated film.
Written in [Blood](https://blood-lang.org), with Objective-C for macOS services and Metal for pixels.

    ./build.sh --install     # builds and copies "GR Transfer.app" to ~/Applications
    blood test               # model, parsing and film physics tests
    tools/fault_tests.sh     # imports from a misbehaving simulated camera and a full disk
    ./release.sh             # signed, notarised DMG (needs a Developer ID certificate)
    packaging/icon/make.sh   # redraws the icon
    GR_LABTEST=1 "build/GR Transfer.app/Contents/MacOS/gr-transfer"   # walks the Film Lab over /tmp/gr-roll, saves /tmp/gr-lab-*.png
                             # GR_LABTEST=library does the same for the library, on copies in /tmp/gr-roll
                             # tools/sheet_roll.sh PHOTOS..., then GR_LABTEST=sheets, does it for film borders and contact sheets
                             # GR_LABTEST=loupe walks the Loupe over /tmp/gr-loupe-roll, saves /tmp/gr-loupe-shots and logs timings
                             # GR_LABTEST=shortcuts does the same for the ? panel, with /tmp/gr-keys-roll and /tmp/gr-keys-shots
                             # tools/shelf_roll.py PHOTOS..., then GR_LABTEST=shelf, works the library with clicks, drags and typing
                             # GR_LABTEST=window, on the same roll, turns photos, pulls the edges, opens Import and fills the screen
                             # GR_LABTEST=tone opens Settings and looks at every screen from dark to light
                             # GR_LABTEST=files drops files in, with /tmp/gr-files made by tools/drop_files.sh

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
The Film border lays the whole photo, full size too, on its own film: perforated 35mm for 35mm and half frame, 120 for 6x7,
with the film's name and a frame number (the camera's count within a 36-exposure roll) in the edge print.

Contact sheets put the selected photos, earliest first, on strips of six, up to six strips to a sheet of about A3 at 300 dpi.
Each format gets its own strips. They are saved in "Contact sheets" inside the export folder. A photo that can't be opened
leaves its frame black and is counted in the status bar.

Import is a dialog over the photos (Command-I, or by itself when the camera is plugged in). It closes once everything is copied and
shows what came in; put away earlier, it goes on copying.

The window (after Apple's Aperture): one toolbar of pictures, whose names appear under the pointer. Coloured icons on the left make
projects, albums and light tables (from the selected photos, if there are several) and file or rate what is selected. The joined strip
holds the tools for the photo, or for arranging a light table. The icons on the right choose Browser (small pictures), Split View (the
photo over its filmstrip) or Viewer (the photo alone), and show or hide labels and the inspector, whose tabs are Library, Films, Adjust
and Info. The bar above the small pictures sorts, filters, searches and sizes them. While a photo is dragged, the Library tab comes
forward by itself. Pull the panel's right edge, or the top of the bar over the filmstrip, to resize them; a double-click on either edge
brings back the usual size. The Rotate buttons, or [ and ], turn the selected photos a quarter, crop and all; the files stay as they are.

Opening a photo from the grid, and going back, flies it between the two places (flight.blood); GR_LABTEST=flight films it. With Reduce
Motion on in macOS it switches at once.

Drag photos or folders in from the Finder, or pictures from Photos, onto the window or onto a project, album or light table. They are
copied to Ricoh GR/Added and the originals stay put; one that is already in the library isn't copied twice.

Settings (Command-comma): one slider makes the whole window anything from black to Aperture's light metal. Colours are written for
the middle, the standard dark look, and turned by tone.blood, which keeps every label readable on the way.

Library:

- Projects, folders, albums and smart albums. A photo is in one project and any number of albums. Drag photos onto them, or
  right-click. "Projects for each day" files everything by date, and imports can go straight into a project.
- The Projects view shows a cover for each project; move the pointer across one to leaf through it.
- Ratings of 1 to 5 stars, and rejects, which hide everywhere but Rejected.
- Stacks, by hand or by the seconds between shots, with a pick on top.
- Light tables: a free surface for planning a set or a layout. Drag photos up from the filmstrip, move them, resize them by
  a corner and overlap them. They line up with their neighbours; hold Command to place them freely. Arrange tidies, aligns
  and spaces them, Command-scroll zooms, and Export saves the table as one picture in "Light tables".
- Select several photos and the viewer shows them side by side, up to twelve. Click one to make it current, double-click to see it
  alone, and press S to go back to one at a time. Films and adjustments show on all of them as you change them.
- Info: the camera, lens and settings of the photo on one display, with its stars; caption, keywords and the rest in a form below.
- Compare: one photo stays on the left while the arrows change the other.
- Keywords and captions. Exports carry them, and the stars, as standard IPTC data.
- Search covers names, captions, keywords, projects, albums, films and cameras. Any filter can be kept as a smart album.
- Removed photos stay on disk until you move them to the Trash from Removed.

Nothing here moves or changes a photo file. It all lives in `~/Library/Application Support/gr-transfer/lab.json`.

Zoom: press Z or click a photo. A navigation box at the top right maps the whole photo; it grows under the pointer. Drag its
rectangle to look elsewhere, and click the arrows or drag the number to zoom from 20% to 400%.

Loupe: press the backtick key (or click Loupe) and a lens follows the pointer over the viewer, Compare, light tables, filmstrip and browser, showing
real pixels with the photo's film, crop and straightening. Scroll or `+` and `-` for 50 to 400%, `[` and `]` for the lens size,
Esc to close. Move to a slider and the lens stays on its spot, so you can watch the grain while you adjust it.

Press `?` for a panel of every keyboard shortcut; `?`, Esc or a click closes it.

Double-click a control's name to reset it.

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
