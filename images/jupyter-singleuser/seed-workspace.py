"""Seed immutable image samples once, without replacing personal files."""
from pathlib import Path
import os
import shutil
import tempfile


def seed(source=Path('/opt/datamesh/notebooks'), target=Path('/workspace')):
    marker = target / '.datamesh-samples-v1'
    if marker.exists():
        print('Workspace already initialized', flush=True)
        return
    samples = sorted(source.glob('*.ipynb'))
    if not samples:
        raise RuntimeError('No packaged sample notebooks found')
    for sample in samples:
        # Stage on the same filesystem, then publish atomically without overwrite.
        fd, temporary = tempfile.mkstemp(prefix='.seed-', dir=target)
        try:
            with os.fdopen(fd, 'wb') as output, sample.open('rb') as input_file:
                shutil.copyfileobj(input_file, output)
            try:
                os.link(temporary, target / sample.name)
                print(f'Seeded {sample.name}', flush=True)
            except FileExistsError:
                print(f'Preserved {sample.name}', flush=True)
        finally:
            os.unlink(temporary)
    marker.touch(exist_ok=True)


if __name__ == '__main__':
    seed()
