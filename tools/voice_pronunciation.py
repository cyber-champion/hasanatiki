import re


def compile_rules(entries):
    rules = []
    for word, entry in entries.items():
        marked = entry.get("marked") if isinstance(entry, dict) else entry
        lengthen = entry.get("lengthen", []) if isinstance(entry, dict) else []
        if (
            not re.fullmatch(r"[а-яё]+(?:-[а-яё]+)*", word)
            or not isinstance(marked, str)
            or marked.replace("+", "") != word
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
        rules.append((pattern, stress_positions, set(lengthen)))
    return rules


def apply_rules(text, rules):
    for pattern, stress_positions, lengthen in rules:
        def replace(match):
            word = match[0].replace("+", "").replace("\u0301", "")
            parts = [word[:stress_positions[0]]]
            ends = stress_positions[1:] + [len(word)]
            for index, (start, end) in enumerate(zip(stress_positions, ends), 1):
                part = word[start:end]
                parts.append(part[0] + part if index in lengthen else part)
            return "+".join(parts)

        text = pattern.sub(replace, text)
    return text
