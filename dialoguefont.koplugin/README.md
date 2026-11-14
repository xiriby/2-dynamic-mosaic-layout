# Dialogue font: KOReader plugin

<div dir="rtl">

## עברית

התוסף מציג דיאלוג (דיבור ישיר) בגופן לבחירתך, כך שאפשר להבחין במבט אחד בין שיחה לבין הקריינות.

### התקנה
1. העתק את התיקייה `dialoguefont.koplugin` לתיקייה `koreader/plugins/` במכשיר.
   - ב-Kobo זו בדרך כלל `.adds/koreader/plugins/`.
   - ב-Kindle זו בדרך כלל `koreader/plugins/`.
2. הפעל מחדש את KOReader.

### שימוש
- בתוך ספר: תפריט עליון ← לשונית העימוד (Typeset) ← **Dialogue font**.
  - **סמן דיאלוג בספר הזה**: סריקה חד־פעמית, בדרך כלל כמה שניות, ולספרים גדולים מאוד עד כדקה. אפשר לבטל בהקשה.
  - **גופן**: בחר כל גופן שמותקן ב-KOReader. ההחלפה מיידית ותקפה לכל הספרים.
  - **הצג דיאלוג בגופן נפרד**: מתג כללי להפעלה וכיבוי. אפשר לשייך אותו גם למחווה (Gesture).
  - **שחזר את הספר המקורי**: מחזיר את הקובץ המקורי מהגיבוי.
- בדפדפן הקבצים: תפריט Tools ← **Dialogue font** ← **סמן דיאלוג בכל קובצי ה-EPUB בתיקייה**. ספרים שכבר סומנו מדולגים.
- ספרים שעובדו בתוכנה במחשב מזוהים אוטומטית, והגופן שבחרת חל גם עליהם (אפשר לכבות זאת בהגדרות).

### מה קורה לקובץ
- נוספים רק סימונים סביב טקסט הדיאלוג. מבנה הספר והטקסט עצמו לא משתנים.
- כל ספר נבדק מול המקור לפני שהוא מחליף אותו.
- המקור נשמר כגיבוי בתיקייה `koreader/dialoguefont/originals`.
- לא נוספים גופנים לספר. הגופן מוחל בזמן התצוגה.

### חשוב לדעת
- **הגדרות נדרשות ב-KOReader:** Style tweaks פעיל, Embedded style פעיל.
- **סימון שמגיע מאוחר יותר עלול להזיז מעט סימונים קיימים.** אם בספר כבר יש הדגשות או הערות, מיקומן עלול לזוז מעט, והתוסף מזהיר על כך לפני הסימון.
- **סנכרון התקדמות (Progress sync)** מזהה ספר לפי תוכן הקובץ. אחרי סימון, הסנכרון עשוי לזהות את הספר כספר חדש.
- **מיקום קובצי ההגדרות.** אם בחרת לשמור את הגדרות הספרים לפי "hash" ולא ליד הספר, מיקום הקריאה עלול להתאפס אחרי הסימון. ההגדרה הרגילה, ליד הספר, לא מושפעת.
- **מוסכמות מירכאות.** התוסף מזהה מירכאות כפולות “...”, בודדות ‘...’ ו-"ישרות". דיאלוג שמסומן בקווים מפרידים (—) אינו נתמך.
- **בדיקות.** התוסף נכתב מול קוד המקור של KOReader ונבדק על ספרים אמיתיים, אבל לא הורץ בתוך KOReader עצמו. נסה קודם על ספר אחד.

</div>

## English

Shows spoken dialogue in a font of your choice.

### Install
Copy the `dialoguefont.koplugin` folder into KOReader's `plugins` folder:
- Kobo: usually `.adds/koreader/plugins/`
- Kindle: usually `koreader/plugins/`

Then restart KOReader.

### Use
- **In a book:** top menu → Typeset tab → **Dialogue font**.
  - **Mark dialogue in this book** is a one-time scan. It runs in the background and can be cancelled.
  - **Font** picks any font installed in KOReader. The change applies instantly to every book.
  - **Show dialogue in its own font** turns the effect on or off globally. It is also available as a gesture action.
  - **Restore original book** puts the backed-up original file back.
- **In the file browser:** Tools → **Dialogue font** → **Mark dialogue in all EPUBs in this folder**. Books that are already marked are skipped.
- Books processed by the desktop pipeline (`span.dialogue-font`) are recognised automatically.

### How it works
1. The engine (`dialogue_engine.lua`) parses each spine document, finds the book's quote convention and classifies every quotation.
   - It distinguishes speech from thoughts, written text, terms, scare quotes and epigraphs.
   - It wraps spoken text in `<span class="dlgf">`, but only around text, never around tags, so the document's structure is untouched.
2. `epub_io.lua` writes a new package with `mimetype` first and stored uncompressed, then re-opens it and verifies it:
   - removing the spans must give back each original chapter byte-for-byte;
   - every other file must be unchanged.

   Only then does the new package replace the book. The original is moved to `koreader/dialoguefont/originals/`.
3. `main.lua` appends the dialogue CSS to KOReader's style-tweak CSS (via `ReaderStyleTweak:getCssText`), so changing the font restyles the book immediately without rewriting it.
4. Words that were italic or bold through a class rather than `<em>` or `<b>` are flagged (`dlgf-i`, `dlgf-b`), so they stay italic or bold in the new font.

### Requirements and limitations
- **KOReader version:** a recent release. The plugin uses `ffi/archiver` and `ReaderUI:reloadDocument(after_close, seamless, after_open)`.
- **KOReader settings:** Style tweaks on, Embedded style on.
- **Existing highlights:** in books that already have highlights, their positions can shift slightly after marking. The plugin warns before marking.
- **Progress sync:** identifies a book by file content, so a marked book may look like a new book to it.
- **Hash-based sidecar storage:** if book settings are stored by hash, the reading position may reset after marking. The default storage next to the book is not affected.
- **Quote conventions:** English “double”, ‘single’ and straight quotes. Dash-introduced dialogue is not supported.
- **Testing:** written against the current KOReader source and tested on real EPUBs off-device (LuaJIT 2.1, EPUBCheck, browser rendering). It has not been run inside KOReader itself, so try it on one book first.
