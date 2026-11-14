--[[--
Dialogue detection and marking for EPUB content documents.

Pure Lua (LuaJIT / Lua 5.1), no KOReader dependencies, so it can run in a
subprocess and be tested off-device.

Design rules
  * Only text is ever wrapped: <span class="dlgf">...</span> is inserted
    around runs of characters inside a single text node, never around tags.
    The document's structure is therefore untouched and removing every
    inserted span restores the original bytes exactly (this is verified).
  * Detection is conservative: anything ambiguous is left alone.

@module dialogue_engine
--]]

local Engine = { VERSION = "1.0" }

local byte, char, sub, find, lower, gsub = string.byte, string.char, string.sub, string.find, string.lower, string.gsub
local concat, insert = table.concat, table.insert

-- ------------------------------------------------------------------ utf-8
local function utf8_decode(s, i)
    local c = byte(s, i)
    if not c then return nil, i end
    if c < 0x80 then return c, i + 1 end
    if c < 0xE0 then
        local c2 = byte(s, i + 1) or 0x80
        return (c - 0xC0) * 64 + (c2 - 0x80), i + 2
    end
    if c < 0xF0 then
        local c2, c3 = byte(s, i + 1) or 0x80, byte(s, i + 2) or 0x80
        return ((c - 0xE0) * 64 + (c2 - 0x80)) * 64 + (c3 - 0x80), i + 3
    end
    local c2, c3, c4 = byte(s, i + 1) or 0x80, byte(s, i + 2) or 0x80, byte(s, i + 3) or 0x80
    return (((c - 0xF0) * 64 + (c2 - 0x80)) * 64 + (c3 - 0x80)) * 64 + (c4 - 0x80), i + 4
end

local function set(list) local t = {} for _, v in ipairs(list) do t[v] = true end return t end
local function cpset(str)  -- set of code points from a utf-8 string
    local t, i = {}, 1
    while i <= #str do local c; c, i = utf8_decode(str, i); t[c] = true end
    return t
end

local ENT = { nbsp = 160, ldquo = 0x201C, rdquo = 0x201D, lsquo = 0x2018, rsquo = 0x2019, quot = 34, apos = 39,
    amp = 38, lt = 60, gt = 62, mdash = 0x2014, ndash = 0x2013, hellip = 0x2026, laquo = 171, raquo = 187,
    thinsp = 0x2009, ensp = 0x2002, emsp = 0x2003, shy = 173, zwj = 0x200D, zwnj = 0x200C, bdquo = 0x201E,
    sbquo = 0x201A, prime = 0x2032, Prime = 0x2033, eacute = 233, egrave = 232, aacute = 225, agrave = 224,
    iuml = 239, ouml = 246, uuml = 252, auml = 228, ccedil = 231, oelig = 339, aelig = 230, times = 215 }

-- ------------------------------------------------------------ char classes
local SPACE = set{ 32, 9, 10, 13, 160, 0x2002, 0x2003, 0x2009, 0x200A, 0x202F, 0x2028, 0x3000, 0xFEFF, 0x2007, 0x2008 }
local OPEN_CTX = cpset(" \t\n\r([{\226\128\148\226\128\147-/\226\128\156\226\128\152\"'*_>")  -- incl — – “ ‘
for k in pairs(SPACE) do OPEN_CTX[k] = true end
local TERMINAL = cpset(",.!?\226\128\166\226\128\148\226\128\147-;:")                         -- , . ! ? … — – - ; :
local SENT_END = cpset(".!?\226\128\166\226\128\157\226\128\153\")]*")                        -- . ! ? … ” ’ " ) ] *
local LDQ, RDQ, LSQ, RSQ, SDQ, SSQ = 0x201C, 0x201D, 0x2018, 0x2019, 34, 39
local EMDASH, HBAR, ENDASH = 0x2014, 0x2015, 0x2013

local function is_letter(c)
    return c and ((c >= 65 and c <= 90) or (c >= 97 and c <= 122) or (c >= 0xC0 and c <= 0x24F and c ~= 0xD7 and c ~= 0xF7))
end
local function is_alnum(c) return c and (is_letter(c) or (c >= 48 and c <= 57)) end
local function is_space(c) return c and SPACE[c] or false end

-- --------------------------------------------------------------- word lists
local SPEECH = set{
"said","say","says","saying","asked","ask","asks","asking","replied","reply","replies","answered","answer","answers",
"whispered","whisper","whispers","shouted","shout","shouts","yelled","yell","yells","called","calls","cried","cries",
"muttered","mutters","murmured","murmurs","growled","growls","snapped","snaps","added","adds","continued","continues",
"began","begins","told","tells","explained","explains","insisted","insists","admitted","admits","agreed","agrees",
"demanded","demands","suggested","suggests","laughed","laughs","sighed","sighs","hissed","hisses","breathed","breathes",
"barked","barks","grunted","grunts","snarled","snarls","roared","roars","screamed","screams","exclaimed","exclaims",
"announced","announces","declared","declares","offered","offers","protested","protests","repeated","repeats",
"responded","responds","retorted","retorts","stammered","stammers","stuttered","stutters","observed","observes",
"remarked","remarks","noted","notes","interrupted","interrupts","mumbled","mumbles","pleaded","pleads","begged","begs",
"urged","urges","warned","warns","ordered","orders","commanded","commands","gasped","gasps","chuckled","chuckles",
"grumbled","grumbles","sneered","sneers","drawled","drawls","purred","purrs","rasped","rasps","croaked","croaks",
"intoned","intones","chanted","chants","sang","sings","bellowed","bellows","boomed","booms","piped","pipes","quipped",
"quips","joked","jokes","teased","teases","prompted","prompts","ventured","ventures","persisted","persists","conceded",
"concedes","countered","counters","corrected","corrects","confirmed","confirms","whimpered","whimpers","wailed","wails",
"sobbed","sobs","groaned","groans","moaned","moans","spat","spits","shrieked","shrieks","squeaked","squeaks","squealed",
"squeals","blurted","blurts","managed","manages","finished","finishes","concluded","concludes","greeted","greets",
"acknowledged","acknowledges","assured","assures","reminded","reminds","informed","informs","recited","recites",
"mouthed","mouths","grated","grates","gritted","rumbled","rumbles","thundered","thunders","hollered","hollers",
"howled","howls","blustered","blusters","scoffed","scoffs","snorted","snorts","huffed","huffs","smiled","smiles",
"grinned","grins","nodded","nods","shrugged","shrugs","swore","swears","cursed","curses","objected","objects","argued",
"argues","complained","complains","lied","lies","boasted","boasts","bragged","brags","challenged","challenges",
"queried","queries","inquired","inquires","enquired","enquires","wondered","reasoned","reasons","supposed","proposed",
"proposes","predicted","predicts","promised","promises","vowed","vows","threatened","threatens","accused","accuses",
"apologized","apologised","apologizes","apologises","thanked","thanks","pressed","presses","prodded","prods","coaxed",
"coaxes","soothed","soothes","consoled","comforted","cooed","coos","crooned","croons","yelped","yelps","sniffed",
"sniffs","spoke","speaks","speaking","talking","calling","shouting","whispering","yelling","crying","laughing",
"murmuring","asking","answering","replying","adding","continuing","explaining","mused","muses","musing","rejoined",
"rejoins","returned","resumed","pursued","ejaculated","interposed","faltered","proclaimed","proclaims","stated",
"states","pronounced","uttered","utters","hazarded","volunteered","rapped","shot","fired","chorused","chimed"}
local THOUGHT = set{ "thought","thinks","thinking","think","reflected","reflects","realized","realised","realizes",
    "realises","pondered","ponders","considered","considers","imagined","imagines" }
local NOUN_PRE = set{ "a","the","his","her","my","their","our","your","its","this","that","one","sudden","new","same",
    "second","first","last","own","whose","every","no","any" }
local NONSPEECH = set{ "read","reads","reading","written","wrote","writes","titled","entitled","labeled","labelled",
    "marked","inscribed","inscription","sign","signs","words","word","phrase","motto","slogan","caption","headline",
    "note","notes","letter","message","messages","called","named","dubbed","term","terms","poem","song","songs","book",
    "books","story","stories","chapter","label","labels","banner","plaque","printed","spelled","spelt","stamped",
    "engraved","carved","painted","heading","headed","nickname","nicknamed","known","text","texted","email","emailed",
    "screen","display","displayed","flashed","typed","meant","means","meaning","translated","translate","translates",
    "translation","defined","definition","abbreviation","acronym" }
local CONJ = set{ "and","but","then","as","before","when","until","while","that","which","who" }
local FILLER = set{ "himself","herself","myself","themselves","yourself","ourselves","to","aloud","again","silently" }
local ELISIONS = set{ "em","tis","twas","cause","til","till","n","nuff","bout","round","fore","twere","twill","ere",
    "neath","ow","ave","appen","im","er","is","e","ad","ope","ome","ell","ead","scuse","specially","cept","kay","s",
    "ll","d","ve","re","o","nother","twould","cos","coz","gainst","mongst","midst","pon","tween","twixt","ey","alf",
    "eard","old","urt","ouse","ard" }

-- ------------------------------------------------------- structural context
local BLOCK_TAGS = set{ "html","head","body","div","p","section","article","main","aside","nav","header","footer",
    "blockquote","h1","h2","h3","h4","h5","h6","ul","ol","li","dl","dt","dd","table","thead","tbody","tfoot","tr","td",
    "th","caption","figure","figcaption","pre","hr","address","form","fieldset","center","hgroup","details","summary",
    "svg","math","video","audio","object","iframe","canvas","colgroup","col","legend","menu","dir","title" }
local SKIP_TAGS = set{ "head","title","h1","h2","h3","h4","h5","h6","table","thead","tbody","tfoot","tr","td","th",
    "header","footer","nav","aside","figure","figcaption","pre","svg","math","address","caption" }
local RAWTEXT = set{ "script", "style" }
local SKIP_CLASS_SUB = { "epigraph","epigr","poem","poetry","verse","lyric","footnote","endnote","fnote","blockquote",
    "inscription","signature","caption","pullquote","colophon","copyright","dedication","praise","blurb" }
local SKIP_CLASS_EXACT = set{ "review","reviews","toc","title","heading","head","note","notes","quote","quotation","bq",
    "ext","extract","cite","citation","letter","song","sign","attribution","attrib","source","ct","cn","ctitle",
    "chaptertitle","chapter-title","subtitle","sub-title","h1","h2","h3","tocentry","toc-entry","centered-quote",
    "chapnum","chapter-number" }
local SKIP_EPUB_TYPE = set{ "epigraph","footnote","endnote","rearnote","note","toc","landmarks","titlepage",
    "copyright-page","dedication","colophon","bridgehead","pullquote","title","subtitle","halftitlepage","seriespage",
    "imprint","loi","lot","index","glossary" }
local SKIP_DOC_TOKENS = set{ "toc","nav","contents","cover","copyright","copy","title","titlepage","halftitle",
    "dedication","dedi","praise","acclaim","review","reviews","blurb","blurbs","also","alsoby","adcard","ad","ads",
    "colophon","newsletter","signup","imprint","footnote","footnotes","endnote","endnotes","notes","index","glossary",
    "abouttheauthor","aboutauthor","author","bio","acknowledgments","acknowledgements","ack","acknowledg",
    "frontmatter","tp","htp","cop","ded","ata","adc","brand","teaser","promo","backad","nextreads","next","reads","bm",
    "otherbooks","books" }
local KEEP_DOC_TOKENS = set{ "split","chapter","ch","chap","part","text","section","sec","body","prologue","epilogue",
    "interlude","book","story","c","p","xhtml","html" }

function Engine.doc_is_skipped(path)
    local base = lower(path:match("([^/]+)$") or path)
    base = base:gsub("%.x?html?$", ""):gsub("%.xml$", "")
    local toks, any = {}, false
    for t in base:gmatch("[^%-_%.%s%d]+") do toks[t] = true any = true end
    if not any then return false end
    for t in pairs(toks) do if KEEP_DOC_TOKENS[t] then return false end end
    for t in pairs(toks) do if SKIP_DOC_TOKENS[t] then return true end end
    return false
end

local function attr(tagraw, name)
    local v = tagraw:match("%s" .. name .. "%s*=%s*\"([^\"]*)\"") or tagraw:match("%s" .. name .. "%s*=%s*'([^']*)'")
    return v
end

local function class_skip(cls, etype)
    if cls then
        for tok in lower(cls):gmatch("%S+") do
            if SKIP_CLASS_EXACT[tok] then return true end
            for _, s in ipairs(SKIP_CLASS_SUB) do
                if find(tok, s, 1, true) then return true end
            end
        end
    end
    if etype then
        for tok in lower(etype):gmatch("%S+") do if SKIP_EPUB_TYPE[tok] then return true end end
    end
    return false
end

local function class_flags(cls)
    if not cls then return false, false end
    local it, bd = false, false
    for tok in lower(cls):gmatch("%S+") do
        local negated = find(tok, "non", 1, true) or find(tok, "no-", 1, true) or find(tok, "unital", 1, true)
            or find(tok, "unbold", 1, true) or find(tok, "upright", 1, true) or find(tok, "roman", 1, true)
            or find(tok, "normal", 1, true)
        if not negated then
            if find(tok, "ital", 1, true) or tok == "it" or tok == "i" or tok == "em" or tok == "emphasis" then it = true end
            if find(tok, "bold", 1, true) or tok == "b" or tok == "bd" or tok == "strong" then bd = true end
        end
    end
    return it, bd
end

-- ---------------------------------------------------------------- tokenizer
-- Returns array of tokens: { k = "t"|"tag"|"x", raw = string, name, close, selfclose, cls, et }
local function tokenize(s)
    local toks, n, i, len = {}, 0, 1, #s
    while i <= len do
        local lt = find(s, "<", i, true)
        if not lt then
            n = n + 1; toks[n] = { k = "t", raw = sub(s, i) }
            break
        end
        if lt > i then n = n + 1; toks[n] = { k = "t", raw = sub(s, i, lt - 1) } end
        local j
        if sub(s, lt, lt + 3) == "<!--" then
            j = find(s, "-->", lt + 4, true); j = j and j + 2 or len
            n = n + 1; toks[n] = { k = "x", raw = sub(s, lt, j) }
        elseif sub(s, lt, lt + 8) == "<![CDATA[" then
            j = find(s, "]]>", lt + 9, true); j = j and j + 2 or len
            n = n + 1; toks[n] = { k = "x", raw = sub(s, lt, j) }
        elseif sub(s, lt + 1, lt + 1) == "?" or sub(s, lt + 1, lt + 1) == "!" then
            j = find(s, ">", lt + 1, true) or len
            n = n + 1; toks[n] = { k = "x", raw = sub(s, lt, j) }
        else
            -- tag; respect quoted attribute values that may contain '>'
            local k, q = lt + 1, nil
            while k <= len do
                local c = byte(s, k)
                if q then
                    if c == q then q = nil end
                elseif c == 34 or c == 39 then q = c
                elseif c == 62 then break end
                k = k + 1
            end
            j = k
            local raw = sub(s, lt, j)
            local close = sub(raw, 2, 2) == "/"
            local name = raw:match(close and "^</%s*([%w:_%-]+)" or "^<([%w:_%-]+)")
            name = name and lower(name:gsub("^.*:", "")) or ""
            n = n + 1
            toks[n] = { k = "tag", raw = raw, name = name, close = close, selfclose = (not close) and sub(raw, -2) == "/>",
                        cls = (not close) and attr(raw, "class") or nil,
                        et = (not close) and (attr(raw, "epub:type") or attr(raw, "type")) or nil }
        end
        i = j + 1
    end
    return toks
end

-- Decode a text token into units appended to para (cps, tok, rs, re).
local function add_units(para, tokidx, raw)
    local cps, tk, rs, re = para.cps, para.tok, para.rs, para.re
    local n, i, len = #cps, 1, #raw
    while i <= len do
        local c = byte(raw, i)
        local cp, nxt
        if c == 38 then -- '&'
            local semi = find(raw, ";", i + 1, true)
            if semi and semi - i <= 10 then
                local name = sub(raw, i + 1, semi - 1)
                if sub(name, 1, 2) == "#x" or sub(name, 1, 2) == "#X" then cp = tonumber(sub(name, 3), 16)
                elseif sub(name, 1, 1) == "#" then cp = tonumber(sub(name, 2))
                else cp = ENT[name] end
                cp = cp or 0xFFFD
                nxt = semi + 1
            else
                cp, nxt = 38, i + 1
            end
        else
            cp, nxt = utf8_decode(raw, i)
        end
        n = n + 1
        cps[n] = cp; tk[n] = tokidx; rs[n] = i; re[n] = nxt - 1
        i = nxt
    end
end

-- Split a document into paragraphs (maximal runs of text between block tags).
local function paragraphs(toks, docpath)
    local paras, stack, cur = {}, {}, nil
    local raw_skip = nil
    local inline = {}
    local doc_skip = docpath and Engine.doc_is_skipped(docpath) or false
    local bq_chars, all_chars = 0, 0

    local function finish()
        if cur and #cur.cps > 0 then paras[#paras + 1] = cur end
        cur = nil
    end
    for idx = 1, #toks do
        local t = toks[idx]
        if t.k == "tag" then
            local name = t.name
            if raw_skip then
                if t.close and name == raw_skip then raw_skip = nil end
            elseif RAWTEXT[name] then
                if not t.close and not t.selfclose then raw_skip = name end
            elseif BLOCK_TAGS[name] then
                finish()
                if t.close then
                    for k = #stack, 1, -1 do
                        if stack[k].name == name then
                            for _ = #stack, k, -1 do stack[#stack] = nil end
                            break
                        end
                    end
                    inline = {}
                elseif not t.selfclose then
                    local hard = SKIP_TAGS[name] or class_skip(t.cls, t.et)
                    stack[#stack + 1] = { name = name, hard = hard, bq = (name == "blockquote") and not hard }
                end
            else
                -- inline element: track class-based italic/bold for the span flags
                if t.close then
                    for k = #inline, 1, -1 do
                        if inline[k].name == name then
                            for _ = #inline, k, -1 do inline[#inline] = nil end
                            break
                        end
                    end
                elseif not t.selfclose then
                    local it, bd = class_flags(t.cls)
                    inline[#inline + 1] = { name = name, it = it, bd = bd }
                end
            end
        elseif t.k == "t" and not raw_skip then
            if not cur then
                local hard, bq = doc_skip, false
                for _, e in ipairs(stack) do
                    if e.hard then hard = true end
                    if e.bq then bq = true end
                end
                cur = { cps = {}, tok = {}, rs = {}, re = {}, hard = hard, bq = bq }
            end
            local it, bd = false, false
            for _, e in ipairs(inline) do if e.it then it = true end if e.bd then bd = true end end
            t.it, t.bd = it, bd
            local before = #cur.cps
            add_units(cur, idx, t.raw)
            local added = #cur.cps - before
            all_chars = all_chars + added
            if cur.bq then bq_chars = bq_chars + added end
        end
    end
    finish()
    -- Calibre/MOBI conversions use <blockquote> as plain paragraph/page wrappers
    local layout_bq = bq_chars > 0.6 * math.max(all_chars, 1)
    for _, p in ipairs(paras) do
        local nonspace = false
        for k = 1, #p.cps do if not SPACE[p.cps[k]] then nonspace = true break end end
        p.skipped = p.hard or (p.bq and not layout_bq) or not nonspace
    end
    return paras
end

-- --------------------------------------------------------------- conventions
function Engine.new_stats()
    return { para = 0, start_ldq = 0, start_lsq = 0, start_sdq = 0, start_ssq = 0, start_dash = 0, start_guil = 0,
             ldq = 0, lsq = 0, sdq = 0 }
end

function Engine.collect_stats(stats, content, docpath)
    local paras = paragraphs(tokenize(content), docpath)
    for _, p in ipairs(paras) do
        if not p.skipped then
            local cps, k = p.cps, 1
            while k <= #cps and SPACE[cps[k]] do k = k + 1 end
            local c = cps[k]
            if c then
                stats.para = stats.para + 1
                if c == LDQ then stats.start_ldq = stats.start_ldq + 1
                elseif c == LSQ then stats.start_lsq = stats.start_lsq + 1
                elseif c == SDQ then stats.start_sdq = stats.start_sdq + 1
                elseif c == SSQ then stats.start_ssq = stats.start_ssq + 1
                elseif c == EMDASH or c == HBAR or c == ENDASH then stats.start_dash = stats.start_dash + 1
                elseif c == 171 then stats.start_guil = stats.start_guil + 1 end
            end
            for m = 1, #cps do
                local x = cps[m]
                if x == LDQ then stats.ldq = stats.ldq + 1
                elseif x == LSQ then stats.lsq = stats.lsq + 1
                elseif x == SDQ then stats.sdq = stats.sdq + 1 end
            end
        end
    end
end

function Engine.convention(c)
    local starts = { double = c.start_ldq, single = c.start_lsq, straight_double = c.start_sdq, dash = c.start_dash,
                     guillemet = c.start_guil, straight_single = c.start_ssq }
    local best, bv = nil, -1
    for _, k in ipairs{ "double", "single", "straight_double", "dash", "guillemet", "straight_single" } do
        if starts[k] > bv then best, bv = k, starts[k] end
    end
    local total = math.max(c.para, 1)
    if bv < 3 or bv / total < 0.003 then
        if c.ldq >= 20 then best = "double"
        elseif c.lsq >= 20 and c.ldq < 5 then best = "single"
        elseif c.sdq >= 40 and c.ldq < 5 then best = "straight_double"
        else return nil end
    end
    if best == "single" and starts.double > starts.single * 0.6 then best = "double" end
    if best == "dash" or best == "guillemet" then return nil end   -- not supported (English library)
    return best
end

-- ------------------------------------------------------------- quote finding
local function is_opener(t, i, ch)
    if t[i] ~= ch then return false end
    local p, n = t[i - 1], t[i + 1]
    if p and not OPEN_CTX[p] and not SPACE[p] then return false end
    if not n or SPACE[n] then return false end
    return true
end

local function single_elision(t, i)
    local w, k = {}, i + 1
    while k <= #t and k <= i + 11 do
        local c = t[k]
        if c and ((c >= 65 and c <= 90) or (c >= 97 and c <= 122)) then w[#w + 1] = char(c) k = k + 1 else break end
    end
    if #w == 0 then return false end
    local word = lower(concat(w))
    return ELISIONS[word] and not is_letter(t[k]) or false
end

-- returns segs {{s,e}...} (1-based, inclusive of both marks), unclosed_start or nil, problem
local function find_quotes(t, conv)
    local segs, n = {}, #t
    if conv == "double" or conv == "straight_double" then
        local O = conv == "double" and LDQ or SDQ
        local C = conv == "double" and RDQ or SDQ
        local i = 1
        while i <= n do
            if t[i] == O and (conv == "double" or is_opener(t, i, O)) then
                local j, close = i + 1, nil
                while j <= n do
                    if t[j] == C and (conv == "double" or not is_opener(t, j, O)) then close = j break end
                    if conv == "double" and t[j] == O then break end
                    j = j + 1
                end
                if not close then
                    if j <= n then return segs, nil, "reopen" end
                    return segs, i, nil
                end
                segs[#segs + 1] = { i, close }
                i = close + 1
            else
                i = i + 1
            end
        end
        return segs, nil, nil
    elseif conv == "single" or conv == "straight_single" then
        local O, C = LSQ, RSQ
        if conv == "straight_single" then O, C = SSQ, SSQ end
        local i = 1
        while i <= n do
            if t[i] == O and is_opener(t, i, O) and not (single_elision(t, i) and i > 1) then
                local strong, weak = nil, nil
                local j = i + 1
                while j <= n do
                    local ch = t[j]
                    if ch == O and is_opener(t, j, O) and not single_elision(t, j) then break end
                    if ch == C and O == C and is_space(t[j - 1]) then
                        -- straight quote after a space cannot close
                    elseif ch == C then
                        local nx = t[j + 1]
                        if not nx or not is_alnum(nx) then
                            local pv = t[j - 1]
                            if (pv and TERMINAL[pv]) or pv == RDQ or pv == SDQ then strong = j break end
                            if not weak and pv ~= 115 and pv ~= 83 then weak = j
                            elseif not weak and nx and (nx == 44 or nx == 46 or nx == 59 or nx == 58 or nx == 33
                                    or nx == 63 or nx == 41 or nx == EMDASH or nx == ENDASH) then weak = j end
                        end
                    end
                    j = j + 1
                end
                local close = strong or weak
                if not close then
                    if j > n then
                        if single_elision(t, i) then
                            i = i + 1
                        else
                            return segs, i, nil
                        end
                    else
                        i = j
                    end
                else
                    segs[#segs + 1] = { i, close }
                    i = close + 1
                end
            else
                i = i + 1
            end
        end
        return segs, nil, nil
    end
    return segs, nil, nil
end

-- --------------------------------------------------------------- classifier
local function words(t, a, b)   -- lower-cased words of t[a..b]
    local out, cur = {}, nil
    for k = a, b do
        local c = t[k]
        local inword = is_letter(c) or (cur and (c == 39 or c == RSQ or c == 45))
        if inword then
            cur = cur or {}
            if c >= 65 and c <= 90 then c = c + 32 end
            if c < 128 then cur[#cur + 1] = char(c) else cur[#cur + 1] = "?" end
        elseif cur then
            out[#out + 1] = concat(cur); cur = nil
        end
    end
    if cur then out[#out + 1] = concat(cur) end
    for k = 1, #out do out[k] = out[k]:gsub("['%-]+$", ""):gsub("^['%-]+", "") end
    return out
end

local function last_nonspace(t, a, b)  -- index of last char in [a,b] not in strip set
    for k = b, a, -1 do
        local c = t[k]
        if not SPACE[c] then return k end
    end
    return nil
end

local function any_in(list, setv, from, to)
    for k = math.max(from, 1), math.min(to, #list) do if setv[list[k]] then return true end end
    return false
end

local function classify(t, s, e, prev)
    local inner_a, inner_b = s + 1, e - 1
    local wds = words(t, inner_a, inner_b)
    local bl = last_nonspace(t, 1, s - 1)
    local starts_para = true
    for k = 1, s - 1 do
        local c = t[k]
        if not SPACE[c] and c ~= 42 and c ~= 95 then starts_para = false break end
    end
    local sentence_start = starts_para or (bl and SENT_END[t[bl]]) or false
    -- clause before the opener
    local clause_a = 1
    if not sentence_start then
        for k = s - 2, 1, -1 do
            local c = t[k]
            if (c == 46 or c == 33 or c == 63 or c == 0x2026) and SPACE[t[k + 1]] then clause_a = k + 1 break end
        end
    end
    local cw = sentence_start and {} or words(t, clause_a, s - 1)
    local nb = #cw
    local il = last_nonspace(t, inner_a, inner_b)
    local last_inner = il and t[il] or nil
    local ends_punct = last_inner and (TERMINAL[last_inner] or last_inner == RSQ or last_inner == RDQ) or false
    if #wds == 0 then
        local alnum = false
        for k = inner_a, inner_b do if is_alnum(t[k]) then alnum = true break end end
        if not alnum then return sentence_start and true or false, "punct-only" end
    end
    local aw = words(t, e + 1, math.min(#t, e + 80))
    local first_after = nil
    for k = e + 1, #t do if not SPACE[t[k]] then first_after = t[k] break end end
    local attrib_possible = last_inner ~= 46 or (first_after and first_after >= 97 and first_after <= 122) or false
    local after_speech = attrib_possible and any_in(aw, SPEECH, 1, 5)
    local after_thought = false
    if attrib_possible and not after_speech then
        for k = 1, math.min(3, #aw) do
            if CONJ[aw[k]] then break end
            if THOUGHT[aw[k]] then after_thought = true break end
        end
    end
    local before_speech = any_in(cw, SPEECH, nb - 2, nb)
    local has_words_cue = false
    for k = math.max(nb - 2, 1), nb do
        local w = cw[k]
        if w == "words" or w == "word" or w == "phrase" then has_words_cue = true end
    end
    local before_cue = any_in(cw, NONSPEECH, nb - 2, nb) and not (has_words_cue and #wds > 4)
    local bchar = bl and t[bl] or nil
    local before_thought = false
    if not before_speech and (bchar == 44 or bchar == 58) then
        local tail_a = math.max(nb - 3, 1)
        for k = nb, tail_a, -1 do
            local w = cw[k]
            if not FILLER[w] then
                if THOUGHT[w] then
                    local pw = cw[k - 1] or ""
                    if not NOUN_PRE[pw] and not pw:match("'s$") then before_thought = true end
                end
                break
            end
        end
    end
    local before_punct = bchar == 44 or bchar == 58 or bchar == EMDASH or bchar == ENDASH
    -- “Quote.” —Author  (epigraph attribution in the same paragraph)
    local after_dash = false
    do
        local k = e + 1
        while k <= #t and SPACE[t[k]] do k = k + 1 end
        if t[k] == EMDASH or t[k] == HBAR then
            k = k + 1
            while k <= #t and SPACE[t[k]] do k = k + 1 end
            if t[k] and t[k] >= 65 and t[k] <= 90 and #aw <= 12 then after_dash = true end
        end
    end
    if after_dash then return false, "epigraph-attribution" end
    if after_thought or before_thought then return false, "thought" end
    if prev and prev[1] == "thought" then
        local gw = words(t, prev[2] + 1, s - 1)
        if #gw <= 8 and any_in(gw, THOUGHT, 1, #gw) then return false, "thought" end
    end
    if before_cue and not before_speech then return false, "written/term cue" end
    if starts_para then return true, "paragraph-initial" end
    if before_speech or after_speech then return true, "attribution" end
    if bchar == 44 and nb > 0 and cw[nb]:match("ed$") and (ends_punct or #wds >= 3) then return true, "attribution" end
    if sentence_start and (ends_punct or #wds >= 3) then return true, "sentence-initial" end
    if before_punct and ends_punct then return true, "punct-context" end
    if ends_punct and #wds >= 3 then return true, "terminal-punct" end
    return false, "scare/term"
end

local OPENER = { double = LDQ, single = LSQ, straight_double = SDQ, straight_single = SSQ }

local function first_nonspace(t)
    for k = 1, #t do if not SPACE[t[k]] then return t[k] end end
end

local function rlen(t)
    return last_nonspace(t, 1, #t) or 0
end

-- returns list of {para, {{s,e},...}} and stats table
local function analyse(paras, conv, stats)
    local out = {}
    local O = OPENER[conv]
    for k, p in ipairs(paras) do
        if not p.skipped then
            local t = p.cps
            local nxt = nil
            for m = k + 1, #paras do if not paras[m].skipped or true then nxt = paras[m] break end end
            local segs, unclosed, problem = find_quotes(t, conv)
            local ranges, prev = {}, nil
            for _, sg in ipairs(segs) do
                local ok, why = classify(t, sg[1], sg[2], prev)
                prev = { why, sg[2] }
                stats.quoted = stats.quoted + 1
                if ok then ranges[#ranges + 1] = { sg[1], sg[2] } else stats.rejected = stats.rejected + 1 end
            end
            -- whole-paragraph quotation followed by a short dash attribution line: epigraph
            if #ranges > 0 and nxt and #segs == 1 and segs[1][1] <= 2 and segs[1][2] >= rlen(t) - 1 then
                local nt = nxt.cps
                local fc = first_nonspace(nt)
                if (fc == EMDASH or fc == HBAR or fc == ENDASH) and #words(nt, 1, #nt) <= 14 then
                    ranges = {}
                    stats.rejected = stats.rejected + 1
                end
            end
            if problem == "reopen" then
                ranges = {}
                stats.ambiguous = stats.ambiguous + 1
            end
            if unclosed then
                if nxt and first_nonspace(nxt.cps) == O and not nxt.skipped then
                    local bw = words(t, 1, unclosed - 1)
                    local nb = #bw
                    if not (any_in(bw, NONSPEECH, nb - 2, nb) and not any_in(bw, SPEECH, nb - 2, nb)) then
                        ranges[#ranges + 1] = { unclosed, rlen(t) }
                        stats.multi = stats.multi + 1
                    end
                else
                    stats.ambiguous = stats.ambiguous + 1
                end
            end
            if #ranges > 0 then
                out[#out + 1] = { p, ranges }
                stats.segments = stats.segments + #ranges
            end
        end
    end
    return out
end

-- -------------------------------------------------------------- marking
local OPEN_TAG = { [0] = '<span class="dlgf">', '<span class="dlgf dlgf-i">', '<span class="dlgf dlgf-b">',
                   '<span class="dlgf dlgf-i dlgf-b">' }
local CLOSE_TAG = "</span>"

--- Process one content document.
-- @return new_content or nil (unchanged), segments
function Engine.process_document(content, conv, docpath, stats)
    if find(content, 'class="dlgf', 1, true) then
        stats.already = (stats.already or 0) + 1
        return nil, 0
    end
    local toks = tokenize(content)
    local paras = paragraphs(toks, docpath)
    local found = analyse(paras, conv, stats)
    if #found == 0 then return nil, 0 end
    -- per token: list of {raw_pos, insert_before(bool), str}
    local inserts = {}
    local spans = 0
    for _, f in ipairs(found) do
        local p, ranges = f[1], f[2]
        local mark = {}
        for _, r in ipairs(ranges) do for k = r[1], r[2] do mark[k] = true end end
        local cps, tk, rs, re = p.cps, p.tok, p.rs, p.re
        local n = #cps
        local k = 1
        while k <= n do
            if mark[k] then
                local tokidx = tk[k]
                local a = k
                while k + 1 <= n and mark[k + 1] and tk[k + 1] == tokidx do k = k + 1 end
                local b = k
                -- skip runs that are only whitespace
                local real = false
                for m = a, b do if not SPACE[cps[m]] then real = true break end end
                if real then
                    local tok = toks[tokidx]
                    local flag = (tok.it and 1 or 0) + (tok.bd and 2 or 0)
                    local lst = inserts[tokidx]
                    if not lst then lst = {} inserts[tokidx] = lst end
                    lst[#lst + 1] = { rs[a], OPEN_TAG[flag], re[b], CLOSE_TAG }
                    spans = spans + 1
                end
            end
            k = k + 1
        end
    end
    local out = {}
    for idx = 1, #toks do
        local tok = toks[idx]
        local lst = inserts[idx]
        if lst then
            table.sort(lst, function(x, y) return x[1] < y[1] end)
            local raw, pos, parts = tok.raw, 1, {}
            for _, ins in ipairs(lst) do
                parts[#parts + 1] = sub(raw, pos, ins[1] - 1)
                parts[#parts + 1] = ins[2]
                parts[#parts + 1] = sub(raw, ins[1], ins[3])
                parts[#parts + 1] = ins[4]
                pos = ins[3] + 1
            end
            parts[#parts + 1] = sub(raw, pos)
            out[idx] = concat(parts)
        else
            out[idx] = tok.raw
        end
    end
    stats.spans = stats.spans + spans
    return concat(out), spans
end

--- Remove spans inserted by this engine (used to verify integrity).
function Engine.strip(content)
    return (gsub(content, '<span class="dlgf[^"]*">([^<]*)</span>', "%1"))
end

function Engine.new_doc_stats()
    return { quoted = 0, rejected = 0, ambiguous = 0, multi = 0, segments = 0, spans = 0 }
end

-- -------------------------------------------------------------- package level
local function url_unescape(s)
    return (s:gsub("%%(%x%x)", function(h) return char(tonumber(h, 16)) end))
end

local function normpath(p)
    local parts = {}
    for seg in p:gmatch("[^/]+") do
        if seg == ".." then parts[#parts] = nil elseif seg ~= "." then parts[#parts + 1] = seg end
    end
    return concat(parts, "/")
end

--- Locate spine content documents.
-- @param read function(path) -> content or nil
-- @return list of doc paths, opf path, or nil, error
function Engine.spine_documents(read)
    local container = read("META-INF/container.xml")
    if not container then return nil, "no META-INF/container.xml" end
    local opf_path = container:match('full%-path%s*=%s*"([^"]+)"') or container:match("full%-path%s*=%s*'([^']+)'")
    if not opf_path then return nil, "no rootfile in container.xml" end
    local opf = read(opf_path)
    if not opf then return nil, "OPF not found: " .. opf_path end
    local opf_dir = opf_path:match("^(.*)/[^/]*$") or ""
    local items = {}
    for tag in opf:gmatch("<[%w]*:?item%s[^>]*>") do
        local id = attr(tag, "id")
        local href = attr(tag, "href")
        local mt = attr(tag, "media%-type") or ""
        local props = attr(tag, "properties") or ""
        if id and href then
            local full = normpath((opf_dir ~= "" and (opf_dir .. "/") or "") .. url_unescape(href:gsub("#.*$", "")))
            items[id] = { path = full, mt = lower(mt), props = props }
        end
    end
    local docs = {}
    for tag in opf:gmatch("<[%w]*:?itemref%s[^>]*>") do
        local idref = attr(tag, "idref")
        local it = idref and items[idref]
        if it and (it.mt == "application/xhtml+xml" or it.mt == "text/html") and not it.props:find("nav", 1, true) then
            docs[#docs + 1] = it.path
        end
    end
    return docs, opf_path
end

--- True if the book has real DRM (encrypted non-font resources).
function Engine.has_drm(read)
    local enc = read("META-INF/encryption.xml")
    if not enc then return false end
    for uri in enc:gmatch("CipherReference[^>]-URI%s*=%s*\"([^\"]+)\"") do
        if not lower(uri):match("%.ttf$") and not lower(uri):match("%.otf$") and not lower(uri):match("%.woff2?$") then
            return true
        end
    end
    return false
end

--- Analyse and mark a whole book.
-- @param read function(path) -> content string or nil
-- @param progress optional function(done, total)
-- @return result table { convention, modified = {path=content}, stats } or nil, error
function Engine.process_book(read, progress)
    if Engine.has_drm(read) then return nil, "DRM-protected book" end
    local docs, opf_or_err = Engine.spine_documents(read)
    if not docs then return nil, opf_or_err end
    local cstats = Engine.new_stats()
    local contents = {}
    for _, d in ipairs(docs) do
        local c = read(d)
        if c then
            if find(c, 'class="dlgf', 1, true) then return nil, "already processed" end
            Engine.collect_stats(cstats, c, d)
        end
    end
    local conv = Engine.convention(cstats)
    if not conv then
        return nil, "no consistent quotation-mark dialogue convention found"
    end
    local stats = Engine.new_doc_stats()
    local modified, nmod = {}, 0
    for i, d in ipairs(docs) do
        local c = read(d)
        if c then
            local new = Engine.process_document(c, conv, d, stats)
            if new then
                if Engine.strip(new) ~= c then
                    return nil, "integrity check failed in " .. d
                end
                modified[d] = new
                nmod = nmod + 1
            end
        end
        if progress then progress(i, #docs) end
    end
    if nmod == 0 then return nil, "no passages confidently classified as dialogue" end
    return { convention = conv, modified = modified, stats = stats, documents = nmod, counts = cstats }
end

return Engine
