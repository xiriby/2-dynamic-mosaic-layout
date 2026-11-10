# musicreader.koplugin

A small KOReader plugin for **chapter-specific background music**.

It reads a plain-text mapping from the device **Music** folder, detects the current KOReader table-of-contents entry, starts that chapter's track automatically when the book opens, loops it continuously, and changes track when you enter another mapped chapter.

## What this version does

- Looks for `/storage/emulated/0/Music/<Book Name>.music.txt` on Android/BOOX.
- Also recognizes the common Android Music aliases `/sdcard/Music/` and `/mnt/sdcard/Music/` when present.
- Starts music automatically after KOReader restores the saved reading position.
- Detects chapters using KOReader's ToC and uses an EPUB xpointer when available, so font-size/reflow changes do not break chapter detection.
- Watches both `PageUpdate` and `PosUpdate`, covering paged and rolling EPUB navigation.
- Maps by either **ToC index** or **chapter title**.
- Keeps a track playing when two consecutive chapters use the same audio file.
- Stops the previous track when the new chapter has no mapping.
- Loops natively with Android `MediaPlayer.setLooping(true)` for seamless repetition.
- Uses KOReader's Android JNI bridge directly; **no DEX, helper APK, shell audio player, or copied audiobook plugin is required**.

At the moment, actual playback is implemented for **Android KOReader** (including BOOX-style Android e-readers). Other KOReader platforms still load the plugin and mapping but do not play audio.

## Install

Copy the folder as:

```text
/sdcard/koreader/plugins/musicreader.koplugin/
```

Restart KOReader.

## Mapping a book

If the book is:

```text
/Books/The Book of the Long Sun 1 - Nightside the Long Sun by Gene Wolfe.epub
```

put its mapping file in the device Music folder:

```text
/storage/emulated/0/Music/The Book of the Long Sun 1 - Nightside the Long Sun by Gene Wolfe.music.txt
```

The mapping filename is the book filename with its extension removed and `.music.txt` appended.

### Option 1: ToC index

```text
1 = LongSun/01.mp3
2 = LongSun/02.mp3
3 = LongSun/03.mp3
```

The number is the 1-based entry number in KOReader's table of contents, not necessarily the printed chapter number. Front matter or nested ToC headings can shift these indexes.

### Option 2: chapter title

```text
Nightside = LongSun/nightside.mp3
The Lake of the Long Sun = LongSun/lake.mp3
```

Title matching is case-insensitive and ignores whitespace at the beginning/end.

You can mix the two styles. A numeric ToC-index mapping takes priority over a title mapping if both match the current entry.

### Paths

Relative track paths are resolved relative to the **Music folder containing the mapping file**. For example:

```text
1 = LongSun/01.mp3
```

means:

```text
/storage/emulated/0/Music/LongSun/01.mp3
```

You can also use a track directly in `Music`:

```text
1 = 01.mp3
```

or an absolute Android path:

```text
1 = /storage/emulated/0/Music/LongSun/01.mp3
```

Blank lines and lines beginning with `#` or `;` are ignored. Paths may be quoted when convenient.

## Menu

**Tools → Chapter Music** contains:

- **Enable chapter music** — session toggle; enabled by default.
- **Reload music mapping for this book** — use after editing the text file while the book is open.
- **Stop music** — stops the current track. It will stay stopped for the rest of that chapter and resume automatically when you enter a different mapped chapter.

## Notes

The plugin intentionally uses KOReader's ToC as the definition of a chapter. This is more reliable than trying to parse headings from rendered text and lets the mapping remain stable across font and layout changes.

The Android backend is intentionally minimal: local file playback, native looping, stop, and cleanup. It does not yet expose volume/fade/crossfade controls.

## Background / sleep behavior

When KOReader loses the foreground (for example, Android Home) or the device
enters sleep/suspend, Chapter Music stops the active MediaPlayer immediately.
If music was playing before the lifecycle pause, it resumes the correct chapter
track when KOReader returns to the foreground. A track stopped manually with
**Stop music** stays stopped.

