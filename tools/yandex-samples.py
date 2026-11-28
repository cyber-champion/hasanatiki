# Пробные записи голосов Yandex SpeechKit (API v3) для выбора голоса Сабура и Асаль.
import base64, json, os, sys, urllib.request
KEY = os.environ["YANDEX_API_KEY"]; FOLDER = os.environ.get("YANDEX_FOLDER_ID", "")
SAB = "Ассал+яму ал+ейкум! Я Саб+ур. Мол+одец, ты прошёл ур+ок! Давай повтор+им с+уру «Аль-Ф+атиха»."
ASL = "Ассал+яму ал+ейкум! Я Ас+аль. Ма ша Алл+ах, как хорош+о получ+илось! Попр+обуй ещё раз, у теб+я всё получ+ится."
VOICES = [("m", "zahar", ["neutral", "good"]), ("m", "ermil", ["neutral", "good"]), ("m", "filipp", [""]),
          ("m", "alexander", ["neutral", "good"]), ("m", "kirill", ["neutral", "good"]), ("m", "anton", ["neutral", "good"]),
          ("f", "alena", ["neutral", "good"]), ("f", "jane", ["neutral", "good"]), ("f", "dasha", ["neutral", "friendly", "good"]),
          ("f", "julia", ["neutral"]), ("f", "lera", ["neutral", "friendly"]), ("f", "masha", ["friendly", "good"]),
          ("f", "marina", ["neutral", "friendly"])]
os.makedirs("samples/yandex", exist_ok=True)
out, n = [], 0
for sex, v, roles in VOICES:
    for role in roles:
        hints = [{"voice": v}] + ([{"role": role}] if role else [])
        body = {"text": SAB if sex == "m" else ASL, "hints": hints,
                "outputAudioSpec": {"containerAudio": {"containerAudioType": "MP3"}}}
        h = {"Authorization": "Api-Key " + KEY, "Content-Type": "application/json"}
        if FOLDER: h["x-folder-id"] = FOLDER
        req = urllib.request.Request("https://tts.api.cloud.yandex.net/tts/v3/utteranceSynthesis", json.dumps(body).encode(), h)
        try:
            raw = urllib.request.urlopen(req, timeout=60).read().decode()
            audio = b"".join(base64.b64decode(json.loads(l)["result"]["audioChunk"]["data"]) for l in raw.splitlines() if l.strip())
        except Exception as e:
            print("skip", v, role, getattr(e, "read", lambda: b"")()[:200] if hasattr(e, "read") else e); continue
        n += 1; f = "%02d-%s-%s.mp3" % (n, v, role or "base")
        open("samples/yandex/" + f, "wb").write(audio)
        out.append({"n": n, "sex": sex, "voice": v, "role": role, "file": f}); print("ok", f, len(audio))
json.dump(out, open("samples/yandex/list.json", "w"), ensure_ascii=False, indent=1)
if not out: sys.exit("no samples")
