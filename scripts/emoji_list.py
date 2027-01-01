#!/usr/bin/env python3
"""Writes `Astrenza/Account/Reactions/emoji.txt`: every emoji the app offers, in its kind, with its English and Japanese
names (docs/spec.md, "Post detail").

    python3 scripts/emoji_list.py

Run it again, with newer versions below, when two things are true of a newer Unicode: the lowest iOS the app runs on can
draw its emoji, and the Swift the app is built with knows them (`ReactionEmoji` takes nothing it does not know).

A line that begins with "# " opens a kind (`UnicodeEmoji.Kind`). Every other line is an emoji, its English names and its
Japanese names with tabs between them, the names of one language with "|" between them: what it is called first, then
the words it is also known by. Skin tones are left out. The sources are under the Unicode License V3
(`Astrenza/Licences/licence-unicode.txt`).
"""
import os
import re
import urllib.request
import xml.etree.ElementTree

UNICODE = "17.0.0"
CLDR = "release-49-1"
LIST = f"https://www.unicode.org/Public/{UNICODE}/emoji/emoji-test.txt"
NAMES = f"https://raw.githubusercontent.com/unicode-org/cldr/{CLDR}/common/{{folder}}/{{language}}.xml"
OUTPUT = os.path.join(os.path.dirname(__file__), "..", "Astrenza", "Account", "Reactions", "emoji.txt")

# In the order the app shows them, which is that of the iPhone's keyboard.
KINDS = {
    "smileys": "Smileys & Emotion",
    "people": "People & Body",
    "animals": "Animals & Nature",
    "food": "Food & Drink",
    "activities": "Activities",
    "travel": "Travel & Places",
    "objects": "Objects",
    "symbols": "Symbols",
    "flags": "Flags",
}
SKIN_TONES = range(0x1F3FB, 0x1F3FF + 1)


def load(url):
    with urllib.request.urlopen(url, timeout=60) as answer:
        return answer.read()


def emoji_by_group(text):
    groups, group = {}, None
    for line in text.splitlines():
        if line.startswith("# group: "):
            group = line.removeprefix("# group: ").strip()
        match = re.match(r"([0-9A-F ]+?)\s*; fully-qualified\s", line)
        if match:
            scalars = [int(scalar, 16) for scalar in match[1].split()]
            if not any(scalar in SKIN_TONES for scalar in scalars):
                groups.setdefault(group, []).append("".join(map(chr, scalars)))
    return groups


def bare(emoji):
    """As CLDR writes it: without the marks that ask for the picture of a sign."""
    return emoji.replace("\ufe0f", "")


def names(language):
    """Every emoji's names, its own first. A country stands alone before "flag: Country"."""
    own, words = {}, {}
    # The second wins.
    for folder in ("annotationsDerived", "annotations"):
        root = xml.etree.ElementTree.fromstring(load(NAMES.format(folder=folder, language=language)))
        for annotation in root.iter("annotation"):
            kept = own if annotation.get("type") == "tts" else words
            kept[bare(annotation.get("cp"))] = [name.strip() for name in annotation.text.split("|")]
    found = {}
    for emoji, name in own.items():
        country = re.match(r"(?:flag|旗): (.+)", name[0])
        found[emoji] = list(dict.fromkeys(([country[1]] if country else []) + name + words.get(emoji, [])))
    return found


def main():
    groups = emoji_by_group(load(LIST).decode())
    assert set(groups) == set(KINDS.values()), f"other kinds: {sorted(groups)}"
    english, japanese = names("en"), names("ja")
    lines = []
    for kind, group in KINDS.items():
        lines.append(f"# {kind}")
        for emoji in groups[group]:
            lines.append("\t".join([emoji, "|".join(english[bare(emoji)]), "|".join(japanese[bare(emoji)])]))
        print(f"{kind}: {len(groups[group])}")
    with open(OUTPUT, "w", encoding="utf-8") as file:
        file.write("\n".join(lines) + "\n")


if __name__ == "__main__":
    main()
