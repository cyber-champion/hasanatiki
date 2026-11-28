import re


def compile_rules(entries):
    rules = []
    for word, marked in entries.items():
        if (
            not re.fullmatch(r"[а-яё]+(?:-[а-яё]+)*", word)
            or not isinstance(marked, str)
            or marked.replace("+", "") != word
            or "+" not in marked
            or re.search(r"\+(?![аеёиоуыэюя])", marked)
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
        rules.append((pattern, stress_positions))
    return rules


def apply_rules(text, rules):
    for pattern, stress_positions in rules:
        def replace(match):
            word = match[0].replace("+", "").replace("\u0301", "")
            parts = []
            start = 0
            for stress in stress_positions:
                parts.append(word[start:stress])
                start = stress
            parts.append(word[start:])
            return "+".join(parts)

        text = pattern.sub(replace, text)
    return text
