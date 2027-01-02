#!/usr/bin/env python3
"""
Build the compact v2 offline French-English dictionary & verb conjugation
SQLite database (`fr_immersion_dict.sqlite.gz`) for nhook français.

Sources (open-source):
  - Kaikki.org / Wiktextract French subset from English Wiktionary (CC BY-SA 3.0)
    https://kaikki.org/dictionary/French/kaikki.org-dictionary-French.jsonl
  - WikDict French-English TEI XML (derived from Wiktionary, CC BY-SA 3.0)
    https://download.wikdict.com/dictionaries/tei/recommended/fra-eng.tei
  - Verbiste French verb & conjugation templates (GPL v2+)
    https://raw.githubusercontent.com/gauthier-th/conjugation-fr/master/verbs-fr.xml
    https://raw.githubusercontent.com/gauthier-th/conjugation-fr/master/conjugation-fr.xml

v2 storage optimizations vs v1:
  - Stores Verbiste conjugation templates ONCE in `templates` and stores only
    `(lemma, stem, template_id)` per verb in `verbs` (~90% smaller).
  - Interns repeated inflection grammar tags into `grammar_tags`.
  - Stores `display_word = ''` when identical to lowercase `word`.
  - Stores definitions newline-delimited instead of JSON arrays.
  - Uses `WITHOUT ROWID` primary tables + `VACUUM` + `gzip -9`.

Usage:
    python tools/build_french_dict.py --out fr_immersion_dict.sqlite.gz
    python tools/build_french_dict.py --out fr_immersion_dict.sqlite.gz --skip-kaikki
"""

from __future__ import annotations

import argparse
import gzip
import json
import shutil
import sqlite3
import ssl
import tempfile
import urllib.request
import xml.etree.ElementTree as ET
from pathlib import Path

KAIKKI_FR_URL = (
    "https://kaikki.org/dictionary/French/kaikki.org-dictionary-French.jsonl"
)
WIKDICT_URL = "https://download.wikdict.com/dictionaries/tei/recommended/fra-eng.tei"
FREEDICT_FALLBACK_URL = (
    "https://raw.githubusercontent.com/freedict/fd-dictionaries/master/fra-eng/fra-eng.tei"
)
VERBS_URL = "https://raw.githubusercontent.com/gauthier-th/conjugation-fr/master/verbs-fr.xml"
CONJ_URL = "https://raw.githubusercontent.com/gauthier-th/conjugation-fr/master/conjugation-fr.xml"

PERSONS_6 = ["je", "tu", "il/elle", "nous", "vous", "ils/elles"]
PERSONS_IMP = ["tu", "nous", "vous"]
PERSONS_PP = ["masc. sg.", "masc. pl.", "fém. sg.", "fém. pl."]

TENSE_LABELS = {
    ("indicative", "present"): ("Présent", PERSONS_6),
    ("indicative", "imperfect"): ("Imparfait", PERSONS_6),
    ("indicative", "future"): ("Futur simple", PERSONS_6),
    ("indicative", "simple-past"): ("Passé simple", PERSONS_6),
    ("conditional", "present"): ("Conditionnel présent", PERSONS_6),
    ("subjunctive", "present"): ("Subjonctif présent", PERSONS_6),
    ("subjunctive", "imperfect"): ("Subjonctif imparfait", PERSONS_6),
    ("imperative", "imperative-present"): ("Impératif", PERSONS_IMP),
    ("participle", "present-participle"): ("Participe présent", [""]),
    ("participle", "past-participle"): ("Participe passé", PERSONS_PP),
}

POS_MAP = {
    "noun": "n",
    "verb": "v",
    "adj": "adj",
    "adv": "adv",
    "prep": "prep",
    "conj": "conj",
    "pron": "pron",
    "det": "det",
    "intj": "intj",
    "num": "num",
    "name": "prop",
    "phrase": "phr",
}


def _build_ssl_context() -> ssl.SSLContext:
    try:
        import certifi  # type: ignore[import-not-found]

        return ssl.create_default_context(cafile=certifi.where())
    except ImportError:
        pass
    system_ca = Path("/etc/ssl/cert.pem")
    if system_ca.exists():
        return ssl.create_default_context(cafile=str(system_ca))
    return ssl.create_default_context()


_SSL_CONTEXT = _build_ssl_context()


def download_file(url: str, dest: Path) -> None:
    print(f"Downloading {url} ...")
    req = urllib.request.Request(url, headers={"User-Agent": "nhook-francais-dict-builder/2.0"})
    with urllib.request.urlopen(req, timeout=300, context=_SSL_CONTEXT) as resp, open(dest, "wb") as out:
        shutil.copyfileobj(resp, out)
    print(f"  -> {dest.stat().st_size / (1024 * 1024):.2f} MB")


def local_name(tag: str) -> str:
    if "}" in tag:
        return tag.split("}", 1)[1]
    return tag


def _merge_entry(
    entries: dict[str, dict],
    orth: str,
    ipa: str,
    pos: str,
    gender: str,
    defs: list[str],
    max_defs: int = 8,
) -> None:
    if not orth or not defs:
        return
    clean_defs = [d.replace("\n", " ").replace("\r", " ").strip() for d in defs]
    clean_defs = [d for d in clean_defs if d]
    if not clean_defs:
        return

    key = orth.lower()
    existing = entries.get(key)
    if existing is None:
        entries[key] = {
            "word": orth,
            "ipa": ipa,
            "pos": pos,
            "gender": gender,
            "defs": clean_defs[:max_defs],
        }
    else:
        if not existing["ipa"] and ipa:
            existing["ipa"] = ipa
        if not existing["pos"] and pos:
            existing["pos"] = pos
        if not existing["gender"] and gender:
            existing["gender"] = gender
        for d in clean_defs:
            if d not in existing["defs"] and len(existing["defs"]) < max_defs:
                existing["defs"].append(d)


def parse_tei_entries(tei_path: Path, entries: dict[str, dict]) -> int:
    """Stream-parses a TEI dictionary file and merges into `entries`."""
    print(f"Parsing TEI dictionary {tei_path.name} ...")
    before = len(entries)

    for _, elem in ET.iterparse(str(tei_path), events=("end",)):
        if local_name(elem.tag) != "entry":
            continue

        orth = ""
        ipa = ""
        pos = ""
        gender = ""
        defs: list[str] = []

        for child in elem:
            cname = local_name(child.tag)
            if cname == "form":
                for fc in child:
                    fname = local_name(fc.tag)
                    if fname == "orth" and not orth:
                        orth = (fc.text or "").strip()
                    elif fname == "pron" and not ipa:
                        ipa = (fc.text or "").strip()
            elif cname == "gramGrp":
                for gc in child:
                    gname = local_name(gc.tag)
                    if gname == "pos" and not pos:
                        pos = (gc.text or "").strip()
                    elif gname == "gen" and not gender:
                        gender = (gc.text or "").strip()
            elif cname == "sense":
                for sc in child.iter():
                    if local_name(sc.tag) in ("quote", "def"):
                        text = "".join(sc.itertext()).strip()
                        if text and text not in defs:
                            defs.append(text)
                            if len(defs) >= 8:
                                break

        elem.clear()
        _merge_entry(entries, orth, ipa, pos, gender, defs)

    added = len(entries) - before
    print(f"  -> Added {added:,} entries from TEI (total {len(entries):,}).")
    return added


def stream_parse_kaikki_french(
    url: str,
    entries: dict[str, dict],
    include_form_of: bool = False,
) -> int:
    """Streams Kaikki.org English-Wiktionary French JSONL directly over HTTP
    without keeping the ~565 MB raw file on disk."""
    print(f"Streaming Kaikki French JSONL from {url} ...")
    before = len(entries)
    lines_read = 0

    req = urllib.request.Request(url, headers={"User-Agent": "nhook-francais-dict-builder/2.0"})
    with urllib.request.urlopen(req, timeout=300, context=_SSL_CONTEXT) as resp:
        for raw_line in resp:
            lines_read += 1
            if lines_read % 100000 == 0:
                print(f"  ... processed {lines_read:,} JSONL lines ({len(entries):,} entries)")
            try:
                obj = json.loads(raw_line)
            except Exception:
                continue

            word = (obj.get("word") or "").strip()
            if not word or len(word) > 60:
                continue

            raw_pos = (obj.get("pos") or "").strip().lower()
            pos = POS_MAP.get(raw_pos, raw_pos)

            # Skip pure inflection-of stubs unless requested (Verbiste covers verbs compactly).
            senses = obj.get("senses") or []
            defs: list[str] = []
            for sense in senses:
                if not include_form_of and sense.get("form_of"):
                    continue
                glosses = sense.get("glosses") or []
                for g in glosses:
                    g_clean = (g or "").strip()
                    if g_clean and len(g_clean) <= 180 and g_clean not in defs:
                        defs.append(g_clean)
                        if len(defs) >= 6:
                            break
                if len(defs) >= 6:
                    break

            if not defs:
                continue

            ipa = ""
            for s in obj.get("sounds") or []:
                cand = (s.get("ipa") or "").strip()
                if cand:
                    ipa = cand.strip("/")
                    break

            gender = ""
            for form in obj.get("forms") or []:
                tags = form.get("tags") or []
                if "masculine" in tags and "canonical" in tags:
                    gender = "m"
                    break
                if "feminine" in tags and "canonical" in tags:
                    gender = "f"
                    break
            if not gender:
                head_tags = obj.get("head_templates") or []
                for ht in head_tags:
                    args = ht.get("args") or {}
                    g = str(args.get("1") or "").strip().lower()
                    if g in ("m", "f", "mf", "m-p", "f-p"):
                        gender = g
                        break

            _merge_entry(entries, word, ipa, pos, gender, defs, max_defs=6)

    added = len(entries) - before
    print(f"  -> Streamed {lines_read:,} lines, added {added:,} new entries (total {len(entries):,}).")
    return added


def parse_verbiste(verbs_path: Path, conj_path: Path):
    print("Parsing Verbiste templates & verbs ...")
    conj_tree = ET.parse(str(conj_path))
    templates: dict[str, dict[tuple[str, str], list[list[str]]]] = {}

    for tmpl in conj_tree.getroot().findall("template"):
        name = tmpl.attrib.get("name", "")
        if not name:
            continue
        t_data: dict[tuple[str, str], list[list[str]]] = {}
        for mood_elem in tmpl:
            mood = mood_elem.tag
            for tense_elem in mood_elem:
                tense = tense_elem.tag
                if (mood, tense) not in TENSE_LABELS:
                    continue
                persons: list[list[str]] = []
                for p_elem in tense_elem.findall("p"):
                    forms = [(i_elem.text or "") for i_elem in p_elem.findall("i")]
                    persons.append(forms)
                t_data[(mood, tense)] = persons
        templates[name] = t_data

    verbs_tree = ET.parse(str(verbs_path))
    verbs: list[tuple[str, str]] = []
    for v_elem in verbs_tree.getroot().findall("v"):
        inf = (v_elem.findtext("i") or "").strip().lower()
        tmpl_name = (v_elem.findtext("t") or "").strip()
        if inf and tmpl_name in templates:
            verbs.append((inf, tmpl_name))

    print(f"  -> Parsed {len(templates)} templates and {len(verbs):,} French verbs.")
    return templates, verbs


def build_database(
    out_gz: Path,
    use_wikdict: bool = True,
    use_kaikki: bool = True,
) -> None:
    with tempfile.TemporaryDirectory(prefix="nhook_dict_") as tmp:
        tmp_dir = Path(tmp)
        tei_path = tmp_dir / "fra-eng.tei"
        verbs_path = tmp_dir / "verbs-fr.xml"
        conj_path = tmp_dir / "conjugation-fr.xml"

        entries: dict[str, dict] = {}

        if use_kaikki:
            try:
                stream_parse_kaikki_french(KAIKKI_FR_URL, entries)
            except Exception as exc:
                print(f"Kaikki stream failed ({exc}); continuing with TEI dictionary.")

        try:
            download_file(WIKDICT_URL if use_wikdict else FREEDICT_FALLBACK_URL, tei_path)
        except Exception as exc:
            print(f"Primary TEI download failed ({exc}), trying fallback...")
            download_file(FREEDICT_FALLBACK_URL, tei_path)

        parse_tei_entries(tei_path, entries)

        download_file(VERBS_URL, verbs_path)
        download_file(CONJ_URL, conj_path)
        templates, verbs = parse_verbiste(verbs_path, conj_path)

        db_path = tmp_dir / "fr_immersion_dict.sqlite"
        conn = sqlite3.connect(str(db_path))
        cur = conn.cursor()
        cur.executescript(
            """
            PRAGMA journal_mode = OFF;
            PRAGMA synchronous = OFF;
            CREATE TABLE meta (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
            ) WITHOUT ROWID;
            CREATE TABLE entries (
                word TEXT PRIMARY KEY,
                display_word TEXT NOT NULL DEFAULT '',
                ipa TEXT NOT NULL DEFAULT '',
                pos TEXT NOT NULL DEFAULT '',
                gender TEXT NOT NULL DEFAULT '',
                defs TEXT NOT NULL
            ) WITHOUT ROWID;
            CREATE TABLE templates (
                id INTEGER PRIMARY KEY,
                name TEXT NOT NULL,
                endings_json TEXT NOT NULL
            );
            CREATE TABLE verbs (
                lemma TEXT PRIMARY KEY,
                stem TEXT NOT NULL,
                template_id INTEGER NOT NULL
            ) WITHOUT ROWID;
            CREATE TABLE grammar_tags (
                id INTEGER PRIMARY KEY,
                tag TEXT NOT NULL UNIQUE
            );
            CREATE TABLE inflections (
                form TEXT NOT NULL,
                lemma TEXT NOT NULL,
                tag_id INTEGER NOT NULL
            );
            """
        )

        print("Inserting compact dictionary entries ...")
        cur.executemany(
            "INSERT OR REPLACE INTO entries (word, display_word, ipa, pos, gender, defs) VALUES (?, ?, ?, ?, ?, ?)",
            [
                (
                    key,
                    "" if val["word"] == key else val["word"],
                    val["ipa"],
                    val["pos"],
                    val["gender"],
                    "\n".join(val["defs"]),
                )
                for key, val in entries.items()
            ],
        )

        print("Inserting Verbiste conjugation templates ...")
        template_ids: dict[str, int] = {}
        template_rows: list[tuple[int, str, str]] = []
        for idx, (tmpl_name, t_data) in enumerate(sorted(templates.items()), start=1):
            template_ids[tmpl_name] = idx
            compact_endings: dict[str, list[str]] = {}
            for (mood, tense), persons in t_data.items():
                tense_label, _ = TENSE_LABELS[(mood, tense)]
                compact_endings[tense_label] = [
                    endings[0] if endings else "—" for endings in persons
                ]
            template_rows.append(
                (idx, tmpl_name, json.dumps(compact_endings, ensure_ascii=False, separators=(",", ":")))
            )
        cur.executemany(
            "INSERT INTO templates (id, name, endings_json) VALUES (?, ?, ?)",
            template_rows,
        )

        print("Generating verb index & interned inflections ...")
        tag_ids: dict[str, int] = {}
        verb_rows: list[tuple[str, str, int]] = []
        infl_batch: list[tuple[str, str, int]] = []
        total_infl = 0

        for inf, tmpl_name in verbs:
            if ":" in tmpl_name:
                _, termination = tmpl_name.split(":", 1)
            else:
                termination = ""

            stem = (
                inf[: len(inf) - len(termination)]
                if termination and inf.endswith(termination)
                else inf
            )
            verb_rows.append((inf, stem, template_ids[tmpl_name]))

            t_data = templates[tmpl_name]
            seen_infl_for_verb: set[tuple[str, int]] = set()
            for (mood, tense), persons in t_data.items():
                tense_label, person_labels = TENSE_LABELS[(mood, tense)]
                for idx, endings in enumerate(persons):
                    p_label = person_labels[idx] if idx < len(person_labels) else ""
                    if not endings:
                        continue
                    tag = f"{tense_label} • {p_label}" if p_label else tense_label
                    tid = tag_ids.get(tag)
                    if tid is None:
                        tid = len(tag_ids) + 1
                        tag_ids[tag] = tid
                    for ending in endings:
                        form = (stem + ending).strip().lower()
                        if not form:
                            continue
                        pair = (form, tid)
                        if pair not in seen_infl_for_verb:
                            seen_infl_for_verb.add(pair)
                            infl_batch.append((form, inf, tid))

            if len(infl_batch) >= 25000:
                cur.executemany(
                    "INSERT INTO inflections (form, lemma, tag_id) VALUES (?, ?, ?)",
                    infl_batch,
                )
                total_infl += len(infl_batch)
                infl_batch.clear()

        if infl_batch:
            cur.executemany(
                "INSERT INTO inflections (form, lemma, tag_id) VALUES (?, ?, ?)",
                infl_batch,
            )
            total_infl += len(infl_batch)
            infl_batch.clear()

        cur.executemany(
            "INSERT OR REPLACE INTO verbs (lemma, stem, template_id) VALUES (?, ?, ?)",
            verb_rows,
        )
        cur.executemany(
            "INSERT INTO grammar_tags (id, tag) VALUES (?, ?)",
            [(tid, tag) for tag, tid in tag_ids.items()],
        )

        print("Creating indexes & vacuuming ...")
        cur.execute("CREATE INDEX idx_inflections_form ON inflections(form)")
        cur.executemany(
            "INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)",
            [
                ("version", "2"),
                ("entry_count", str(len(entries))),
                ("verb_count", str(len(verb_rows))),
                ("template_count", str(len(template_rows))),
                ("inflection_count", str(total_infl)),
                (
                    "license",
                    "Kaikki/Wiktionary + WikDict CC BY-SA 3.0 + Verbiste GPL v2+",
                ),
            ],
        )
        conn.commit()
        cur.execute("VACUUM")
        conn.close()

        raw_mb = db_path.stat().st_size / (1024 * 1024)
        print(
            f"Built v2 SQLite DB ({raw_mb:.2f} MB): "
            f"{len(entries):,} entries, {len(verb_rows):,} verbs "
            f"({len(template_rows)} templates), {total_infl:,} inflections."
        )

        out_gz.parent.mkdir(parents=True, exist_ok=True)
        with open(db_path, "rb") as src, gzip.open(out_gz, "wb", compresslevel=9) as dst:
            shutil.copyfileobj(src, dst)
        gz_mb = out_gz.stat().st_size / (1024 * 1024)
        print(f"Compressed -> {out_gz} ({gz_mb:.2f} MB)")


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Build nhook français v2 compact offline dictionary DB."
    )
    parser.add_argument(
        "--out",
        default="fr_immersion_dict.sqlite.gz",
        help="Output .sqlite.gz file path",
    )
    parser.add_argument(
        "--freedict-only",
        action="store_true",
        help="Use smaller FreeDict TEI instead of WikDict",
    )
    parser.add_argument(
        "--skip-kaikki",
        action="store_true",
        help="Skip Kaikki.org English-Wiktionary French stream (faster build)",
    )
    args = parser.parse_args()
    build_database(
        Path(args.out),
        use_wikdict=not args.freedict_only,
        use_kaikki=not args.skip_kaikki,
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
