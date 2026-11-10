# Book Entities (KOReader plugin) - Phase 1 + 2

Install: copy `bookentities.koplugin/` to `koreader/plugins/`, restart KOReader.
Entities files go in `koreader/Books Dictionaries/` (folder changeable in the plugin menu).

## File name / matching
1. `<book file name without extension>.entities.json` (case-insensitive; `x.kepub.epub` also tries `x`), or
2. any `*.entities.json` whose top-level `"title"` equals the book's metadata title
   (`"title"` must be within the first or last 4 KB of the file).

## Format (chapter-id model)
The file defines its OWN logical chapters. The book's TOC is never used as chapter numbers.
```json
{
  "title": "My Book",
  "chapters": [
    { "id": "prologue", "label": "Prologue", "href": "part0002.xhtml" },
    { "id": "ch01", "label": "Chapter 1", "href": "part0003.xhtml" }
  ],
  "entities": [
    {
      "id": "silk", "name": "Silk", "category": "character",
      "case_sensitive": true, "first_chapter_id": "ch01",
      "aliases": ["Patera Silk", { "text": "John Smith", "from_chapter_id": "ch15" }],
      "definitions": [
        { "from_chapter_id": "ch01", "text": "A young augur." },
        { "from_chapter_id": "ch08", "text": "Known by chapter 8." }
      ]
    }
  ]
}
```
- `chapters`: `order` is optional (default = position in the array) and is the only number used for
  spoiler decisions. Parts / dedications / covers simply are not listed. An interlude can be a chapter.
- References: `from_chapter_id`, `first_chapter_id` (ids). A bare `from_chapter` also works
  (string = chapter id, number = `order`). An unknown id FAILS CLOSED (hidden until reread mode).
- Optional per-entity: `name_from_chapter_id` (the canonical name is itself a spoiler),
  `category_history: [{ "from_chapter_id", "category" }]`, `match_mode`, `case_sensitive` (default true).
- Optional per-definition: `name` (display name valid from that chapter).
- Aliases: string, or `{ "text", "from_chapter_id" }`. Before that chapter the alias does not exist for the reader.
- A bare top-level array `[ ... ]` is accepted too (then only reread mode can show anything).
- Matching is always on whole words ("Silk" never matches "Silken").

## Phase 2 - important
Chapter detection (Phase 3) is not implemented yet, so the reader's position is "unknown" and the plugin
FAILS CLOSED: in normal mode every long-press goes to KOReader's normal dictionary.
To test Phase 2, enable **Book Entities -> Spoiler protection -> Not First Time Read**.

**Important:** Phase 2 does not draw entity colors yet. The color menu is only configuration
for the later highlighting phase. In Phase 2, the expected visible behavior is the Entity Info popup on lookup.

## On-device checklist
Phase 1
1. Menu shows **Book Entities**; **Entity file status** shows counts (incl. Chapters); no file -> "No entities file found".
2. Edit JSON + **Reload entities file** -> counts change. Break the JSON -> warning, normal reading.
3. **Debug logging** on -> `[BookEntities]` lines in the KOReader log. Folder can be changed / reset.
Phase 2 (with Not First Time Read ON, Debug logging ON)
4. Long-press `Silk` -> small popup below the word: name, category, latest definition. Buttons: Translate / Dictionary, Close.
5. Translate / Dictionary -> the normal KOReader dictionary opens (word still selected). Close -> selection cleared.
6. Long-press an unknown word -> normal dictionary immediately (no popup first).
7. Hold + drag over `Silk road` -> normal highlight menu, unchanged. `Silken`, `rose` (when only `Rose` exists) -> normal dictionary.
8. `Silk's` (also with a curly apostrophe) -> popup. Report what the log says for the selected text if not.
9. Turn the plugin off in the menu -> everything behaves as stock KOReader.
10. Vocabulary Builder still records words you look up normally; entities are never added by the popup itself.

## Tests (outside KOReader, plain Lua 5.1)
`cd be_tests && for t in test_phase1 test_model test_matcher test_main_smoke; do lua5.1 $t.lua | tail -1; done`


## Long-press action (Phase 2.5)

Book Entities now registers a real **Book Entities** option in KOReader under
**Settings > Taps and gestures > Long-press on text**. Select it instead of
Translate. Exact entity selections open Entity Info; all non-entity selections
fall back to the normal KOReader translation window. A convenience item named
**Use Book Entities for long-press** is also available in the Book Entities menu.

For the current phase, spoiler-safe lookup still requires **Not First Time Read**
until automatic chapter detection is implemented.


## Phase 4: entity coloring

Entity coloring is now implemented for CRE-based reflowable documents such as EPUB.

- Colors are painted as a temporary ReaderView overlay; no annotation is created.
- The current logical chapter controls spoiler filtering.
- Reread mode makes all known forms eligible immediately.
- Each category can be enabled/disabled and assigned its own KOReader highlight color.
- Entity occurrences inside the displayed chapter heading are intentionally not colored.
- Exact whole-word behavior is preserved: `Silk` is not colored inside `Silken`.
- Only matches on the current page are painted, and screen boxes are cached until the view/page/settings change.


### Phase 4.1 heading fix

KOReader CRE TOC entries normally store their reflowable location in the `page`
field as an XPointer, not necessarily in an `xpointer` field. The heading
exclusion now supports both forms. A character/place/element name that is part
of the current chapter title is not colored in the displayed heading, while
later body occurrences on the same page remain eligible for coloring.


## Phase 5.1: stability fix and introduction styling

This build intentionally returns to the stable Phase 4.1 current-page rendering
path. The experimental Phase 5 adjacent-page/continuous-view scanning was removed:
the plugin never asks CRE for screen boxes belonging to off-screen/neighbor pages.

Safe optimization retained:
- regex search plans are cached by spoiler order and enabled categories;
- current-page screen results remain cached until the page/position changes.

New visual rule:
- character, location, and element entities: every occurrence in the entity's
  `first_chapter_id` is painted as a marker highlight;
- from the following logical chapter onward, occurrences use a colored underline;
- event entities retain marker highlighting;
- chapter-title occurrences remain unstyled;
- reread mode changes spoiler visibility but does not change this visual rule:
  styling still uses the actual current chapter.


## Phase 5.2: thicker returning-entity underline

Returning characters, locations, and elements now use a visibly thicker colored
underline. The plugin paints KOReader's normal underline plus a second line
slightly above it. Introduction-chapter marker highlighting is unchanged.


## Phase 5.3: safe color menu

The color picker no longer uses KOReader's ButtonSelector with colored button
backgrounds. On the target BOOX/KOReader build, opening that widget could crash
the reader.

Colors are now selected through ordinary nested TouchMenu radio items:
Colors -> category -> color.

The actual entity overlay colors, introduction highlighting, and thick returning
underlines are unchanged.


## Phase 5.4: robust entities-file matching

File discovery now tries:
1. exact case-insensitive basename;
2. canonical basename tolerant of Unicode dash/quote variants, NBSP,
   zero-width characters, repeated whitespace, and percent-encoded paths;
3. unique metadata-title match.

Entity file status now shows the actual EPUB filename and the matching method.


## Phase 5.5: robust chapter-title matching

Some EPUBs expose TOC labels such as:

- `Chapter I - The Mainmast`

while the entities file deliberately stores:

- `I - The Mainmast`

These are now treated as the same logical chapter.

If the full normalized label still does not match, Book Entities compares the
unique chapter-title text after removing the leading Roman/Arabic chapter number.
This handles a malformed source TOC numeral without using the raw TOC index as
the logical chapter number. Duplicate title-only matches fail closed.


## Phase 5.6: direction-independent chapter state

Fixed an intermittent styling bug at chapter boundaries.

Book Entities no longer relies on ReaderToc's cached current page when deciding
whether an entity is in its introduction chapter. It resolves the current
logical chapter directly from CRE's live XPointer, with the live document page
as fallback.

The highlight cache key also includes the live locator, preventing style/geometry
from a neighbouring page from being reused after rapid forward/backward turns.

The stable current-page-only rendering path remains unchanged.


## Phase 5.7: deterministic entity search

Fixed the remaining direction-dependent marking bug.

KOReader's CreDocument `findText()` signature accepts a `page` argument, but its
implementation does not forward that argument to crengine. Search therefore
runs relative to CRE's current origin.

Previously Book Entities searched only forward. On the same visible page, CRE's
origin can differ depending on whether the reader arrived from the previous or
next page, producing a different subset of matches.

Phase 5.7:
- searches each entity regex both forward and backward;
- unions/deduplicates the results;
- keeps only XPointer ranges actually belonging to the current CRE page;
- resolves the logical chapter separately for every matched occurrence;
- applies spoiler visibility and introduction-vs-returning style using that
  occurrence's own chapter.

This makes the rendered entity set and style independent of navigation direction.
