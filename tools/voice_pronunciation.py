import re
from xml.sax.saxutils import escape

RUKU_TERM = re.compile(
    r"(?<!\w)\+?р\+?у\u0301?\+?к\+?у\u0301?['‘’ʻʿ](?!\w)", re.IGNORECASE
)
SALAM = re.compile(r"(?<!\w)(ас-?сал\+яму)\s+(ал\+ейкум)(?!\w)", re.IGNORECASE)

# Punctuation itself stays in the text so Silero can retain the intonation
# before the break. A decimal or a punctuation mark at the end needs no SSML.
CLAUSE_END = re.compile(r"""([.!?…,:;]+(?:[»”"'’)\]]*))(\s+)(?=\S)""")
QUOTED = [re.compile(pattern) for pattern in (
    r"«[^«»]+»", r"“[^“”]+”", r"„[^„“]+“", r'"[^"]+"',
)]
QUOTES = str.maketrans("", "", '«»“”„"')
DASH = re.compile(r"[—–―]+|(?<!\S)-+(?!\S)")
DASH_SIDE_MS = 300


def speech_markup(text):
    pauses = {}
    for match in CLAUSE_END.finditer(text):
        pauses[match.end()] = 340 if match[1][0] in ",;:" else 690

    def pause_at(offset, milliseconds=360, include_edges=False):
        while offset < len(text) and text[offset].isspace():
            offset += 1
        if include_edges or 0 < offset < len(text):
            pauses[offset] = max(pauses.get(offset, 0), milliseconds)

    for pattern in QUOTED:
        for match in pattern.finditer(text):
            pause_at(match.start())
            tail = re.match(r"[.!?…,:;»”\]\)]*", text[match.end():])
            pause_at(match.end() + tail.end())
    for match in DASH.finditer(text):
        sides = bool(re.search(r"\w", text[:match.start()])) + bool(re.search(r"\w", text[match.end():]))
        if sides:
            # The dash is silent, so the pauses on either side share one break.
            pause_at(match.end(), sides * DASH_SIDE_MS, include_edges=True)
    if not pauses:
        return None

    text = DASH.sub(lambda match: " " * len(match[0]), text)
    chunks = []
    start = 0
    pending = 0
    for offset, milliseconds in sorted(pauses.items()):
        clause = text[start:offset].translate(QUOTES).strip()
        if clause:
            if pending:
                chunks.append(f'<break time="{pending}ms"/>')
            chunks.append(escape(clause))
            pending = 0
        pending = max(pending, milliseconds)
        start = offset
    if pending:
        chunks.append(f'<break time="{pending}ms"/>')
    chunks.append(escape(text[start:].translate(QUOTES)))
    return "<speak>" + "".join(chunks) + "</speak>"


def compile_rules(entries):
    rules = []
    for word, entry in entries.items():
        marked = entry.get("marked") if isinstance(entry, dict) else entry
        lengthen = entry.get("lengthen", []) if isinstance(entry, dict) else []
        spoken = entry.get("spoken", word) if isinstance(entry, dict) else word
        if (
            not re.fullmatch(r"[а-яё]+(?:-[а-яё]+)*", word)
            or not isinstance(marked, str)
            or not isinstance(spoken, str)
            or len(spoken) != len(word)
            or not re.fullmatch(r"[а-яё]+(?:-[а-яё]+)*", spoken)
            or marked.replace("+", "") != spoken
            or "+" not in marked
            or re.search(r"\+(?![аеёиоуыэюя])", marked)
            or not isinstance(lengthen, list)
            or any(type(index) is not int or not 1 <= index <= marked.count("+") for index in lengthen)
        ):
            raise ValueError(f"Некорректное ударение для {word!r}: {marked!r}")
        # Match a whole word with or without marks added by the automatic accentor.
        letters = r"\+?".join(re.escape(char) + "\u0301?" for char in word)
        pattern = re.compile(r"(?<![\w+])\+?" + letters + r"(?!\w)", re.IGNORECASE)
        parts = marked.split("+")
        stress_positions = []
        offset = 0
        for part in parts[:-1]:
            offset += len(part)
            stress_positions.append(offset)
        rules.append((pattern, word, spoken, stress_positions, set(lengthen)))
    return rules


def apply_rules(text, rules):
    # The sign represents Arabic 'ayn in names of prayer movements.
    # It also distinguishes the term from «р+уку» in «правую руку».
    def pronounce_ruku(match):
        word = match[0][:-1].replace("+", "").replace("\u0301", "")
        return word[:-1] + "+" + word[-1] * 2

    text = RUKU_TERM.sub(pronounce_ruku, text)
    for pattern, spelling, spoken, stress_positions, lengthen in rules:
        def replace(match):
            word = match[0].replace("+", "").replace("\u0301", "")
            if spoken != spelling:
                word = "".join(char.upper() if original.isupper() else char for char, original in zip(spoken, word))
            parts = [word[:stress_positions[0]]]
            ends = stress_positions[1:] + [len(word)]
            for index, (start, end) in enumerate(zip(stress_positions, ends), 1):
                part = word[start:end]
                parts.append(part[0] + part if index in lengthen else part)
            return "+".join(parts)

        text = pattern.sub(replace, text)
    return SALAM.sub(lambda match: match[1].replace("-", "") + match[2].lower(), text)
