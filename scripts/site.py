#!/usr/bin/env python3
"""Builds docs/index.html (Ukrainian) and docs/en/index.html from one template, so the two never drift apart."""
from pathlib import Path
import html, re

DOCS = Path(__file__).resolve().parent.parent / "docs"
SITE = "https://slavashootit.github.io/trey/"
REPO = "https://github.com/slavashootit/trey"
DMG = REPO + "/releases/latest/download/Trey.dmg"

T = {
 "title": ("Трей: щоденні програми внизу, решта за стрілкою", "Tray: everyday apps below, the rest behind an arrow"),
 "desc": ("Трей стає на місце Dock на Маку: програми на щодень стоять у ряду, інші чекають у бічній панелі. Безкоштовно, macOS 14 або новіша, Apple Silicon.",
          "Tray takes the place of the Dock on your Mac: everyday apps stand in a row, the rest wait in a drawer. Free, macOS 14 or later, Apple Silicon."),
 "name": ("Трей", "Tray"),
 "skip": ("Перейти до змісту", "Skip to content"),
 "other": ("English", "Українська"),
 "h1": ("Щоденні програми внизу. Решта за стрілкою.", "Everyday apps below. The rest behind an arrow."),
 "lead": ("Трей стає на місце Dock. У ряду лишаються програми на щодень, інші чекають у бічній панелі й стають у ряд, поки відкриті.",
          "Tray takes the place of the Dock. Everyday apps stay in the row. The others wait in a drawer and join the row while they are open."),
 "get": ("Завантажити для Mac", "Download for Mac"),
 "meta": ("Безкоштовно. macOS 14 або новіша, Apple Silicon", "Free. macOS 14 or later, Apple Silicon"),
 "hint": ("Унизу такий самий трей, лише на сторінці. Перетягни іконку, відкрий стрілку, потягни край угору.",
          "The tray below works like the real one. Drag an icon, open the arrow, pull the edge up."),
 "hint_touch": ("Унизу такий самий трей, лише на сторінці. Натискай іконки й стрілку.", "The tray below works like the real one. Tap the icons and the arrow."),
 "a_home": ("Початок", "Start"), "a_windows": ("Вікна", "Windows"), "a_unread": ("Пошта", "Mail"), "a_files": ("Фото", "Photos"),
 "a_video": ("Відео", "Video"), "a_looks": ("Вигляд", "Looks"), "a_real": ("На Маку", "On a Mac"),
 "a_install": ("Встановлення", "Install"), "a_back": ("Повернути Dock", "Dock back"), "a_limits": ("Обмеження", "Limits"),
 "w_h": ("Вікно стає над треєм", "Windows stop above the tray"),
 "w_p": ("Трей тримає смугу внизу екрана вільною. Розгорнуте вікно закінчується на його верхньому краї, а коли виходиш із Трея, отримує висоту назад.",
         "Tray keeps the strip at the bottom of the screen free. A zoomed window ends at its top edge, and gets its height back when you quit Tray."),
 "w_b": ("Розгорнути це вікно", "Zoom this window"), "w_b2": ("Повернути розмір", "Restore the size"),
 "u_h": ("Непрочитане видно на іконці", "Unread counts on the icons"),
 "u_p": ("Червоний лічильник Пошти, Telegram чи Slack стоїть просто на іконці, хоча сам Dock схований.",
         "The red counter from Mail, Telegram or Slack sits right on the icon, even though the Dock is hidden."),
 "u_b": ("Надіслати листа", "Send an email"), "u_c": ("Прочитати всі", "Read them all"),
 "u_1": ("Кошторис на січень", "Budget for January"), "u_2": ("Фото зі знімання", "Photos from the shoot"), "u_3": ("Квитки до Львова", "Tickets to Lviv"),
 "u_new": ("Ще один лист", "One more email"), "u_now": ("щойно", "just now"), "u_none": ("Усе прочитано", "All read"),
 "f_h": ("Кинь файл на іконку", "Drop a file on an icon"),
 "f_p": ("Програма відкриє його. На кошик можна кинути файл, щоб викинути, або диск, щоб вийняти.",
         "The app opens it. Drop a file on the Trash to throw it away, or a disk to eject it."),
 "f_t": ("Потягни картку на «Фото» або на кошик у треї.", "Drag the card onto Photos or the Trash in the tray."),
 "f_file": ("ранок.jpg", "morning.jpg"), "f_open": ("Відкрити у «Фото»", "Open in Photos"), "f_bin": ("У кошик", "To the Trash"),
 "f_done": ("Відкрито у «Фото»", "Opened in Photos"), "f_gone": ("Файл у кошику. Повернути", "It is in the Trash. Put it back"),
 "v_h": ("Відео на весь екран, і трея нема", "Full-screen video, no tray"),
 "v_p": ("Трей ховається, коли відео займає весь екран, і повертається, щойно його згорнути.",
         "Tray leaves when a video fills the screen and comes back as soon as you close it."),
 "v_b": ("На весь екран", "Full screen"), "v_x": ("Згорнути відео", "Close the video"),
 "l_h": ("Три вигляди й твій розмір", "Three looks, any size"),
 "l_p": ("Обери вигляд, і він зміниться на треї внизу. Розмір на Маку міняють так само: тягнуть край ряду вгору або вниз.",
         "Pick a look and the tray below changes. On the Mac you resize it the same way, by dragging the edge of the row up or down."),
 "l_1": ("Скло", "Glass"), "l_2": ("Капсула", "Capsule"), "l_3": ("Полиця", "Shelf"), "l_s": ("Розмір іконок", "Icon size"),
 "r_h": ("Так він виглядає на Маку", "This is how it looks on a Mac"),
 "r_p": ("Справжній знімок програми з відкритою бічною панеллю. Правою кнопкою на іконці відкривається список вікон програми.",
         "A real screenshot with the drawer open. Right-click an icon to see the app's windows."),
 "r_alt": ("Ряд іконок унизу екрана й бічна панель із назвами програм", "A row of icons at the bottom of the screen and a drawer with app names"),
 "r_m": ("Близько 20 МБ пам'яті. У спокої процесор майже не працює.", "About 20 MB of memory. Next to no processor time when idle."),
 "i_h": ("Встановлення", "Install"),
 "i_1": ("Завантаж <a href=\"%s\">Trey.dmg</a> і перетягни Трей в Applications." % DMG, "Download <a href=\"%s\">Trey.dmg</a> and drag Трей to Applications. The name is Ukrainian for “tray”." % DMG),
 "i_2": ("Платного сертифіката Apple в мене немає, тож macOS перепитає. Відкрий «Системні параметри», «Конфіденційність і безпека», натисни «Все одно відкрити».",
         "I don't have a paid Apple certificate, so macOS will ask twice. Open System Settings, Privacy &amp; Security, and click Open Anyway."),
 "i_3": ("Дозволь Трею рухати вікна. На macOS 27.3 і новіших натисни «+», вибери Трей, потім «Обхід системних захистів» (не «Оберіть програми») і підтвердь попередження; на старіших увімкни його в списку. Попередження суворі, бо з цим дозволом програма може керувати всім Маком. Без нього трей запускає програми, але не посуває вікна й не показує лічильників.",
         "Let Tray move windows. On macOS 27.3 and later, click “+”, pick Трей, choose Override System Protections (not Choose Apps) and confirm the warnings; on older versions, switch it on in the list. The warnings are strict because an app with this permission can control the whole Mac. Without it the tray opens apps but can't move windows or show unread counts."),
 "i_4": ("Дозволь доступ до Finder, щоб трей знав, чи повний кошик.", "Allow access to Finder, so the tray knows whether the Trash is full."),
 "i_p": ("Перші вісім програм із твого Dock стануть у ряд, решта піде в панель. Далі переставляй як зручно.",
         "The first eight apps from your Dock go to the row, the rest to the drawer. Rearrange them as you like."),
 "b_h": ("Dock повертається одним натисканням", "The Dock is one click away"),
 "b_p": ("Натисни значок трея вгорі екрана й вибери «Вийти». Dock стане таким, як був. Якщо Трей закрили примусово, він за кілька секунд запуститься знову, а коли не зможе, поверне Dock сам.",
         "Click the tray icon at the top of the screen and choose Quit. The Dock returns as it was. If Tray is force-quit it starts again within seconds, and if it can't, it puts the Dock back."),
 "m_h": ("Що варто знати наперед", "Good to know"),
 "m_1": ("Трей стоїть лише внизу й лише на головному екрані.", "It stands only at the bottom, and only on the main display."),
 "m_2": ("Перевірено на macOS 27.2 і M4 Pro. На macOS 14, 15 і 26 я його не запускав.", "Tested on macOS 27.2 and an M4 Pro. I have not run it on macOS 14, 15 or 26."),
 "m_3": ("Вигляд «Скло» справжній від macOS 26, раніше він матовий.", "The Glass look is real Liquid Glass from macOS 26, and frosted before that."),
 "m_4": ("В інтернет ходить лише по нову версію на GitHub.", "It goes online only to look for a new version on GitHub."),
 "m_5": ("Щось не так? Напиши в <a href=\"%s/issues\">Issues</a>." % REPO, "Something off? Open an <a href=\"%s/issues\">issue</a>." % REPO),
 "foot": ("Відкритий код, ліцензія MIT.", "Open source, MIT license."), "more": ("Інші мої застосунки", "My other apps"),
 "nav": ("Трей: розділи сторінки", "Tray: sections of this page"), "arrow": ("Другорядні", "Drawer"), "trash": ("Кошик", "Trash"),
 "remove": ("Прибрати", "Remove"), "reset": ("Повернути все на місце", "Put everything back"), "d_empty": ("Усі відкриті й стоять у ряду", "All of them are open, in the row"),
}

GLYPH = {  # own drawings, 48 x 48
 "home": '<path d="M10 25 24 12l14 13v11a2 2 0 0 1-2 2h-8V28h-8v10h-8a2 2 0 0 1-2-2z" fill="#f4efe4"/>',
 "windows": '<rect x="9" y="11" width="22" height="17" rx="3" fill="#8fb7a6"/><rect x="17" y="19" width="22" height="17" rx="3" fill="#f4efe4"/><path d="M17 24h22" stroke="#24423a" stroke-width="2"/>',
 "unread": '<rect x="8" y="13" width="32" height="22" rx="4" fill="#f4efe4"/><path d="m10 16 14 11 14-11" fill="none" stroke="#a8472e" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round"/>',
 "files": '<rect x="9" y="10" width="30" height="28" rx="4" fill="#f4efe4"/><circle cx="31" cy="18" r="3.4" fill="#e08a3c"/><path d="m12 35 9-12 6 7 3-4 6 9z" fill="#2f6b5a"/>',
 "video": '<rect x="7" y="13" width="34" height="22" rx="5" fill="#f4efe4"/><path d="m21 18 10 6-10 6z" fill="#7b2d3a"/>',
 "looks": '<circle cx="18" cy="20" r="9" fill="#e6a94c"/><circle cx="30" cy="20" r="9" fill="#f4efe4" fill-opacity=".9"/><circle cx="24" cy="30" r="9" fill="#5fa08c" fill-opacity=".92"/>',
 "real": '<rect x="7" y="11" width="34" height="22" rx="3" fill="#f4efe4"/><rect x="14" y="26" width="20" height="4" rx="2" fill="#2b3a4a"/><path d="M4 37h40" stroke="#f4efe4" stroke-width="3" stroke-linecap="round"/>',
 "install": '<path d="M24 9v19m-8-8 8 8 8-8" fill="none" stroke="#f4efe4" stroke-width="3.6" stroke-linecap="round" stroke-linejoin="round"/><path d="M11 32v4a2 2 0 0 0 2 2h22a2 2 0 0 0 2-2v-4" fill="none" stroke="#e6a94c" stroke-width="3.6" stroke-linecap="round"/>',
 "back": '<path d="M16 13 8 21l8 8" fill="none" stroke="#f4efe4" stroke-width="3.6" stroke-linecap="round" stroke-linejoin="round"/><path d="M9 21h19a9 9 0 0 1 0 18h-6" fill="none" stroke="#f4efe4" stroke-width="3.6" stroke-linecap="round"/>',
 "limits": '<circle cx="24" cy="24" r="15" fill="none" stroke="#f4efe4" stroke-width="3.4"/><path d="M24 22v10" stroke="#e6a94c" stroke-width="3.8" stroke-linecap="round"/><circle cx="24" cy="16" r="2.3" fill="#e6a94c"/>',
 "github": '<path d="m18 15-9 9 9 9M30 15l9 9-9 9" fill="none" stroke="#f4efe4" stroke-width="3.6" stroke-linecap="round" stroke-linejoin="round"/>',
}
TILE = {"home": "#2f5d50", "windows": "#24423a", "unread": "#c4573a", "files": "#365f7c", "video": "#7b2d3a", "looks": "#3a3f3c", "real": "#2b3a4a",
        "install": "#1f4a3f", "back": "#6a4b2a", "limits": "#37414a", "github": "#22272b"}

def icon(k):
    return f'<svg viewBox="0 0 48 48" aria-hidden="true"><rect width="48" height="48" rx="11" fill="{TILE[k]}"/>{GLYPH[k]}</svg>'

WALL = '''<svg class="wall" viewBox="0 0 1600 1000" preserveAspectRatio="xMidYMax slice" aria-hidden="true">
<defs><linearGradient id="sky" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#17343a"/><stop offset=".5" stop-color="#355e59"/><stop offset=".76" stop-color="#c98f58"/><stop offset="1" stop-color="#f0c993"/></linearGradient></defs>
<rect width="1600" height="1000" fill="url(#sky)"/><circle class="sun" cx="1400" cy="560" r="62" fill="#ffe3b0"/>
<path d="M0 640c170-70 300-20 430-60s240-110 390-70 250 90 400 50 260-70 380-30v470H0z" fill="#466a5d"/>
<path d="M0 730c150-50 280 20 460-20s250-90 420-50 300 90 440 60 200-50 280-40v320H0z" fill="#345549"/>
<path d="M0 810c190-60 330 30 520 0s300-70 470-30 330 50 610-10v230H0z" fill="#234038"/>
<path d="M0 890c260-50 420 20 660 0s520-50 940-10v120H0z" fill="#162e28"/></svg>'''

def page(lang):
    i = 0 if lang == "uk" else 1
    t = {k: v[i] for k, v in T.items()}
    root = "" if lang == "uk" else "../"
    url = SITE if lang == "uk" else SITE + "en/"
    row = ["home", "windows", "unread", "files", "video", "looks", "real"]
    rest = ["install", "back", "limits"]
    def app(k, href=None, ext=False):
        name = t.get("a_" + k, "GitHub")
        extra = ' target="_blank" rel="noopener"' if ext else ""
        return f'<li data-app="{k}"><a href="{href or "#" + k}"{extra} draggable="false">{icon(k)}<span class="nm">{name}</span></a></li>'
    def win(k, h, body, cls=""):
        return f'<section id="{k}" class="win {cls}"><div class="bar" aria-hidden="true"><i></i><i></i><i></i></div><div class="in"><h2>{h}</h2>{body}</div></section>'
    letters = "".join(f'<li><b>{t[k]}</b><span>{h}</span></li>' for k, h in (("u_1", "9:12"), ("u_2", "8:47"), ("u_3", "8:05")))
    looks = "".join(f'<label><input type="radio" name="look" value="{v}"{" checked" if v == "glass" else ""}><span class="sw {v}" aria-hidden="true"><i></i></span>{t[k]}</label>'
                    for v, k in (("glass", "l_1"), ("capsule", "l_2"), ("shelf", "l_3")))
    js = {k: t[k] for k in ("w_b", "w_b2", "u_new", "u_now", "u_none", "f_done", "f_gone", "remove", "d_empty")}
    data = " ".join(f'data-{k.replace("_", "-")}="{html.escape(v, quote=True)}"' for k, v in js.items())
    return f'''<!doctype html>
<html lang="{lang}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>{t["title"]}</title>
<meta name="description" content="{t["desc"]}">
<meta property="og:title" content="{t["title"]}">
<meta property="og:description" content="{t["desc"]}">
<meta property="og:type" content="website">
<meta property="og:url" content="{url}">
<meta property="og:image" content="{SITE}img/og-{lang}.png">
<meta name="twitter:card" content="summary_large_image">
<meta name="theme-color" content="#17343a">
<meta name="color-scheme" content="dark">
<link rel="canonical" href="{url}">
<link rel="alternate" hreflang="uk" href="{SITE}">
<link rel="alternate" hreflang="en" href="{SITE}en/">
<link rel="alternate" hreflang="x-default" href="{SITE}">
<link rel="icon" href="{root}img/icon.png" type="image/png">
<link rel="apple-touch-icon" href="{root}img/icon.png">
<link rel="preload" href="{root}fonts/fixel.woff2" as="font" type="font/woff2" crossorigin>
<link rel="stylesheet" href="{root}style.css">
</head>
<body {data}>
<a class="skip" href="#windows">{t["skip"]}</a>
{WALL}
<header><a class="logo" href="#home"><img src="{root}img/icon.png" alt="" width="32" height="32">{t["name"]}</a>
<nav><a href="{REPO}">GitHub</a><a href="{"en/" if lang == "uk" else "../"}" lang="{"en" if lang == "uk" else "uk"}" hreflang="{"en" if lang == "uk" else "uk"}">{t["other"]}</a></nav></header>
<main>
<section id="home" class="hero"><h1>{t["h1"]}</h1><p class="lead">{t["lead"]}</p>
<p class="get"><a class="btn" href="{DMG}">{t["get"]}</a><span>{t["meta"]}</span></p>
<p class="hint"><span class="fine">{t["hint"]}</span><span class="coarse">{t["hint_touch"]}</span></p></section>
{win("windows", t["w_h"], f'<p>{t["w_p"]}</p><button type="button" id="zoom" aria-pressed="false">{t["w_b"]}</button>')}
{win("unread", t["u_h"], f'<p>{t["u_p"]}</p><ul class="mail" id="mail" aria-live="polite">{letters}</ul><p class="row"><button type="button" id="send">{t["u_b"]}</button><button type="button" id="read" class="quiet">{t["u_c"]}</button></p>', "right")}
{win("files", t["f_h"], f'<p>{t["f_p"]}</p><div class="drop"><div class="file" id="file"><svg viewBox="0 0 160 100" aria-hidden="true"><rect width="160" height="100" fill="#e9b57c"/><circle cx="112" cy="46" r="14" fill="#fff0cf"/><path d="M0 66c30-14 52 4 80-6s50-14 80 0v40H0z" fill="#4d7567"/><path d="M0 82c40-12 90 8 160-4v22H0z" fill="#22443a"/></svg><b>{t["f_file"]}</b></div><div><p class="fine">{t["f_t"]}</p><p class="row"><button type="button" id="openfile">{t["f_open"]}</button><button type="button" id="binfile" class="quiet">{t["f_bin"]}</button></p><p id="fstate" role="status"></p></div></div>')}
{win("video", t["v_h"], f'<p>{t["v_p"]}</p><button type="button" id="play">{t["v_b"]}</button>', "right")}
{win("looks", t["l_h"], f'<p>{t["l_p"]}</p><fieldset class="looks"><legend class="sr">{t["a_looks"]}</legend>{looks}</fieldset><label class="size">{t["l_s"]}<input type="range" id="size" min="36" max="68" value="52"></label>')}
{win("real", t["r_h"], f'<p>{t["r_p"]}</p><img class="shot" src="{root}img/tray-{lang}.webp" width="2020" height="668" loading="lazy" decoding="async" alt="{t["r_alt"]}"><p class="small">{t["r_m"]}</p>', "wide")}
{win("install", t["i_h"], f'<ol><li>{t["i_1"]}</li><li>{t["i_2"]}</li><li>{t["i_3"]}</li><li>{t["i_4"]}</li></ol><p>{t["i_p"]}</p><p class="get"><a class="btn" href="{DMG}">{t["get"]}</a><span>{t["meta"]}</span></p>')}
{win("back", t["b_h"], f'<p>{t["b_p"]}</p>', "right")}
{win("limits", t["m_h"], "<ul>" + "".join(f'<li>{t["m_" + str(n)]}</li>' for n in range(1, 6)) + "</ul>")}
</main>
<footer><span>{t["foot"]}</span><a href="{REPO}">GitHub</a><a href="https://vymiry.com/{"" if lang == "uk" else "en/"}code/">{t["more"]}</a></footer>
<nav class="dock" id="dock" aria-label="{t["nav"]}"><div class="drawer" id="drawer" hidden><p class="dh">{t["arrow"]}</p><ul class="grid">{"".join(app(k) for k in rest)}{app("github", REPO, True)}</ul><p class="empty" hidden>{t["d_empty"]}</p><button type="button" id="reset" class="quiet" hidden>{t["reset"]}</button></div>
<div class="tray" id="tray"><ul class="apps">{"".join(app(k) for k in row)}</ul><span class="rule guestrule" hidden></span><ul class="guests"></ul><span class="rule" id="grip"></span><button type="button" class="arrow" id="arrow" aria-expanded="false" aria-controls="drawer" aria-label="{t["arrow"]}"><svg viewBox="0 0 12 20" aria-hidden="true"><path d="m2 2 8 8-8 8" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round"/></svg></button><span class="bin" id="bin" role="img" aria-label="{t["trash"]}"><svg viewBox="0 0 48 48" aria-hidden="true"><path class="junk" d="m13 14 6-7 6 5 5-6 6 8z" fill="#e6c58a"/><path d="M10 12h28l-3 28a3 3 0 0 1-3 2.700H16a3 3 0 0 1-3-2.700z" fill="#dfe5e1" fill-opacity=".55" stroke="#f4f7f5" stroke-opacity=".8" stroke-width="1.500"/><ellipse cx="24" cy="12" rx="14" ry="3" fill="#f4f7f5" fill-opacity=".5"/></svg></span></div></nav>
<div class="film" id="film" role="dialog" aria-modal="true" aria-label="{t["a_video"]}" hidden><div class="reel">{WALL.replace('id="sky"', 'id="sky2"').replace("#sky)", "#sky2)")}</div><button type="button" id="closefilm">{t["v_x"]}</button></div>
<script src="{root}tray.js" defer></script>
</body>
</html>
'''

for lang, out in (("uk", DOCS / "index.html"), ("en", DOCS / "en" / "index.html")):
    out.parent.mkdir(exist_ok=True)
    out.write_text(page(lang), encoding="utf-8")
    print("wrote", out.relative_to(DOCS.parent))
