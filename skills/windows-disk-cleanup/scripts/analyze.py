#!/usr/bin/env python3
"""Summarise report.json from scan.ps1 into compact text for analysis.

Usage: python3 analyze.py /path/to/report.json [--min-mb 300]
The report has a BOM (Out-File -Encoding UTF8), so it is read as utf-8-sig.
No Python? summary.ps1 prints the same summary; change both files together.
"""
import json
import re
import sys

INSTALLER_EXT = ('.exe', '.msi', '.msix', '.msixbundle', '.iso', '.appx', '.appxbundle')
ARCHIVE_EXT = ('.zip', '.rar', '.7z')


def depth(p):
    return p.rstrip('\\').count('\\')


def main():
    # File names may hold characters that the Windows code page does not have.
    sys.stdout.reconfigure(encoding='utf-8', errors='replace')
    if len(sys.argv) < 2:
        print(__doc__)
        sys.exit(1)
    path = sys.argv[1]
    min_mb = 300
    if '--min-mb' in sys.argv:
        min_mb = int(sys.argv[sys.argv.index('--min-mb') + 1])
    r = json.load(open(path, encoding='utf-8-sig'))
    dirs = r.get('dirs', [])

    def kids(parent, mn=min_mb, levels=1):
        pd = depth(parent)
        return [d for d in dirs if d['p'].lower().startswith(parent.lower().rstrip('\\') + '\\')
                and 1 <= depth(d['p']) - pd <= levels and d['mb'] >= mn]

    def section(t):
        print(f"\n## {t}")

    section('System')
    print(json.dumps(r.get('system', {}), ensure_ascii=False))
    print('Drives:', r.get('drives'))
    print('Physical:', r.get('physicalDisks'))
    users = r.get('users') or {}
    if users:
        print('Desktop user:', ', '.join(f"{u['name']} ({u['profile']})" for u in users.get('desktopUsers') or []) or 'unknown')
        if not users.get('sameUser'):
            print(f"WARNING: the scan ran as {users.get('scanRunBy')}, not as the desktop user. cleanup.ps1 will refuse to run like this.")
    folders = r.get('folders') or {}
    if folders.get('downloadsSynced'):
        print(f"WARNING: Downloads ({folders.get('downloads')}) is synchronised with a cloud. Nothing in it can be removed by cleanup.ps1.")

    for drv in r.get('drives', []):
        root = drv['drive'] + '\\'
        section(f'Largest folders on {root}')
        for d in kids(root, 1000):
            print(f"{d['mb']:>9} MB  {d['p']}")

    prof = ((r.get('system') or {}).get('userProfile') or '').rstrip('\\') or None
    for d in ([] if prof else dirs):
        m = re.match(r'^[A-Z]:\\Users\\([^\\]+)$', d['p'], re.I)
        if m and m.group(1).lower() not in ('public', 'default'):
            prof = d['p']
            break
    if prof:
        for sub in ['', r'\AppData\Local', r'\AppData\Roaming', r'\AppData\LocalLow']:
            section(f'{prof}{sub}')
            for d in kids(prof + sub):
                print(f"{d['mb']:>9} MB  {d['p'][len(prof + sub) + 1:]}")
    for p in [r'C:\Program Files', r'C:\Program Files (x86)', r'C:\ProgramData', r'C:\Windows']:
        section(p)
        for d in kids(p):
            print(f"{d['mb']:>9} MB  {d['p'][len(p) + 1:]}")

    section('Known caches (>= 20 MB)')
    for k in sorted(r.get('knownCaches', []), key=lambda x: -x['mb']):
        if k['mb'] >= 20:
            print(f"{k['mb']:>8} MB  {k['p']}")

    section('Large files outside game folders')
    skip = ('steamapps', '\\WindowsApps\\', 'Riot Games', 'Epic Games', 'Rockstar Games\\', 'EA Games')
    for f in r.get('bigFiles', []):
        if not any(s.lower() in f['p'].lower() for s in skip):
            print(f"{f['mb']:>7} MB {f['modified']}  {f['p']}")

    dl = r.get('downloads', [])
    if dl:
        section('Downloads: installers')
        inst = [x for x in dl if not x['dir'] and x['name'].lower().endswith(INSTALLER_EXT)]
        for x in sorted(inst, key=lambda x: -x['mb']):
            print(f"{x['mb']:>8} MB {x['modified']}  {x['name']}")
        print(f"TOTAL installers: {sum(x['mb'] for x in inst) / 1024:.1f} GB")
        section('Downloads: archives and folders (check whether already extracted/installed)')
        for x in sorted([x for x in dl if x['dir'] or x['name'].lower().endswith(ARCHIVE_EXT)], key=lambda x: -x['mb']):
            print(f"{x['mb']:>8} MB {x['modified']}  {x['name']}{'  [folder]' if x['dir'] else ''}")
        section('Downloads: other files >= 100 MB (personal - suggest moving, never deleting)')
        for x in sorted([x for x in dl if not x['dir'] and x['mb'] >= 100 and not x['name'].lower().endswith(INSTALLER_EXT + ARCHIVE_EXT)], key=lambda x: -x['mb']):
            print(f"{x['mb']:>8} MB {x['modified']}  {x['name']}")
        print(f"Downloads total: {sum(x['mb'] for x in dl) / 1024:.1f} GB, items: {len(dl)}, online only: {sum(1 for x in dl if x.get('online'))}")

    section('Steam games')
    seen = set()
    for g in r.get('steamGames', []):
        if g['name'] in seen:
            continue
        seen.add(g['name'])
        print(f"{g['gb']:>6} GB  last played: {g['lastPlayed']}  {g['name']}")
    if r.get('epicGames'):
        section('Epic games')
        for g in r['epicGames']:
            print(f"{g['gb']:>6} GB  {g['name']}")

    section('Programs (MB | install date | name | publisher)')
    for a in r.get('apps', []):
        print(f"{a['mb']:>6} | {a['date'] or '':8} | {a['name'][:60]} | {(a['pub'] or '')[:25]}")
    section('Store apps (non-system)')
    print(', '.join(sorted({s['name'] for s in r.get('storeApps', [])})))

    section('Startup items (enabled?)')
    for s in r.get('startup', []):
        print(f"{'YES' if s['enabled'] else 'no':3} | {s['name']} | {(s['cmd'] or '')[:100]}")
    section('Scheduled tasks outside Microsoft')
    for t in r.get('tasks', []):
        print(f"{t['state']:8} | {t['path']}{t['name']} | {(t['exe'] or '')[:80]}")
    section('Automatic services outside Windows')
    for s in r.get('services', []):
        print(f"{s['state']:7} | {s['display']} | {s['path'][:80]}")
    section(f"Processes: {r.get('processCount')} (top by RAM)")
    for p in r.get('topProcesses', [])[:20]:
        print(f"{p['mb']:>6} MB x{p['count']:<3} {p['name']}")

    if r.get('componentStore'):
        section('WinSxS (DISM)')
        cs = r['componentStore']
        i = cs.find('Component Store (WinSxS) information')
        print(cs[i:] if i >= 0 else cs[-1200:])
    if r.get('shadowStorage'):
        section('Restore points (VSS)')
        print('\n'.join(l for l in r['shadowStorage'].splitlines() if 'Shadow Copy Storage space' in l))
        print('Points:', r.get('restorePoints'))


if __name__ == '__main__':
    main()
