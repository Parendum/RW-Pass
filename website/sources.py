"""Export only the two source kits from the checked release revision."""
from pathlib import Path
import hashlib
import subprocess
from tempfile import TemporaryDirectory

CHROME = '9ebfc2fab5cb48cfeb849b5fc264dffbd82e3a01'
PACKAGE = 'rw-pass-browser-1.10.4.1'
EXPECTED = '69bcbd129f780b6c0e8e3cea89adb3bea81bf5601a94c61e5217c81df8c25f5e'


def export(root: Path, dest: Path):
    # Execute the pinned packaging script in a clean tree, never in the working copy.
    with TemporaryDirectory() as tmp:
        subprocess.run(['git', 'clone', '-q', '--no-hardlinks', '--no-checkout', str(root), tmp], check=True)
        subprocess.run(['git', 'checkout', '-q', '--detach', CHROME], cwd=tmp, check=True)
        subprocess.run(['sh', 'scripts/prepare-chrome-store.sh'], cwd=tmp, check=True)
        lines = []
        for suffix in ('', '-source', '-review'):
            name = PACKAGE + suffix + '.zip'
            source = Path(tmp) / 'artifacts' / 'chrome-store' / name
            digest = hashlib.sha256(source.read_bytes()).hexdigest()
            if suffix:
                (dest / name).write_bytes(source.read_bytes())
            elif digest != EXPECTED:
                raise ValueError(f'Unexpected package checksum {digest}')
            lines.append(f'{digest}  {name}\n')
        (dest / 'SHA256SUMS.txt').write_text(''.join(lines))
