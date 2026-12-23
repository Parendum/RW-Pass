"""Generate the bilingual site with Python 3.10+ and no network access."""
from pathlib import Path
from html import escape
import argparse
import shutil
from sources import CHROME, export
import xml.etree.ElementTree as ET

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
OUT = ROOT / 'artifacts' / 'website'
REPO = 'https://github.com/Parendum/RW-Pass'
MAC_VERSION = '1.1.0'
MAC_RELEASE = f'{REPO}/releases/tag/v{MAC_VERSION}'
MAC_DMG = f'{REPO}/releases/download/v{MAC_VERSION}/RW-Pass-{MAC_VERSION}-macos-universal.dmg'
PAGES = 'https://parendum.github.io/RW-Pass/'
DOMAIN = 'rwpass.parendum.com'
CUSTOM = 'https://' + DOMAIN + '/'
FIREFOX = '154903ce964f3c2058485adac8c2444ed2b99677'
LANGS = ('es', 'en')
# Path, Spanish label, English label.
ROUTES = {
    'home': ('', 'Inicio', 'Home'),
    'downloads': ('downloads/', 'Descargas', 'Downloads'),
    'security': ('security/', 'Seguridad', 'Security'),
    'privacy': ('privacy/', 'Privacidad', 'Privacy'),
    'support': ('support/', 'Soporte', 'Support'),
    'browser': ('browser/privacy/', 'Privacidad de RW Pass Browser', 'RW Pass Browser privacy'),
    'delete': ('data-deletion/', 'Eliminación de datos', 'Data deletion'),
    'licenses': ('licenses/', 'Licencias', 'Licenses'),
    'terms': ('terms/', 'Términos de uso', 'Terms of use'),
    'legal': ('legal/', 'Aviso legal', 'Legal notice'),
}
ICONS = {
    'globe': '<circle cx="12" cy="12" r="9"/><ellipse cx="12" cy="12" rx="4" ry="9"/><path d="M3 12h18"/>',
    'code': '<path d="m7 7-5 5 5 5m10-10 5 5-5 5M14 4l-4 16"/>',
    'down': '<path d="M12 3v12m-5-5 5 5 5-5M4 15v4a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-4"/>',
    'arrow': '<path d="M4 12h16m-6-6 6 6-6 6"/>',
    'external': '<path d="M5 19 19 5M6 5h13v13"/>',
    'lock': '<rect x="4" y="10" width="16" height="11" rx="3"/><path d="M7.5 10V7a4.5 4.5 0 0 1 9 0v3M12 14v3"/>',
    'shield': '<path d="M12 2c2 2 6 3 9 4 0 8-2 13-9 16C5 19 3 14 3 6c3-1 7-2 9-4Z"/><path d="m8 12 3 3 5-6"/>',
    'sync': '<path d="M3 11a9 9 0 0 1 15-6l3 3m0-6v6h-6M21 13a9 9 0 0 1-15 6l-3-3m0 6v-6h6"/>',
    'key': '<circle cx="7.5" cy="12" r="5"/><path d="M13 12h9m-2 0v4m-4-4v3"/>',
    'window': '<rect x="2" y="4" width="20" height="16" rx="3"/><path d="M2 9h20M6 6.5h.2M9 6.5h.2M7 14.5h.2m4.8 0h.2m4.8 0h.2"/>',
}


def icon(name):
    return ('<svg class="icon" aria-hidden="true" viewBox="0 0 24 24" fill="none" '
            'stroke="currentColor" stroke-width="1.8" stroke-linecap="round" '
            'stroke-linejoin="round">' + ICONS[name] + '</svg>')


def route(lang, key):
    return ('en/' if lang == 'en' else '') + ROUTES[key][0]


def render(base, lang, key):
    es = lang == 'es'
    other = 'en' if es else 'es'
    folder = route(lang, key)
    url = base + folder
    root = '../' * folder.count('/') or './'
    def tr(a, b):
        return a if es else b
    def link(k, text=None):
        current = ' aria-current="page"' if k == key else ''
        label = text or ROUTES[k][1 if es else 2]
        return f'<a href="{root}{route(lang, k)}"{current}>{label}</a>'

    title, summary, fragment = (HERE / lang / (key + '.html')).read_text().split('\n', 2)
    fragment = fragment.replace("{{notices}}", (HERE / "notices.html").read_text())
    title_tag = escape(title + ' · RW Pass')
    meta = escape(summary)
    alternate = ''.join(f'<link rel="alternate" hreflang="{loc}" href="{base}{route(loc, key)}">\n'
                        for loc in (*LANGS, 'x-default'))
    for k in ROUTES:
        fragment = fragment.replace('{{' + k + '}}', root + route(lang, k))
    for name in ICONS:
        fragment = fragment.replace('{{i:' + name + '}}', icon(name))
    links = {
        'repo': REPO, 'chrome': CHROME, 'firefox': FIREFOX, 'static': root+'static/',
        'mac_version': MAC_VERSION, 'mac_release': MAC_RELEASE, 'mac_dmg': MAC_DMG,
    }
    for name, value in links.items():
        fragment = fragment.replace('{{' + name + '}}', value)
    if '{{' in fragment:
        raise ValueError(f'Unresolved reference in {lang}/{key}')
    brand = link('home', f'<img src="{root}static/rw-pass.svg" width="38" height="38" alt="">RW Pass')
    nav = ''.join(link(k) for k in ('downloads', 'security', 'privacy', 'support'))
    if key == 'home':
        body = fragment
    else:
        body = f"""<div class="wrap document"><article>
        <div class="crumb">{link('home', 'RW Pass')} / {ROUTES[key][1 if es else 2]}</div>
        <h1>{escape(title)}</h1><p class="lead">{meta}</p>
        {fragment}
        </article><aside><h2>{tr('Más información','Learn more')}</h2>
        {''.join(link(k) for k in ROUTES if k != 'home' and k != key)}
        </aside></div>"""
    groups = [(tr('Producto','Product'), ('downloads','security','support','licenses')),
              (tr('Privacidad','Privacy'), ('privacy','browser','delete')),
              (tr('Información legal','Legal'), ('terms','legal'))]
    footer = ''.join('<div><h2>'+label+'</h2>'+''.join(
        link(k, tr('Privacidad de la app','App privacy') if k == 'privacy' else None)
        for k in keys)+'</div>' for label, keys in groups)
    return f"""<!doctype html>
<html lang="{lang}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="no-referrer">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'self'; img-src 'self'; font-src 'self'; base-uri 'none'; form-action 'none'">
<title>{title_tag}</title>
<meta name="description" content="{meta}">
<meta name="theme-color" content="#062526">
<link rel="canonical" href="{url}">
{alternate}<meta property="og:url" content="{url}">
<meta property="og:locale" content="{tr('es_ES','en_US')}">
<meta property="og:type" content="website">
<meta property="og:site_name" content="RW Pass">
<meta property="og:title" content="{title_tag}">
<meta property="og:description" content="{meta}">
<meta property="og:image" content="{base}static/rw-pass.png">
<meta property="og:image:alt" content="RW Pass">
<link rel="icon" href="{root}static/rw-pass.svg" type="image/svg+xml">
<link rel="apple-touch-icon" href="{root}static/rw-pass.png">
<link rel="stylesheet" href="{root}static/site.css">
</head>
<body>
<a href="#main" class="skip">{tr('Saltar al contenido','Skip to content')}</a>
<header><div class="wrap top">
<div class="brand">{brand}</div>
<nav aria-label="{tr('Principal','Main')}">{nav}</nav>
<div class="tools">
<a lang="{other}" hreflang="{other}" href="{root}{route(other,key)}" aria-label="{tr('EN · English','ES · Español')}">{icon('globe')}{other.upper()}</a>
<a class="git" href="{REPO}">GitHub {icon('external')}</a>
</div></div></header>
<main id="main">{body}</main>
<footer><div class="wrap bottom">
<div><div class="brand">{brand}</div><p>© 2026 <a href="https://parendum.com/">Parendum OÜ</a></p></div>
{footer}</div></footer>
</body></html>
"""


def build(base):
    if OUT.exists():
        shutil.rmtree(OUT)
    shutil.copytree(HERE / 'static', OUT / 'static')
    export(ROOT, OUT / "static")
    for logo in ('rw-pass.svg', 'rw-pass.png'):
        shutil.copy(ROOT / 'assets' / logo, OUT / 'static')
    for src, name in [('LICENSE', 'MIT'), ('browser/extension/LICENSE', 'GPLv3'),
                      ('core/vendor/keepass/LICENSE', 'keepass-rs'),
                      ('app/assets/licenses/RUST-GENERATOR.txt', 'generator')]:
        shutil.copy(ROOT / src, OUT / 'static' / (name + '.txt'))
    (OUT / '.nojekyll').touch()
    if base == CUSTOM:
        (OUT / 'CNAME').write_text(DOMAIN + '\n')
    sitemap = ET.Element('urlset', xmlns='http://www.sitemaps.org/schemas/sitemap/0.9')
    for lang in LANGS:
        for key in ROUTES:
            path = route(lang, key)
            dest = OUT / path
            dest.mkdir(exist_ok=True, parents=True)
            (dest / 'index.html').write_text(render(base, lang, key))
            ET.SubElement(ET.SubElement(sitemap, 'url'), 'loc').text = base + path
    ET.ElementTree(sitemap).write(OUT / 'sitemap.xml', encoding='utf-8', xml_declaration=True)
    (OUT / 'robots.txt').write_text(f'User-agent: *\nAllow: /\nSitemap: {base}sitemap.xml\n')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--custom-domain', action=argparse.BooleanOptionalAction, default=True)
    build(CUSTOM if parser.parse_args().custom_domain else PAGES)
