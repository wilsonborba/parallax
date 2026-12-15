import builtins
import importlib.util
import tempfile
import os
import subprocess
from unittest import mock
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location('build_release', Path(__file__).resolve().parents[1] / 'scripts' / 'build_release.py')
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class ReleaseMetadataTest(unittest.TestCase):
    def test_version_and_timestamp_are_strings(self):
        self.assertEqual(module.release_metadata('version: 0.3.0+4\n', '2026-12-15T15:04:05+07:00'), {
            'version': '0.3.0', 'build_number': '4', 'deployed_at': '2026-12-15T15:04:05+07:00',
        })

    def test_font_fallback_keeps_native_sources_and_licenses(self):
        cache = module.ROOT.parent / '.cache/backend-159'
        cache.mkdir(parents=True, exist_ok=True)
        real_import = builtins.__import__

        def without_fonttools(name, *args, **kwargs):
            if name.startswith('fontTools'):
                raise ImportError('simulated missing optional converter')
            return real_import(name, *args, **kwargs)

        with tempfile.TemporaryDirectory(dir=cache) as temporary:
            output = Path(temporary)
            with mock.patch('builtins.__import__', side_effect=without_fonttools):
                module.build_fonts(output)
            fonts = output / 'fonts'
            self.assertIn("UbuntuSans-Regular.ttf", (fonts / 'fonts.css').read_text())
            for name in ('UbuntuSans-Regular', 'NotoSansThai-Regular'):
                self.assertEqual((fonts / f'{name}.ttf').read_bytes(),
                                 (module.ROOT.parent / 'host/src/presentation/assets' / f'{name}.ttf').read_bytes())
            for license_name in ('Ubuntu-Font-Licence-1.0.txt', 'NotoSansThai-OFL-1.1.txt'):
                self.assertEqual((fonts / license_name).read_bytes(),
                                 (module.ROOT.parent / 'LICENSES' / license_name).read_bytes())

    def test_unmanaged_nonempty_output_preserves_unrelated_file(self):
        cache = module.ROOT.parent / '.cache/backend-159'
        cache.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=cache) as temporary:
            output = Path(temporary) / 'unrelated'
            output.mkdir()
            sentinel = output / 'do-not-delete.txt'
            sentinel.write_text('keep me')
            result = subprocess.run(
                ['python3', str(module.ROOT / 'scripts/build_release.py')],
                env={**os.environ, 'PARALLAX_WEB_OUTPUT': str(output),
                     'PARALLAX_DEPLOYED_AT': '2026-12-15T16:16:56+07:00'},
                capture_output=True, text=True,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('unmanaged', result.stderr)
            self.assertEqual(sentinel.read_text(), 'keep me')

    def test_source_directory_is_never_used_as_output(self):
        original = (module.ROOT / 'web/index.html').read_bytes()
        result = subprocess.run(
            ['python3', str(module.ROOT / 'scripts/build_release.py')],
            env={**os.environ, 'PARALLAX_WEB_OUTPUT': str(module.ROOT / 'web'),
                 'PARALLAX_DEPLOYED_AT': '2026-12-15T16:16:56+07:00'},
            capture_output=True, text=True,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('source directory', result.stderr)
        self.assertEqual((module.ROOT / 'web/index.html').read_bytes(), original)

    def test_rejects_missing_invalid_or_wrong_timezone(self):
        for date in ('', '2026-12-15T15:04:05Z', '2026-99-15T15:04:05+07:00'):
            with self.assertRaises(ValueError):
                module.release_metadata('version: 0.3.0+4\n', date)


if __name__ == '__main__':
    unittest.main()
