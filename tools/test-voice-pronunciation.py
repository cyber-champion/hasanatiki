import json
import unittest
from pathlib import Path

from voice_pronunciation import apply_rules, compile_rules, speech_markup


class PronunciationTest(unittest.TestCase):
    def test_pauses_follow_punctuation_inside_a_clip(self):
        self.assertEqual(
            speech_markup("Да, Саб+ур. Начнём ур+ок!"),
            '<speak>Да,<break time="340ms"/>Саб+ур.<break time="690ms"/>Начнём ур+ок!</speak>',
        )
        self.assertEqual(
            speech_markup("Он сказ+ал: «Сл+ушай». Повтор+и."),
            '<speak>Он сказ+ал:<break time="360ms"/>Сл+ушай.<break time="690ms"/>Повтор+и.</speak>',
        )
        self.assertIsNone(speech_markup("М+ожно зам+едлить до 0,75."))
        self.assertIsNone(speech_markup("П+ервый."))

    def test_quoted_letter_and_word_get_a_pause_on_both_sides(self):
        expected = '<speak>Найд+и б+укву<break time="360ms"/>б+а<break time="360ms"/>сред+и б+укв.</speak>'
        for opening, closing in [("«", "»"), ('"', '"'), ("“", "”"), ("„", "“")]:
            with self.subTest(opening=opening):
                self.assertEqual(
                    speech_markup(f"Найд+и б+укву {opening}б+а{closing} сред+и б+укв."),
                    expected,
                )
        self.assertEqual(
            speech_markup("Сравн+и «ба», «та» и «са»."),
            '<speak>Сравн+и<break time="360ms"/>ба,<break time="360ms"/>та'
            '<break time="360ms"/>и<break time="360ms"/>са.</speak>',
        )

    def test_dash_leaves_two_pauses_and_preserves_hyphens(self):
        for dash in (" — ", "–", " - ", " ― "):
            with self.subTest(dash=dash):
                self.assertEqual(
                    speech_markup(f"аль-Ф+атиха{dash}п+ервая с+ура"),
                    '<speak>аль-Ф+атиха<break time="600ms"/>п+ервая с+ура</speak>',
                )
        self.assertIsNone(speech_markup("аль-Ф+атиха и аль‑Ихл+ас"))
        self.assertEqual(
            speech_markup("«Б+а» — б+уква. Повтор+и."),
            '<speak>Б+а<break time="600ms"/>б+уква.<break time="690ms"/>Повтор+и.</speak>',
        )
        self.assertEqual(speech_markup("— Повтор+и"), '<speak><break time="300ms"/>Повтор+и</speak>')
        self.assertEqual(speech_markup("Повтор+и —"), '<speak>Повтор+и<break time="300ms"/></speak>')

    def test_ruku_and_hand_are_distinguished(self):
        for before, after in [
            ("Р+уку‘ и суджуд", "Рук+уу и суджуд"),
            ("Делаем руку’", "Делаем рук+уу"),
            ("Поясной поклон (руку́ʿ).", "Поясной поклон (рук+уу)."),
            ("Правую р+уку положи на колено.", "Правую р+уку положи на колено."),
            ("Поднимаясь из руку‘, не сгибай пр+авую р+уку.", "Поднимаясь из рук+уу, не сгибай пр+авую р+уку."),
        ]:
            with self.subTest(before=before):
                self.assertEqual(apply_rules(before, []), after)

    def test_bukhari_in_hadith_source(self):
        project = Path(__file__).resolve().parents[1]
        rules = compile_rules(json.loads((project / "voice-pronunciation.json").read_text(encoding="utf-8")))
        for before, after in [
            ("(аль-Б+ухари, часть)", "(аль-Бух+ари, часть)"),
            ("Аль-Бухари", "Аль-Бух+ари"),
            ("аль-Буха\u0301ри", "аль-Бух+ари"),
            ("БУХАРИ", "БУХ+АРИ"),
            ("аль-Бух+ари", "аль-Бух+ари"),
            ("сверхбухари, бухарин", "сверхбухари, бухарин"),
            ("аль-Б+ухари и М+услим", "аль-Бух+ари и М+услим"),
        ]:
            with self.subTest(before=before):
                self.assertEqual(apply_rules(before, rules), after)

    def test_invalid_entries_are_rejected(self):
        for marked in ("бухари", "б+у+хари", "б++ухари", "б+ухари+"):
            with self.subTest(marked=marked), self.assertRaises(ValueError):
                compile_rules({"бухари": marked})
        with self.assertRaises(ValueError):
            compile_rules({"бухари": {"marked": "бух+ари", "lengthen": [2]}})

    def test_two_stresses_in_islamic_phrases(self):
        project = Path(__file__).resolve().parents[1]
        rules = compile_rules(json.loads((project / "voice-pronunciation.json").read_text(encoding="utf-8")))
        for before, after in [
            ("АльхамдулиЛлях!", "Альх+аамдулиЛл+яях!"),
            ("Альхамдулилл+ах, правильно!", "Альх+аамдулилл+яях, правильно!"),
            ("Баракалл+аху фик!", "Б+ааракалл+ааху фик!"),
            ("б+аракалл+аху фик", "б+ааракалл+ааху фик"),
        ]:
            with self.subTest(before=before):
                self.assertEqual(apply_rules(before, rules), after)

    def test_dobro_in_lessons_and_greeting(self):
        project = Path(__file__).resolve().parents[1]
        rules = compile_rules(json.loads((project / "voice-pronunciation.json").read_text(encoding="utf-8")))
        for before, after in [
            ("Делать д+обро родителям.", "Делать добр+о родителям."),
            ("Дай нам д+обро в этом мире и добро́ в Вечной жизни.", "Дай нам добр+о в этом мире и добр+о в Вечной жизни."),
            ("Д+обро пожалов+ать!", "Добр+о пож+аловать!"),
            ("Доброе дело.", "Доброе дело."),
        ]:
            with self.subTest(before=before):
                self.assertEqual(apply_rules(before, rules), after)

    def test_salam_flows_and_davay_stresses_the_second_syllable(self):
        project = Path(__file__).resolve().parents[1]
        rules = compile_rules(json.loads((project / "voice-pronunciation.json").read_text(encoding="utf-8")))
        for before, after in [
            ("Асс+аляму алейк+ум! Д+авай начнём.", "Ассал+ямуал+ейкум! Дав+ай начнём."),
            ("Скажи «Ас-саляму Алейкум», д+авайте повторим.", "Скажи «Ассал+ямуал+ейкум», дав+айте повторим."),
            ("Ассалямуалейкум!", "Ассал+ямуал+ейкум!"),
            ("Сдавай работу.", "Сдавай работу."),
        ]:
            with self.subTest(before=before):
                self.assertEqual(apply_rules(before, rules), after)
        self.assertEqual(
            speech_markup(apply_rules("Ассаляму алейкум! Давай начнём.", rules)),
            '<speak>Ассал+ямуал+ейкум!<break time="690ms"/>Дав+ай начнём.</speak>',
        )


if __name__ == "__main__":
    unittest.main()
