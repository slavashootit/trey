<p align="center"><img src="docs/img/icon.png" width="112" alt="Іконка Трея"></p>
<h1 align="center">Трей</h1>
<p align="center">Ряд програм унизу екрана замість системного Dock.<br>
<a href="https://github.com/slavashootit/trey/releases/latest/download/Trey.dmg"><b>Завантажити для Mac</b></a> · <a href="https://slavashootit.github.io/trey/">Спробувати на сайті</a> · <a href="#english">English</a></p>

![Трей із відкритою бічною панеллю](docs/img/tray-uk.webp)

Коли в Dock назбирується зо три десятки програм, потрібну доводиться шукати очима. У Треї внизу екрана стоять лише щоденні, решта чекає в бічній панелі за стрілкою. Відкрив програму з панелі, і вона стає в кінець ряду. Закрив, і вона повертається на місце.

## Що вміє

- **Не закриває вікна.** Смуга внизу екрана лишається вільною, розгорнуті вікна стають над треєм.
- **Показує непрочитане.** Червоні лічильники Пошти, Telegram чи Slack видно просто на іконках.
- **Відкриває файли.** Перетягни фото на іконку Photoshop. На кошик можна кинути файл або диск, щоб вийняти його.
- **Ховається під час відео.** YouTube чи фільм на весь екран, і трея не видно. Згорнув відео, він повертається.
- **Показує вікна програми.** Натисни іконку правою кнопкою і вибери потрібне, навіть якщо воно згорнуте. Там само можна завершити програму, а якщо вона зависла, то й примусово.
- **Міняє розмір і вигляд.** Потягни край ряду вгору або вниз. Виглядів три: «Скло», «Капсула» і «Полиця» на всю ширину екрана.

![Скло, капсула й полиця](docs/img/looks.webp)

Переставити програми можна мишею, у ряду й між рядом і панеллю. Щоб прибрати іконку, потягни її вгору. Сама програма лишається на Маку.

Трей займає близько 20 МБ пам'яті й у спокої майже не навантажує процесор.

## Встановлення

Потрібен Mac з Apple Silicon і macOS 14 або новіша. Вигляд «Скло» справжній від macOS 26, на старіших він матовий.

1. Завантаж `Trey.dmg` і перетягни Трей в Applications.
2. Платного сертифіката Apple в мене немає, тож macOS перепитає. Відкрий «Системні параметри», «Конфіденційність і безпека», і натисни «Все одно відкрити».
3. Дозволь Трею рухати вікна. На macOS 27.3 і новіших натисни «+», вибери Трей, потім «Обхід системних захистів» (не «Оберіть програми») і підтвердь попередження; на старіших увімкни його в списку. Попередження суворі, бо з цим дозволом програма може керувати всім Маком. Без нього трей запускає програми, але не посуває вікна й не показує лічильників.
4. macOS ще спитає про доступ до Finder. Так Трей дізнається, чи повний кошик, і очищає його.

Під час першого запуску Трей бере програми з твого Dock: перші вісім стають у ряд, решта в панель.

## Як повернути Dock

Натисни значок трея вгорі екрана й вибери «Вийти». Dock повернеться з тими налаштуваннями, які були. Якщо Трей закрили примусово, він за кілька секунд запуститься знову, а якщо не зможе, поверне Dock сам.

На крайній випадок є команда для Термінала:

```bash
defaults write com.apple.dock autohide -bool false; defaults delete com.apple.dock autohide-delay; killall Dock
```

## Обмеження

- Перевірено на MacBook Pro з M4 Pro і macOS 27.2, із зовнішнім монітором. На macOS 14, 15 і 26 я його не запускав. Якщо щось не так, напиши в [Issues](https://github.com/slavashootit/trey/issues).
- Трей стоїть лише внизу й лише на головному екрані.
- В інтернет Трей ходить тільки по нову версію на GitHub.

## Збірка з коду

Потрібні Xcode Command Line Tools.

```bash
./build.sh             # збирає, ставить /Applications/Трей.app і запускає
scripts/package.sh     # готує dist/Trey.dmg і dist/Trey.zip
```

Без власного сертифіката підпис тимчасовий, і після кожної збірки macOS забиратиме дозволи.

<a name="english"></a>

# Tray

A row of apps at the bottom of the screen instead of the system Dock. The app is called «Трей», Ukrainian for “tray”, and its interface is in English unless your Mac is set to Ukrainian.

[**Download for Mac**](https://github.com/slavashootit/trey/releases/latest/download/Trey.dmg) · [Try it on the site](https://slavashootit.github.io/trey/en/)

![Tray with its drawer open](docs/img/tray-en.webp)

With thirty apps in the Dock you hunt for the one you need. In Tray only the everyday ones stand at the bottom of the screen, and the rest wait in a drawer behind the arrow. Open an app from the drawer and it joins the end of the row. Close it and it goes back.

- **Windows stay clear of it.** The strip at the bottom is kept free, and zoomed windows stop above the tray.
- **Unread counts** from Mail, Telegram or Slack show on the icons.
- **Drop files on icons** to open them. Drop a file on the Trash, or a disk to eject it.
- **It leaves for full-screen video**, then comes back.
- **Right-click an icon** to pick one of the app's windows, even a minimized one, or to quit the app. If it hangs, Force Quit is right there.
- **Drag the edge of the row** up or down to resize it. There are three looks: Glass, Capsule and a full-width Shelf.

Drag icons to rearrange them, in the row or between the row and the drawer. Drag one upwards to remove it. The app itself stays on your Mac.

Tray uses about 20 MB of memory and next to no processor time when idle.

## Install

You need a Mac with Apple Silicon and macOS 14 or later. The Glass look is real Liquid Glass from macOS 26, and a frosted one before that.

1. Download `Trey.dmg` and drag Трей to Applications.
2. I don't have a paid Apple certificate, so macOS will ask twice. Open System Settings, Privacy & Security, and click Open Anyway.
3. Let Tray move windows. On macOS 27.3 and later, click “+”, pick Трей, choose Override System Protections (not Choose Apps) and confirm the warnings; on older versions, switch it on in the list. The warnings are strict because an app with this permission can control the whole Mac. Without it the tray opens apps but can't move windows or show unread counts.
4. macOS will also ask about Finder. That is how Tray knows whether the Trash is full, and empties it.

On first launch Tray takes the apps from your Dock: the first eight go to the row, the rest to the drawer.

## Getting the Dock back

Click the tray icon at the top of the screen and choose Quit. The Dock returns with the settings it had. If Tray is force-quit it starts again within seconds, and if it can't, it puts the Dock back.

As a last resort, in Terminal:

```bash
defaults write com.apple.dock autohide -bool false; defaults delete com.apple.dock autohide-delay; killall Dock
```

## Limits

- Tested on a MacBook Pro with M4 Pro and macOS 27.2, with an external display. I have not run it on macOS 14, 15 or 26. If something is off, open an [issue](https://github.com/slavashootit/trey/issues).
- It stands only at the bottom, and only on the main display.
- It goes online only to look for a new version on GitHub.

MIT license.
