#!/usr/bin/env python3
"""Generate RW Pass Browser's Firefox icons from the project SVG masters."""
from pathlib import Path
import shutil
import re

root = Path(__file__).resolve().parents[1]
icons = root / 'browser/extension/icons'
colored = (root / 'assets/rw-pass.svg').read_text().strip()
symbol = (root / 'assets/rw-pass-symbolic.svg').read_text().strip()
(icons / 'rw-pass.svg').write_text(colored + '\n')
shutil.copyfile(root / 'assets/rw-pass.png', icons / 'rw-pass.png')
shapes = {
    'normal': '',
    'cross': '<path d="M21.5 21.5l6 6m0-6-6 6"/>',
    'bang': '<path d="M24.5 20.5v4.5m0 2.2v.1"/>',
    'locked': '<path d="M21.5 24v-1.5a3 3 0 0 1 6 0V24m-6 0h6v5h-6z"/>',
}
for style in ('colored', 'dark', 'light'):
    base = colored if style == 'colored' else symbol.replace('#12796d', '#202020' if style == 'light' else '#f4f4f4')
    base = re.sub(r'width="\d+" height="\d+"', 'width="32" height="32"', base, count=1)
    for state, shape in shapes.items():
        for update in (False, True):
            badges = ''
            if shape:
                color = '#bf372d' if state == 'cross' else '#a45b00' if state == 'bang' else '#44515b'
                badges += f'<circle cx="24.5" cy="24.5" r="7" fill="{color}" stroke="white" stroke-width="1"/><g fill="none" stroke="white" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">{shape}</g>'
            if update:
                badges += '<circle cx="27" cy="5" r="4" fill="#287dc4" stroke="white" stroke-width="1"/>'
            name = f'rw-pass-{style}-{state}{"-new" if update else ""}.svg'
            (icons / name).write_text(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32">{base}{badges}</svg>\n')
