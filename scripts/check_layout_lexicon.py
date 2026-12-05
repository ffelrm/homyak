import hashlib
import platform
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SWIFT = ["swift"]
if platform.system() == "Darwin":
    arm64 = subprocess.run(["/usr/bin/arch", "-arm64", "/usr/bin/true"], capture_output=True)
    if arm64.returncode == 0:
        SWIFT = ["/usr/bin/arch", "-arm64", "swift"]


def fingerprint(word):
    return hashlib.sha256(("homyak-lexicon:" + word).encode()).hexdigest()[:16]


def generate(*arguments):
    result = subprocess.run(SWIFT + [str(ROOT / "scripts/layout-lexicon.swift"), *map(str, arguments)],
                            capture_output=True, text=True)
    if result.returncode:
        raise ValueError(result.stderr)
    lines = result.stdout.splitlines()
    if lines != sorted(lines):
        raise ValueError("Unsorted fingerprints")
    return {key: int(count) for key, count in (line.split("\t") for line in lines)}


def check():
    failures = []

    def require(condition, message):
        if not condition:
            failures.append(message)

    with tempfile.TemporaryDirectory(prefix="homyak-lexicon-checks-") as temporary:
        root = Path(temporary)
        notes = root / "notes"
        people = root / "people"
        notes.mkdir()
        people.mkdir()
        (people / "record.md").write_text(
            '---\nname: "Тимур Абраров"\naliases:\n  - \'Тимоша Абраров\'\n'
            '  - Тимофей Abrarov\ndescription: Коворк\n---\nname: Коворк\n', encoding="utf-8")
        (people / "ivanov-petr.md").write_text(
            "---\nname: 'Лев'\naliases: \"Sergey Ryzhikov\"\n---\n", encoding="utf-8")
        (people / "card.md").write_text(
            "---\nname: Александра Игорь Николя\naliases: [\"Григорий Петров\", 'Тима', Plainname]\n---\n",
            encoding="utf-8")
        (people / "list-name.md").write_text(
            '---\nname:\n  - Фёдор Чистов\naliases: [\n  "Аркадий Нестеров",\n'
            '  "Валерий Соколов"\n]\n---\n', encoding="utf-8")
        (people / "body-only.md").write_text("name: Коворк\naliases: Вайбкод\n", encoding="utf-8")
        (people / "not-markdown.txt").write_text("---\nname: Вайбкод\n---\n", encoding="utf-8")
        removed = "абраров абрарова абраровым тимур тимура тимошей тимофея abrarova ivanova ivanov petr петровым ryzhikov ryzhikova sergeya лев александром игорем николе григорий тима plainnames фёдора чистовым аркадия нестерова валерия соколовым".split()
        retained = "коворк вайбкод лева md рф же мб ha ru юр аб анна иванов".split()
        for index, words in enumerate([removed[:10], removed[10:], retained]):
            text = " ".join(word for word in words for _ in range(3))
            (notes / f"note-{index}.md").write_text(text, encoding="utf-8")
        with (notes / "note-2.md").open("a", encoding="utf-8") as note:
            note.write("\nа я a y aбв абc éhaé `codeword codeword codeword`\n"
                       "https://example.test/urlword https://example.test/urlword https://example.test/urlword\n"
                       "Капитал Капитал капитал Единичный\n")
        (notes / ".hidden").mkdir()
        (notes / ".hidden/secret.md").write_text("hiddenword " * 3, encoding="utf-8")
        (notes / "skip").mkdir()
        (notes / "skip/excluded.md").write_text("excludedword " * 3, encoding="utf-8")
        base = ["--min", "3", "--exclude", "skip"]
        unfiltered = generate(*base, notes)
        for word in ["рф", "же", "мб", "ha", "ru", "юр", "аб"]:
            require(unfiltered.get(fingerprint(word)) == 3, f"Two-letter token missing: {word}")
        filtered = generate(*base, "--drop-names-from", people, notes)
        for word in removed:
            require(fingerprint(word) not in filtered, f"Name or inflection retained: {word}")
        for word in retained:
            require(filtered.get(fingerprint(word)) == 3, f"Ordinary word removed: {word}")
        expected = {fingerprint(word): 3 for word in retained + ["капитал"]}
        require(filtered == expected, "Unexpected tokens or frequencies after name filtering")
        capped = generate(*base, "--drop-names-from", people, "--drop-capitalized", "0.5", notes)
        require(capped == {key: count for key, count in expected.items() if key != fingerprint("капитал")},
                "Optional capitalization filter changed")
        extra = root / "extra.txt"
        extra.write_text("абраровым\nэкстра\nмб\n", encoding="utf-8")
        extended = generate(*base, "--drop-names-from", people, "--extra", extra, notes)
        require(extended == dict(expected, **{fingerprint("экстра"): 3}), "Extra words bypass name filtering or alter counts")
        jargon = root / "jargon"
        jargon.mkdir()
        (jargon / "note.md").write_text(" ".join(
            ["Иванова", "Ковальскому", "Зюквабр", "Зюквабр", "зюквабр", "фрымбл", "же", "капитал"] * 3), encoding="utf-8")
        surnames = generate("--min", "3", "--drop-surnames", "0.8", jargon)
        require(surnames == {fingerprint(word): count for word, count in
                             [("зюквабр", 9), ("фрымбл", 3), ("же", 3), ("капитал", 3)]},
                "Surname filter must drop capitalized surname forms only")
        unknown = generate("--min", "3", "--drop-known", jargon)
        for word in ["же", "капитал"]:
            require(fingerprint(word) not in unknown, f"Known word retained: {word}")
        for word, count in [("зюквабр", 9), ("фрымбл", 3)]:
            require(unknown.get(fingerprint(word)) == count, f"Unknown word removed: {word}")
        terms = root / "terms.txt"
        terms.write_text("зюквабр\nиванова\n", encoding="utf-8")
        allowed = generate("--min", "3", "--drop-capitalized", "0.5", "--drop-surnames", "0.8", "--extra", terms, jargon)
        require(allowed == {fingerprint(word): count for word, count in
                            [("зюквабр", 9), ("фрымбл", 3), ("же", 3), ("капитал", 3)]},
                "Extra words must bypass only the capitalization filter")
        dropped = generate("--min", "3", "--drop-capitalized", "0.5", jargon)
        require(fingerprint("зюквабр") not in dropped and fingerprint("фрымбл") in dropped,
                "Capitalized words outside the extra list must be dropped")
        both = generate("--min", "3", "--drop-surnames", "0.8", "--drop-known", jargon)
        require(both == {fingerprint("зюквабр"): 9, fingerprint("фрымбл"): 3}, "Jargon lexicon keeps unexpected words")
        for word in ["рф", "коворк", "абраровым", "ha"]:
            print(f"{word}: {fingerprint(word)}\t{filtered.get(fingerprint(word), 0)}")
    if failures:
        raise ValueError("\n".join(failures))
    print("Layout lexicon checks OK: two-letter tokens, names, inflections, exclusions, surnames, known words and frequencies")


if __name__ == "__main__":
    try:
        check()
    except (ValueError, OSError) as error:
        print(error, file=sys.stderr)
        sys.exit(1)
