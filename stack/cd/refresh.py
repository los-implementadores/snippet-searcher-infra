#!/usr/bin/python3 -I
"""Refresh dev images using the last successfully deployed, versioned stack."""
import json
import os
from pathlib import Path
import re

STATE = Path('/var/lib/snippet-searcher-cd/last-success.json')


def release_path(record):
    revision = record.get('infra', '')
    if not isinstance(revision, str) or not re.fullmatch(r'[0-9a-f]{40}', revision):
        raise ValueError('Invalid successful infra revision')
    return '/home/deploy/release-' + revision


def main():
    if not STATE.exists():
        print('Waiting for the initial infra deployment.')
        return
    source = release_path(json.loads(STATE.read_text()))
    wrapper = '/usr/local/sbin/snippet-searcher-deploy'
    os.execve(wrapper, [wrapper, source, 'dev'], {
        'PATH': '/usr/sbin:/usr/bin:/sbin:/bin', 'HOME': '/root',
        'LANG': 'C.UTF-8', 'SUDO_USER': 'root',
    })


if __name__ == '__main__':
    main()
