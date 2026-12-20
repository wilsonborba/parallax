"""End-to-end checks for the published DOM site using Chromium's debugging protocol.

Run with websocket-client installed and PARALLAX_BROWSER_TEST=1. The build and
browser profiles stay in .cache/backend-159; no production service is touched.
"""
import datetime
import functools
import http.server
import json
import os
from pathlib import Path
import shutil
import subprocess
import threading
import time
import unittest
import urllib.request

try:
    import websocket
except ImportError:
    websocket = None

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT.parent / '.cache/backend-159/site-test'


class SiteHandler(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        if self.path == '/v1' or self.path.startswith('/v1/'):
            self.path = '/index.html'
        super().do_GET()

    def log_message(self, *_args):
        pass


@unittest.skipUnless(os.environ.get('PARALLAX_BROWSER_TEST') == '1' and websocket,
                     'Set PARALLAX_BROWSER_TEST=1 and install websocket-client')
class SiteBrowserTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        chrome = shutil.which('google-chrome')
        if not chrome:
            raise unittest.SkipTest('Chrome is unavailable')
        CACHE.mkdir(parents=True, exist_ok=True)
        cls.output = CACHE / 'site'
        env = {**os.environ, 'PARALLAX_WEB_OUTPUT': str(cls.output),
               'PARALLAX_DEPLOYED_AT': '2026-12-15T16:16:56+07:00'}
        subprocess.run(['python3', str(ROOT / 'scripts/build_release.py')], env=env, check=True)
        handler = functools.partial(SiteHandler, directory=str(cls.output))
        cls.server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), handler)
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()
        cls.base = f'http://127.0.0.1:{cls.server.server_port}'
        profile = CACHE / 'chrome-profile'
        shutil.rmtree(profile, ignore_errors=True)
        cls.browser = subprocess.Popen([
            chrome, '--headless=new', '--no-sandbox', '--disable-gpu', '--disable-extensions',
            '--remote-debugging-port=0', '--remote-allow-origins=*',
            f'--user-data-dir={profile}', 'about:blank',
        ], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        active_port = profile / 'DevToolsActivePort'
        for _ in range(100):
            if active_port.exists():
                break
            time.sleep(.1)
        port = active_port.read_text().splitlines()[0]
        tabs = json.load(urllib.request.urlopen(f'http://127.0.0.1:{port}/json/list'))
        tab = next(item for item in tabs if item.get('type') == 'page' and item.get('url') == 'about:blank')
        cls.socket = websocket.create_connection(tab['webSocketDebuggerUrl'], timeout=10)
        cls.message_id = 0
        cls.command('Page.enable')
        cls.command('Runtime.enable')

    @classmethod
    def tearDownClass(cls):
        cls.socket.close()
        cls.browser.terminate()
        cls.browser.wait(timeout=10)
        cls.server.shutdown()
        cls.server.server_close()

    @classmethod
    def command(cls, method, params=None):
        cls.message_id += 1
        number = cls.message_id
        cls.socket.send(json.dumps({'id': number, 'method': method, 'params': params or {}}))
        while True:
            data = json.loads(cls.socket.recv())
            if data.get('id') == number:
                if 'error' in data:
                    raise AssertionError(data['error'])
                return data.get('result', {})

    @classmethod
    def js(cls, expression):
        result = cls.command('Runtime.evaluate', {'expression': expression, 'returnByValue': True})
        if 'exceptionDetails' in result:
            raise AssertionError(result['exceptionDetails'])
        return result['result'].get('value')

    @classmethod
    def wait_for(cls, expression):
        for _ in range(100):
            if cls.js(expression):
                return
            time.sleep(.05)
        raise AssertionError(f"Timed out: {expression}; state={cls.js('[location.href, document.readyState, document.body && document.body.innerText.slice(0, 300)]')}")

    @classmethod
    def visit(cls, path):
        cls.command('Page.navigate', {'url': cls.base + path})
        cls.wait_for("document.readyState === 'complete' && !!document.querySelector('main h1')")

    def test_routes_reflow_locales_and_preferences(self):
        routes = ['home', 'quest', 'features', 'architecture', 'setup', 'protocol', 'roadmap', 'community', 'download', 'downloads']
        for width in (320, 390, 768, 810, 1024, 1440):
            self.command('Emulation.setDeviceMetricsOverride', {'width': width, 'height': 900, 'deviceScaleFactor': 1, 'mobile': False})
            self.visit('/v1/home')
            for lang in ('en', 'pt', 'th'):
                self.js(f"document.querySelector('#language').value='{lang}'; document.querySelector('#language').dispatchEvent(new Event('change'))")
                self.wait_for(f"document.documentElement.lang === '{lang}'")
                hero = self.js("document.querySelector('.hero-copy h1').innerText").lower()
                intro = self.js("document.querySelector('.hero-copy p').innerText").lower()
                for product in ('linux', 'mac', 'meta quest'):
                    self.assertIn(product, hero, (width, lang, hero))
                    self.assertIn(product, intro, (width, lang, intro))
                for selector in ('meta[name=description]', 'meta[property=\"og:title\"]',
                                 'meta[property=\"og:description\"]', 'meta[name=\"twitter:title\"]'):
                    value = self.js(f"document.querySelector('{selector}').content").lower()
                    for product in ('linux', 'mac', 'meta quest'):
                        self.assertIn(product, value, (lang, selector, value))
                font_ready = self.command('Runtime.evaluate', {
                    'expression': "document.fonts.ready.then(() => [...document.fonts].map(f => ({family:f.family,status:f.status})))",
                    'awaitPromise': True, 'returnByValue': True,
                })['result']['value']
                self.assertTrue(any(f['family'] == 'Ubuntu Sans' and f['status'] == 'loaded' for f in font_ready), font_ready)
                self.assertIn('Ubuntu Sans', self.js("getComputedStyle(document.querySelector('h1')).fontFamily"))
                self.assertIn('Ubuntu Sans', self.js("getComputedStyle(document.querySelector('button')).fontFamily"))
                if lang == 'th':
                    self.assertTrue(any(f['family'] == 'Noto Sans Thai' and f['status'] == 'loaded' for f in font_ready), font_ready)
                for route in routes:
                    self.visit('/v1/' + route)
                    self.wait_for(f"document.documentElement.lang === '{lang}'")
                    dimensions = self.js('''(() => ({width: innerWidth, scroll: document.documentElement.scrollWidth,
                        nested: [...document.querySelectorAll('body *')].filter(e => {
                          const s = getComputedStyle(e);
                          return ['auto','scroll'].includes(s.overflowY) && e.scrollHeight > e.clientHeight + 1;
                        }).map(e => e.tagName)}))()''')
                    self.assertLessEqual(dimensions['scroll'], dimensions['width'], (width, lang, route, dimensions, self.js("[...document.querySelectorAll('body *')].filter(e=>e.getBoundingClientRect().right>innerWidth).map(e=>[e.tagName,e.className,e.textContent.slice(0,60),e.getBoundingClientRect().right])")))
                    self.assertEqual([], dimensions['nested'], (width, lang, route, dimensions))
                    self.assertEqual(1, self.js("document.querySelectorAll('main h1').length"))
                    prohibited_controls = self.js('''[...document.querySelectorAll('button, a')]
                        .map(el => ({tag: el.tagName, id: el.id, text: el.textContent}))
                        .filter(item => /[\\u2192\\u2197\\u25d0\\u2630\\ufe0e\\ufe0f\\u2600-\\u27bf]|\\p{Extended_Pictographic}/u.test(item.text))''')
                    self.assertEqual([], prohibited_controls, (width, lang, route, prohibited_controls))
                    self.assertTrue(self.js("!!document.querySelector('#theme svg') && !!document.querySelector('#theme').getAttribute('aria-label')"))
                    self.assertTrue(self.js("!!document.querySelector('#menu-button svg') && !!document.querySelector('#menu-button').getAttribute('aria-label')"))
                    if width >= 768:
                        geometry = self.js('''(() => {
                          const r = s => document.querySelector(s).getBoundingClientRect();
                          const brand = r('.brand'), nav = r('#desktop-nav'), controls = r('.header-controls');
                          return {brandRight:brand.right, navLeft:nav.left, navRight:nav.right, controlsLeft:controls.left,
                            brandTop:brand.top, controlsTop:controls.top, headerBottom:r('.header-inner').bottom};
                        })()''')
                        self.assertLessEqual(geometry['brandRight'], geometry['navLeft'], (width, lang, geometry))
                        self.assertLessEqual(geometry['navRight'], geometry['controlsLeft'], (width, lang, geometry))
                self.visit('/v1/home')
            if width >= 768:
                self.assertTrue(self.js("getComputedStyle(document.querySelector('#desktop-nav')).display !== 'none'"))
            if width <= 390:
                self.assertTrue(self.js("getComputedStyle(document.querySelector('#menu-button')).display !== 'none'"))
                self.js("document.querySelector('#menu-button').click()")
                self.assertEqual('true', self.js("document.querySelector('#menu-button').getAttribute('aria-expanded')"))
                self.assertTrue(self.js("document.querySelector('.brand').getBoundingClientRect().right <= document.querySelector('.header-controls').getBoundingClientRect().left"))
                self.assertTrue(self.js("document.querySelector('.brand span').getBoundingClientRect().height < 26"))
        self.js("document.querySelector('#theme').click()")
        selected_theme = self.js('document.documentElement.dataset.theme')
        self.visit('/v1/home')
        self.assertEqual(selected_theme, self.js('document.documentElement.dataset.theme'))
        self.assertEqual('th', self.js('document.documentElement.lang'))

    def test_downloads_links_navigation_and_document_scroll(self):
        self.command('Emulation.setDeviceMetricsOverride', {'width': 1440, 'height': 700, 'deviceScaleFactor': 1, 'mobile': False})
        self.visit('/v1/home')
        self.js("document.querySelector('#language').value='en'; document.querySelector('#language').dispatchEvent(new Event('change'))")
        self.wait_for("document.documentElement.lang === 'en'")
        self.assertTrue(self.js("document.querySelector('.brand img').naturalWidth > 0"))
        self.assertGreater(self.js('document.documentElement.scrollHeight'), self.js('innerHeight'))
        self.js('window.scrollTo(0, 400)')
        self.wait_for('scrollY > 0')
        self.js("document.querySelector('.actions a').click()")
        self.wait_for("location.pathname === '/v1/download' && document.querySelectorAll('.download-list a[href]').length === 4")
        links = self.js("[...document.querySelectorAll('.download-list a[href]')].map(a => a.href)")
        for name in ('parallax-quest.apk', 'parallax-host_0.3.0_amd64.deb', 'parallax-macos-experimental-arm64.tar.gz', 'parallax-macos-experimental-x86_64.tar.gz'):
            self.assertTrue(any(link.endswith('/' + name) for link in links), name)
        self.assertEqual(1, self.js("document.body.innerText.split('curl -fsSL https://parallax.asodya.com/install.sh | bash').length - 1"))
        self.assertEqual('#install', self.js('location.hash'))
        self.assertIn('macOS', self.js("document.querySelector('#install').innerText"))
        self.assertIn('Linux', self.js("document.querySelector('#install').innerText"))
        self.assertIn('FFmpeg 7', self.js("document.querySelector('#install').innerText"))
        self.assertTrue(self.js("document.querySelector('.unavailable').textContent.includes('Not available')"))
        self.js('history.back()')
        self.wait_for("location.pathname === '/v1/home' && !!document.querySelector('.hero-copy')")
        self.visit('/v1/setup')
        self.assertNotIn('curl -fsSL', self.js('document.body.innerText'))
        self.assertTrue(self.js("!!document.querySelector('main a[href=\"/v1/download#install\"]')"))
        self.visit('/v1/community')
        self.assertTrue(self.js("!!document.querySelector('main a[href=\"https://github.com/wilsonborba/parallax\"]')"))

    def test_footer_uses_website_release_metadata_in_ict(self):
        metadata = json.loads((self.output / 'version.json').read_text())
        assets = json.loads((self.output / 'release-assets.json').read_text())
        version = 'v' + metadata['version']
        deployed = datetime.datetime.fromisoformat(metadata['deployed_at']).strftime('%Y-%m-%d %H:%M:%S ICT')
        try:
            for timezone in ('America/Los_Angeles', 'Asia/Tokyo'):
                self.command('Emulation.setTimezoneOverride', {'timezoneId': timezone})
                self.visit('/v1/download')
                self.wait_for(f"document.querySelector('.footer-version')?.textContent === {json.dumps(version)}")
                for lang in ('en', 'pt', 'th'):
                    self.js(f"document.querySelector('#language').value='{lang}'; document.querySelector('#language').dispatchEvent(new Event('change'))")
                    self.wait_for(f"document.documentElement.lang === '{lang}'")
                    self.assertEqual(f'{version} · {deployed}',
                                     self.js("document.querySelector('.footer-meta > div').textContent"))
                    self.assertEqual(version, self.js("document.querySelector('.footer-version').textContent"))
                    self.assertEqual(deployed, self.js("document.querySelector('.footer-deployed').textContent"))
                    self.assertIn('© 2026 Asodya', self.js("document.querySelector('.footer-meta > div:last-child').textContent"))
                self.wait_for("document.querySelectorAll('.download-list a[href]').length === 4")
                native_release = '/releases/download/v' + assets['native_version'] + '/'
                self.assertTrue(self.js(f"[...document.querySelectorAll('.download-list a[href]')].every(a => a.href.includes({json.dumps(native_release)}))"))
        finally:
            self.command('Emulation.setTimezoneOverride', {'timezoneId': ''})

    def test_download_prerequisites_in_each_language(self):
        self.command('Emulation.setDeviceMetricsOverride', {'width': 1024, 'height': 800, 'deviceScaleFactor': 1, 'mobile': False})
        self.visit('/v1/download')
        for lang in ('en', 'pt', 'th'):
            self.js(f"document.querySelector('#language').value='{lang}'; document.querySelector('#language').dispatchEvent(new Event('change'))")
            self.wait_for(f"document.documentElement.lang === '{lang}'")
            cards = self.js("[...document.querySelectorAll('.download-list .card')].map(e => e.innerText)")
            self.assertIn('Homebrew', cards[2], (lang, cards[2]))
            self.assertIn('FFmpeg 7', cards[2], (lang, cards[2]))
            self.assertIn('FFmpeg', cards[3], (lang, cards[3]))
            self.assertIn('x264', cards[3], (lang, cards[3]))
            self.assertNotIn('Homebrew', cards[3], (lang, cards[3]))
            summary = self.js("document.querySelector('#install').innerText")
            for word in ('Linux', 'macOS', 'Intel', 'Apple Silicon', 'Homebrew'):
                self.assertIn(word, summary, (lang, summary))

    def test_keyboard_navigation_and_mobile_escape(self):
        self.command('Emulation.setDeviceMetricsOverride', {'width': 1024, 'height': 800, 'deviceScaleFactor': 1, 'mobile': False})
        self.visit('/v1/home')
        self.js("document.querySelector('#desktop-nav a[href=\"/v1/features\"]').focus()")
        for event in ('keyDown', 'keyUp'):
            self.command('Input.dispatchKeyEvent', {'type': event, 'key': 'Enter', 'code': 'Enter', 'windowsVirtualKeyCode': 13})
        self.wait_for("location.pathname === '/v1/features'")
        self.assertEqual('/v1/features', self.js("document.querySelector('#desktop-nav [aria-current=page]').getAttribute('href')"))
        self.command('Emulation.setDeviceMetricsOverride', {'width': 320, 'height': 800, 'deviceScaleFactor': 1, 'mobile': False})
        self.js("document.querySelector('#menu-button').click()")
        self.assertEqual('true', self.js("document.querySelector('#menu-button').getAttribute('aria-expanded')"))
        for event in ('keyDown', 'keyUp'):
            self.command('Input.dispatchKeyEvent', {'type': event, 'key': 'Escape', 'code': 'Escape', 'windowsVirtualKeyCode': 27})
        self.assertEqual('false', self.js("document.querySelector('#menu-button').getAttribute('aria-expanded')"))
        self.assertEqual('menu-button', self.js('document.activeElement.id'))


if __name__ == '__main__':
    unittest.main()
