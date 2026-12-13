"""Draws Chitgram iOS's logo images with Android's own drawing code (D:/ChitgramBuild/tools/make_logo.py and
make_row_icons.py), so both apps carry the same "Neon C" (Android 1.0.18, chosen by the owner on 2026-12-10).

    python submodules/ChitgramCore/Tools/make_ios_logo.py . [--sheet out.png]

Writes the home screen icon (Chitgram.icon), the 18 alternate icons, the intro/About/QR logo (novagram_logo), the
Premium mark's blue tile and its C, and the neon gear and star of the two Settings rows.
"""
import importlib.util
import json
import os
import shutil
import sys

from PIL import Image

TOOLS = 'D:/ChitgramBuild/tools/'
root = sys.argv[1].rstrip('/') + '/'

spec = importlib.util.spec_from_file_location('make_logo', TOOLS + 'make_logo.py')
logo = importlib.util.module_from_spec(spec)
spec.loader.exec_module(logo)

# make_row_icons.py writes into Android's res/ when imported (its last line calls main()): run only its definitions.
row_source = open(TOOLS + 'make_row_icons.py', encoding='utf-8').read()
row_source = row_source[:row_source.rindex('\nmain()')]
rows = {}
exec(compile(row_source, 'make_row_icons.py', 'exec'), rows)

K = logo.K
written = []


def save_png(path, im):
    os.makedirs(os.path.dirname(root + path), exist_ok=True)
    im.save(root + path, 'PNG', optimize=True)
    written.append(path)


# 1. The home screen icon (Icon Composer bundle): the near-black fill and the neon C as its one layer, 120 design
#    units across the 1024 canvas as on Android's square icon.
save_png('Telegram/Telegram-iOS/Chitgram.icon/Assets/Glyph.png', logo.mark(1024, 1024 / 120.0, 'neon'))
icon_json_path = root + 'Telegram/Telegram-iOS/Chitgram.icon/icon.json'
icon_json = json.load(open(icon_json_path, encoding='utf-8'))
near_black = 'srgb:%.5f,%.5f,%.5f,1.00000' % tuple(c / 255.0 for c in K)
icon_json['fill'] = {'linear-gradient': [near_black, near_black]}
with open(icon_json_path, 'w', encoding='utf-8', newline='\n') as f:
    json.dump(icon_json, f, indent=2)
    f.write('\n')
written.append('Telegram/Telegram-iOS/Chitgram.icon/icon.json')

# 2. The alternate icons: the first is the app's own (neon), the others Android's colours with the "soft" C.
SIZES = {'@2x': 120, '@3x': 180, 'Ipad': 76, 'Ipad@2x': 152, 'LargeIpad@2x': 167,
         'NotificationIcon': 20, 'NotificationIcon@2x': 40, 'NotificationIcon@3x': 60}
NAMES = ['Default', 'Amethyst', 'Emerald', 'Crimson', 'Mint', 'Violet', 'Cherry', 'Gold', 'Green', 'Jade', 'Sky',
         'Indigo', 'Premium', 'Fire', 'Ocean', 'Sunset', 'Black', 'Coffee']
for name in NAMES:
    folder = 'Telegram/Telegram-iOS/Chitgram%sIcon.alticon/' % name
    for suffix, size in SIZES.items():
        if name == 'Default':
            im = logo.icon(size, [K], 'square', 'neon')
        else:
            im = logo.icon(size, logo.VARIANTS[name.lower()], 'square', 'soft')
        if suffix.startswith('NotificationIcon'):
            filename = 'Chitgram%sNotificationIcon%s.png' % (name, suffix[len('NotificationIcon'):])
        else:
            filename = 'Chitgram%sIcon%s.png' % (name, suffix)
        save_png(folder + filename, im.convert('RGB'))

# 3. The intro screen's logo, also the source of the login QR's centre and of About.
for suffix, size in (('', 256), ('@2x', 512), ('@3x', 768)):
    save_png('Telegram/Telegram-iOS/Resources/intro/novagram_logo%s.png' % suffix, logo.icon(size, [K], 'squircle', 'neon'))

# 4. The Premium mark: still a blue tile, now with the white C (Android chitgram_badge_tile).
ASSETS = 'submodules/TelegramUI/Images.xcassets/Chitgram/'
save_png(ASSETS + 'BadgeTile.imageset/chitgram_badge_tile.png', logo.icon(192, [logo.BLUE], 'squircle', 'plain', 1.06))
CONTENTS = '{\n  "images" : [\n    {\n      "filename" : "%s",\n      "idiom" : "universal",\n      "scale" : "3x"\n    }\n  ],\n  "info" : {\n    "author" : "xcode",\n    "version" : 1\n  }\n}\n'


def imageset(name, filename, im):
    save_png(ASSETS + name + '.imageset/' + filename, im)
    with open(root + ASSETS + name + '.imageset/Contents.json', 'w', encoding='utf-8', newline='\n') as f:
        f.write(CONTENTS % filename)



# 4b. The mark's C alone, white on nothing, laid out exactly as in the tile: the animated mark draws its lime and pink
#     doubles from it (Android chitgram_badge_glyph, ChitgramBadgeDrawable).
imageset('BadgeGlyph', 'chitgram_badge_glyph.png', logo.mark(192, 192 / 120.0 * 1.06, 'plain'))

# 5. The two Settings rows: a neon gear and a neon star; the gold icon is retired.
imageset('SettingsNeon', 'chitgram_settings_neon.png', rows['icon']('gear'))
imageset('PremiumNeon', 'chitgram_premium_neon.png', rows['icon']('star'))
gold = root + ASSETS + 'SettingsGold.imageset'
if os.path.isdir(gold):
    shutil.rmtree(gold)
    written.append('removed ' + ASSETS + 'SettingsGold.imageset')

print('\n'.join(written[:3] + ['...'] + written[-8:]))
print(len(written), 'files')

if '--sheet' in sys.argv:
    out = Image.new('RGB', (1100, 560), (120, 124, 132))
    x = 10
    for path in ['Telegram/Telegram-iOS/Resources/intro/novagram_logo.png']:
        im = Image.open(root + path).convert('RGBA').resize((180, 180), Image.LANCZOS)
        out.paste(im, (x, 10), im)
    glyph = Image.open(root + 'Telegram/Telegram-iOS/Chitgram.icon/Assets/Glyph.png').resize((180, 180), Image.LANCZOS)
    bg = Image.new('RGBA', (180, 180), K + (255,))
    bg.alpha_composite(glyph)
    out.paste(bg, (200, 10))
    for i, name in enumerate(['SettingsNeon.imageset/chitgram_settings_neon.png', 'PremiumNeon.imageset/chitgram_premium_neon.png',
                              'BadgeTile.imageset/chitgram_badge_tile.png']):
        im = Image.open(root + ASSETS + name).convert('RGBA').resize((120, 120), Image.LANCZOS)
        out.paste(im, (400 + i * 130, 10), im)
    for i, name in enumerate(NAMES):
        im = Image.open(root + 'Telegram/Telegram-iOS/Chitgram%sIcon.alticon/Chitgram%sIcon@2x.png' % (name, name))
        out.paste(im.resize((100, 100)), (10 + (i % 9) * 120, 220 + (i // 9) * 120))
    out.save(sys.argv[sys.argv.index('--sheet') + 1])
