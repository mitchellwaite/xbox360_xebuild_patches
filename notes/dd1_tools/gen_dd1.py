"""Write dd1_patch.S for one kernel version.

Usage:
    python gen_dd1.py <version> <kpad sites> <image> <out dd1_patch.S>

<version>     17489 (src/KHV/17489_XDKBuild/inc/dd1_patch.S) or
              17559 (src/KHV/17559/inc/dd1_patch.S)
<kpad sites>  the site list from find_kpad_sites.py (kpad_sites_17489.txt or
              kpad_sites_17559.txt)
<image>       the decompressed, unpatched SE/CE image (HV at 0, kernel at
              0x40000); it's only used to tell the trampoline kinds apart and
              to check the site list against it

Everything except the section 4 trampolines is fixed text in head_<version>.S.
Section 4 is generated: one cave entry per site, packed from the version's
kernel cave, then one hook per site. The script also writes <out>.kpad
("va kind cave orig next" per site), which verify_dd1.py reads.

Edit head_<version>.S, not dd1_patch.S, or the next regeneration loses the
change.
"""
import os
import sys

TARGETS = {
    '17489': dict(head='head_17489.S', cave=0x801C2000),
    '17559': dict(head='head_17559.S', cave=0x80162000),
}
target = TARGETS[sys.argv[1]]
sites = [l.split() for l in open(sys.argv[2])]
IMG = sys.argv[3]
OUT = sys.argv[4]
CAVE = target['cave']
HEAD = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), target['head']), newline='').read().rstrip('\n')


def cls(x):
    op = x >> 26
    if (x & 0xFC0007FE) == 0x7C000028:
        return 'lwarx'
    if (x & 0xFC0007FE) == 0x7C0000A8:
        return 'ldarx'
    if op == 18:
        return 'bl' if x & 1 else 'b'
    if x == 0x4E800020:
        return 'blr'
    if (x & 0xFC1FFFFF) == 0x7C0000A6:
        return 'mfmsr'
    if (x & 0xFC0007FE) == 0x7C0003A6:
        return 'mtspr'
    if op in (32, 33, 34, 35, 40, 41, 42, 43, 58):
        return 'load'
    if op in (36, 37, 38, 39, 44, 45, 62):
        return 'store'
    return 'alu'


img = open(IMG, 'rb').read()
W = lambda va: int.from_bytes(img[va - 0x80000000: va - 0x80000000 + 4], 'big')
site_vas = set(int(va, 16) for va, _, _ in sites)


def is_larx(x):
    return (x & 0xFC0007FE) in (0x7C000028, 0x7C0000A8)


def is_stcx(x):
    return (x & 0xFC0007FF) in (0x7C00012D, 0x7C0001AD)


entries, hooks, cave = [], [], CAVE
counts = {'A': 0, 'B': 0, 'C': 0}
for i, (va_s, orig_s, nxt_s) in enumerate(sites):
    va, orig, nxt = int(va_s, 16), int(orig_s, 16), int(nxt_s, 16)
    assert W(va) == orig and W(va + 4) == nxt and (orig & 0xFC1FFFFF) == 0x7C010164
    assert va + 4 not in site_vas and va - 4 not in site_vas
    a, b = is_larx(nxt), is_stcx(W(va - 4))
    assert not (a and b)
    if a:
        kind, size = 'A', 24
        entries.append('    DD1_KPAD_A 0x%08X, 0x%08X, 0x%08X    # %3d @0x%08X' % (va, orig, nxt, i, cave))
    elif b:
        kind, size = 'B', 20
        op = nxt >> 26
        assert op != 16, 'bc at S+4 of %08X' % va
        if op == 18:
            assert (nxt & 3) == 0, 'only plain b is re-encoded (%08X)' % va
            li = nxt & 0x03FFFFFC
            if li & 0x02000000:
                li -= 0x04000000
            entries.append('    DD1_KPAD_BB 0x%08X, 0x%08X    # %3d @0x%08X (b at S+4)' % (va, va + 4 + li, i, cave))
        else:
            entries.append('    DD1_KPAD_B 0x%08X, 0x%08X    # %3d @0x%08X -> %s' % (va, nxt, i, cave, cls(nxt)))
    else:
        kind, size = 'C', 20
        entries.append('    DD1_KPAD_C 0x%08X, 0x%08X    # %3d @0x%08X -> %s' % (va, orig, i, cave, cls(nxt)))
    hooks.append('DD1_HOOK_%s 0x%08X, 0x%08X' % (kind, va, cave))
    counts[kind] += 1
    open(OUT + '.kpad', 'a' if i else 'w').write('%08X %s %08X %08X %08X\n' % (va, kind, cave, orig, nxt))
    cave += size

out = [HEAD.replace('CAVE_PLACEHOLDER', '0x%08X' % CAVE).replace('KPAD_CAVE_RANGE', '0x%08X-0x%08X' % (CAVE, cave - 1))]
out += entries
out.append('9:')
out.append('')
out += hooks
out.append('')
out.append('.endif  # dd1_skip_kpad')
out.append('')
open(OUT, 'w', newline='\n').write('\n'.join(out))
print('wrote %s: %d sites %s, kernel cave 0x%X-0x%X' % (OUT, len(sites), counts, CAVE, cave - 1))
