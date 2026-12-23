"""Check either the generated files or a public deployment without authentication."""
from concurrent.futures import ThreadPoolExecutor
from html.parser import HTMLParser
from urllib.parse import urljoin, urlsplit
from urllib.request import urlopen
import argparse
import xml.etree.ElementTree as ET
from build import OUT, ROUTES, LANGS, PAGES, CUSTOM, MAC_DMG, MAC_RELEASE, route


class Page(HTMLParser):
    def __init__(self):
        super().__init__()
        self.tags = []

    def handle_starttag(self, tag, attrs):
        self.tags.append((tag, dict(attrs)))


def check(live=False):
    base = CUSTOM if (OUT / 'CNAME').exists() else PAGES
    files = {f.relative_to(OUT).as_posix(): f.read_bytes() for f in OUT.rglob('*') if f.is_file()}
    pages = {route(lang, k) for k in ROUTES for lang in LANGS}
    sitemap = ET.fromstring(files['sitemap.xml'])
    assert {node.text for node in sitemap.iterfind('.//{*}loc')} == {base+s for s in pages}
    assert (base+'sitemap.xml').encode() in files['robots.txt']
    fragments = []
    ids = {}
    for folder in pages:
        page = Page()
        page.feed(files[folder+'index.html'].decode())
        ids[folder] = {a['id'] for t,a in page.tags if 'id' in a}
        assert sum(t == 'h1' for t,a in page.tags) == 1
        assert [a['href'] for t,a in page.tags if a.get('rel')=='canonical'] == [base+folder]
        assert {a['hreflang'] for t,a in page.tags if a.get('rel')=='alternate'} == {'es','en','x-default'}
        assert any(a.get('property')=='og:image' for t,a in page.tags)
        if folder in {route(lang, k) for lang in LANGS for k in ('home', 'downloads')}:
            links = {a.get('href') for t,a in page.tags if t == 'a'}
            assert MAC_DMG in links, folder
            if folder.endswith('downloads/'):
                assert {MAC_DMG+'.sha256', MAC_RELEASE} <= links, folder
        for t,attrs in page.tags:
            assert t not in ('script','iframe','form','input')
            href = attrs.get('href') or attrs.get('src') or ''
            if not href or href.startswith('mailto:'):
                continue
            url = urljoin(base+folder, href)
            assert url.startswith('https://'), url
            if not url.startswith(base):
                assert t == 'a', url
                continue
            target = urlsplit(url[len(base):])
            assert target.path in pages or target.path in files, url
            if target.fragment:
                fragments.append((target.path, target.fragment))
    for folder, fragment in fragments:
        assert fragment in ids[folder], (folder, fragment)
    if live:
        def verify(path):
            address = base + path.removesuffix('index.html')
            with urlopen(address, timeout=30) as response:
                assert response.url == address and response.read() == files[path], address
        with ThreadPoolExecutor(max_workers=5) as pool:
            list(pool.map(verify, [p for p in files if p not in ('CNAME', '.nojekyll')]))
    print(f'OK: {len(pages)} pages, {len(files)} files, {base}, live={live}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--live', action='store_true')
    check(parser.parse_args().live)
