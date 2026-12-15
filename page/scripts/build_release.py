#!/usr/bin/env python3
"""Build the site with one release timestamp shared by the UI and version.json."""
import datetime
import json
import os
from pathlib import Path
import re
import shutil
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def release_metadata(pubspec: str, deployed_at: str) -> dict[str, str]:
    match = re.search(r'^version:\s*([^\s+]+)\+(\d+)\s*$', pubspec, re.MULTILINE)
    if not match:
        raise ValueError('pubspec.yaml must declare version: <version>+<build number>')
    if not re.fullmatch(r'\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\+07:00', deployed_at):
        raise ValueError('PARALLAX_DEPLOYED_AT must be an ISO timestamp with seconds and +07:00 offset')
    datetime.datetime.fromisoformat(deployed_at)
    return {'version': match.group(1), 'build_number': match.group(2), 'deployed_at': deployed_at}


def build_fonts(output: Path) -> None:
    """Reuse native fonts; emit compact WOFF2 when the optional converter exists."""
    font_dir = output / 'fonts'
    font_dir.mkdir()
    declarations = []
    for family, stem, license_name in (
        ('Ubuntu Sans', 'UbuntuSans-Regular', 'Ubuntu-Font-Licence-1.0.txt'),
        ('Noto Sans Thai', 'NotoSansThai-Regular', 'NotoSansThai-OFL-1.1.txt'),
    ):
        source = ROOT.parent / 'host/src/presentation/assets' / f'{stem}.ttf'
        target = font_dir / f'{stem}.woff2'
        try:
            from fontTools.ttLib import TTFont
            font = TTFont(source)
            try:
                font.flavor = 'woff2'
                font.save(target)
            finally:
                font.close()
            format_name = 'woff2'
        except ImportError:
            target.unlink(missing_ok=True)
            target = font_dir / f'{stem}.ttf'
            shutil.copy2(source, target)
            format_name = 'truetype'
        shutil.copy2(ROOT.parent / 'LICENSES' / license_name, font_dir / license_name)
        declarations.append(
            f"@font-face {{ font-family: '{family}'; src: url('/fonts/{target.name}') "
            f"format('{format_name}'); font-weight: 400; font-style: normal; font-display: swap; }}"
        )
    (font_dir / 'fonts.css').write_text('\n'.join(declarations) + '\n')


MARKER_NAME = '.parallax-web-output'
MARKER_TEXT = 'Parallax generated website output v1\n'


def build_site(output: Path, metadata: dict[str, str]) -> None:
    for name in ('index.html', 'site.css', 'site.js', 'favicon.png', '_redirects', '_headers', 'install.sh'):
        shutil.copy2(ROOT / 'web' / name, output / name)
    shutil.copytree(ROOT / 'web/assets', output / 'assets')
    shutil.copytree(ROOT / 'assets/img', output / 'assets/img')
    shutil.copy2(ROOT / 'install.sh', output / 'assets/install.sh')
    build_fonts(output)
    locales = output / 'locales'
    locales.mkdir()
    for lang in ('en', 'pt', 'th'):
        source = json.loads((ROOT / f'lib/l10n/app_{lang}.arb').read_text())
        (locales / f'{lang}.json').write_text(json.dumps(source, ensure_ascii=False) + '\n')
    assets = json.loads((ROOT / 'release-assets.json').read_text())
    (output / 'release-assets.json').write_text(json.dumps(assets) + '\n')
    (output / 'version.json').write_text(json.dumps(metadata) + '\n')


def main() -> None:
    metadata = release_metadata((ROOT / 'pubspec.yaml').read_text(), os.environ.get('PARALLAX_DEPLOYED_AT', ''))
    default_output = (ROOT / 'build/web').resolve()
    output = Path(os.environ.get('PARALLAX_WEB_OUTPUT', str(default_output))).resolve()
    source_dirs = [ROOT / name for name in ('web', 'assets', 'lib', 'scripts', 'tests')]
    if output == ROOT or output in ROOT.parents or any(output == p or p in output.parents for p in source_dirs):
        raise ValueError('Build output cannot be a source directory or its parent')
    if output.exists():
        if not output.is_dir():
            raise ValueError('Build output must be a directory')
        marker = output / MARKER_NAME
        managed = marker.is_file() and marker.read_text() == MARKER_TEXT
        # The default path is a conventional generated Flutter build; keep any
        # unknown files there during migration to the DOM build.
        if output != default_output and any(output.iterdir()) and not managed:
            raise ValueError('Refusing to overwrite a nonempty, unmanaged build output directory')
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.parallax-build-', dir=output.parent) as temporary:
        stage = Path(temporary)
        build_site(stage, metadata)
        output.mkdir(parents=True, exist_ok=True)
        for item in stage.iterdir():
            target = output / item.name
            if item.is_dir():
                shutil.copytree(item, target, dirs_exist_ok=True)
            else:
                shutil.copy2(item, target)
        (output / MARKER_NAME).write_text(MARKER_TEXT)
    print(f'Built Parallax website: {output}')


if __name__ == '__main__':
    main()
