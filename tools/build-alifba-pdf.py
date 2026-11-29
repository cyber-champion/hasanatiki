"""Build the printable A4 alphabet workbook from original worksheet layouts."""

import argparse
from pathlib import Path
import unicodedata

from reportlab.lib import colors
from reportlab.lib.pagesizes import A4
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.pdfgen.canvas import Canvas


LETTERS = [
    ("ا", "Алиф", "باب"), ("ب", "Ба", "بيت"), ("ت", "Та", "تمر"),
    ("ث", "Са", "ثعلب"), ("ج", "Джим", "جمل"), ("ح", "Ха", "حوت"),
    ("خ", "Хо", "خبز"), ("د", "Даль", "ديك"), ("ذ", "Заль", "ذرة"),
    ("ر", "Ро", "رمل"), ("ز", "Зай", "زيت"), ("س", "Син", "سمك"),
    ("ش", "Шин", "شمس"), ("ص", "Сод", "صقر"), ("ض", "Дод", "ضفدع"),
    ("ط", "То", "طير"), ("ظ", "Зо", "ظل"), ("ع", "Айн", "عنب"),
    ("غ", "Гайн", "غيم"), ("ف", "Фа", "فجر"), ("ق", "Коф", "قلم"),
    ("ك", "Каф", "كتاب"), ("ل", "Лям", "لبن"), ("م", "Мим", "ماء"),
    ("ن", "Нун", "نجم"), ("ه", "Һа", "هلال"), ("و", "Вав", "ورد"),
    ("ي", "Йа", "يد"),
]

# Single-letter presentation forms make the short worksheet words printable
# on PDF readers without a shaping engine. The source words stay logical RTL.
FORMS = {}
for codepoint in range(0xFE70, 0xFF00):
    glyph = chr(codepoint)
    decomposition = unicodedata.decomposition(glyph).split()
    if len(decomposition) == 2:
        variant, hex_letter = decomposition
        FORMS.setdefault(chr(int(hex_letter, 16)), {})[variant[1:-1]] = glyph

INK = colors.HexColor("#243A3C")
BLUE = colors.HexColor("#315773")
OLIVE = colors.HexColor("#566447")
LEAF = colors.HexColor("#819066")
CREAM = colors.HexColor("#FBF0DD")
SAGE = colors.HexColor("#EFF2E8")
OCHRE = colors.HexColor("#D09B4C")
TERRACOTTA = colors.HexColor("#AA6148")
LINE = colors.HexColor("#C1B6A3")
PENCIL = colors.HexColor("#666D65")


def shape_word(word):
    visual = []
    for i, letter in enumerate(word):
        shapes = FORMS.get(letter, {})
        before = FORMS.get(word[i - 1], {}) if i else {}
        after = FORMS.get(word[i + 1], {}) if i + 1 < len(word) else {}
        connected_before = "final" in shapes and "initial" in before
        connected_after = "initial" in shapes and "final" in after
        variant = ("medial" if connected_before else "initial") if connected_after else (
            "final" if connected_before else "isolated"
        )
        visual.append(shapes.get(variant, letter))
    return "".join(reversed(visual))


def text(pdf, value, x, y, size=13, font="SheetRegular", color=INK):
    pdf.setFillColor(color)
    pdf.setFont(font, size)
    pdf.drawString(x, y, value)


def petal(pdf, x, y, angle, length, width, color):
    pdf.saveState()
    pdf.translate(x, y)
    pdf.rotate(angle)
    pdf.setFillColor(color)
    shape = pdf.beginPath()
    shape.moveTo(0, 0)
    shape.curveTo(length * 0.33, width, length * 0.75, width, length, 0)
    shape.curveTo(length * 0.75, -width, length * 0.33, -width, 0, 0)
    pdf.drawPath(shape, fill=1, stroke=0)
    pdf.restoreState()


def sprig(pdf, x, y):
    pdf.setStrokeColor(OLIVE)
    pdf.setLineWidth(0.9)
    pdf.bezier(x, y, x + 17, y + 8, x + 31, y + 24, x + 44, y + 27)
    for dx, dy, angle, length in ((9, 5, 103, 17), (17, 11, -19, 20),
                                  (25, 17, 92, 17), (34, 23, -12, 18)):
        petal(pdf, x + dx, y + dy, angle, length, 4.7, LEAF)
    for dx, dy in ((44, 30), (49, 26), (45, 22), (40, 25), (40, 30)):
        pdf.setFillColor(colors.white)
        pdf.circle(x + dx, y + dy, 3.1, fill=1, stroke=0)
    pdf.setFillColor(OCHRE)
    pdf.circle(x + 44, y + 26.5, 2.15, fill=1, stroke=0)


def bee(pdf, x, y):
    pdf.saveState()
    pdf.translate(x, y)
    pdf.rotate(17)
    pdf.setStrokeColor(LINE)
    pdf.setLineWidth(0.9)
    pdf.setDash(2, 3)
    pdf.bezier(-34, -8, -22, 2, -18, -14, -9, -5)
    pdf.setDash()
    petal(pdf, -2, 2, 126, 13, 4.3, colors.white)
    petal(pdf, 1, 2, 68, 14, 4.2, colors.white)
    pdf.setFillColor(OCHRE)
    pdf.ellipse(-8, -4.7, 8, 4.7, fill=1, stroke=0)
    pdf.setStrokeColor(TERRACOTTA)
    pdf.setLineWidth(1.6)
    pdf.line(-4, -3.3, -4, 3.3)
    pdf.line(0, -4.4, 0, 4.4)
    pdf.setFillColor(INK)
    pdf.circle(5, 0.6, 0.8, fill=1, stroke=0)
    pdf.restoreState()


def section(pdf, title, description, y, accent):
    pdf.setFillColor(accent)
    pdf.roundRect(42, y + 1, 4, 20, 2, fill=1, stroke=0)
    text(pdf, title, 56, y, 20, "SheetTitle", accent)
    text(pdf, description, 56, y - 21)


def panel(pdf, x, y, w, h, fill=None):
    pdf.setStrokeColor(LINE)
    pdf.setLineWidth(0.65)
    if fill is not None:
        pdf.setFillColor(fill)
    pdf.roundRect(x, y, w, h, 10, fill=int(fill is not None), stroke=1)


def glyph(pdf, letter, x, y, size, outline=False, color=INK):
    item = pdf.beginText(x - pdfmetrics.stringWidth(letter, "SheetRegular", size) / 2, y)
    item.setFont("SheetRegular", size)
    pdf.setFillColor(color)
    if outline:
        pdf.setStrokeColor(PENCIL)
        pdf.setLineWidth(1.05)
        pdf.setDash(1.8, 2.0)
        item.setTextRenderMode(1)
    else:
        item.setTextRenderMode(0)
    item.textOut(letter)
    item.setTextRenderMode(0)
    pdf.drawText(item)
    pdf.setDash()


def letter_sheet(pdf, index, letter, name, word):
    width, height = A4
    pdf.setFillColor(CREAM)
    pdf.roundRect(34, height - 137, width - 68, 103, 15, fill=1, stroke=0)
    text(pdf, "Хасанатики · Алифба", 53, height - 62, 15, "SheetTitle", OLIVE)
    text(pdf, name, 51, height - 110, 38, "SheetTitle", BLUE)
    bee(pdf, width - 207, height - 79)
    sprig(pdf, width - 87, height - 126)
    pdf.setFillColor(colors.white)
    pdf.circle(width - 132, height - 84, 43, fill=1, stroke=0)
    glyph(pdf, letter, width - 132, height - 105, 59, color=BLUE)

    section(pdf, "Обведи букву", "Обведи пунктир, затем попробуй написать букву в пустой клетке.", 663, BLUE)
    for i, x in enumerate((42, 174, 306, 438)):
        panel(pdf, x, 510, 115, 113)
        if i < 3:
            glyph(pdf, letter, x + 57.5, 544, 84 if letter == "ه" else 58, outline=True)
        else:
            pdf.setDash(3, 3)
            pdf.line(x + 11, 544, x + 104, 544)
            pdf.setDash()

    section(pdf, "Найди букву в слове", "В каком слове спряталась эта буква? Покажи и обведи её.", 466, OLIVE)
    distractor = "قلم" if letter in "بيت" else "بيت"
    options = (word, distractor) if index % 2 else (distractor, word)
    for option, x in zip(options, (42, 301)):
        panel(pdf, x, 344, 252, 83, SAGE)
        glyph(pdf, shape_word(option), x + 126, 366, 43)

    section(pdf, "Слепи из пластилина", "Скатай жгутики и сделай букву по большому образцу.", 299, TERRACOTTA)
    panel(pdf, 42, 77, width - 84, 179)
    glyph(pdf, letter, width / 2, 135, 180 if letter == "ه" else 106, outline=True)
    pdf.line(42, 62, width - 42, 62)
    text(pdf, "Занимайтесь вместе со взрослым.", 42, 43, 11, color=OLIVE)
    pdf.setFillColor(PENCIL)
    pdf.setFont("SheetRegular", 11)
    pdf.drawRightString(width - 42, 43, f"{index} / {len(LETTERS)}")
    pdf.showPage()


def main():
    root = Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--regular", type=Path, default=Path("C:/Windows/Fonts/arial.ttf"))
    parser.add_argument("--title-font", type=Path, default=Path("C:/Windows/Fonts/cambriab.ttf"))
    parser.add_argument("--output", type=Path, default=root / "print" / "alifba-a4.pdf")
    args = parser.parse_args()
    pdfmetrics.registerFont(TTFont("SheetRegular", str(args.regular)))
    pdfmetrics.registerFont(TTFont("SheetTitle", str(args.title_font)))
    args.output.parent.mkdir(parents=True, exist_ok=True)
    pdf = Canvas(str(args.output), pagesize=A4, pageCompression=1, invariant=1)
    pdf.setTitle("Хасанатики. Алифба. 28 листов для печати")
    pdf.setAuthor("Хасанатики")
    for index, (letter, name, word) in enumerate(LETTERS, 1):
        letter_sheet(pdf, index, letter, name, word)
    pdf.save()


if __name__ == "__main__":
    main()
