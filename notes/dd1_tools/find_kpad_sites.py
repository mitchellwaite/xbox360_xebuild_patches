"""List the kernel mtmsrd sites that need the DD1 3-slot gap.

Usage:
    python find_kpad_sites.py <image> > kpad_sites_<version>.txt

<image> is a decompressed, unpatched SE/CE image (HV at 0, kernel at
0x40000), e.g. the se_17489_dec.bin that tools/patch_bl/patch_kernel_blob.sh
writes. The code ranges come from the kernel's PE section headers (every
section with IMAGE_SCN_CNT_CODE: .xedata and .text in 17489 and 17559).

Each output line is "va mtmsrd_word next_word". A site is any 64-bit mtmsrd
in those sections that is not followed by a conditional branch and isn't
already padded with three `mr r8,r8`. 32-bit mtmsr is counted but not
listed; the DD1 kernel doesn't pad it either.

For the stock images this gives kpad_sites_17489.txt (298 sites) and
kpad_sites_17559.txt (256 sites).
"""
import collections
import struct
import sys

img = open(sys.argv[1], 'rb').read()
BASE = 0x80000000
KBASE = 0x80040000
MR8 = 0x7D084378


def code_sections(b):
    k = b[KBASE - BASE:]
    pe = struct.unpack('<I', k[0x3C:0x40])[0]
    nsec = struct.unpack('<H', k[pe + 6:pe + 8])[0]
    opt = struct.unpack('<H', k[pe + 20:pe + 22])[0]
    out = []
    for i in range(nsec):
        h = k[pe + 24 + opt + 40 * i: pe + 64 + opt + 40 * i]
        vs, va = struct.unpack('<II', h[8:16])
        if struct.unpack('<I', h[36:40])[0] & 0x20:
            out.append((h[:8].rstrip(b'\0').decode(), KBASE + va, KBASE + va + (vs & ~3)))
    return out


W = lambda va: struct.unpack('>I', img[va - BASE:va - BASE + 4])[0]
is_bc = lambda x: (x >> 26) == 16

CODE = code_sections(img)
print('code sections', ', '.join('%s %08X-%08X' % c for c in CODE), file=sys.stderr)

sites, skipped = [], collections.Counter()
for _, lo, hi in CODE:
    for va in range(lo, hi, 4):
        x = W(va)
        if (x & 0xFC0007FE) != 0x7C000164:          # mtmsrd (either L)
            continue
        nxt = W(va + 4)
        if is_bc(nxt):
            skipped['next is bc'] += 1
            continue
        if nxt == MR8 and W(va + 8) == MR8 and W(va + 12) == MR8:
            skipped['already padded'] += 1
            continue
        sites.append((va, x, nxt))

mtmsr32 = sum(1 for _, lo, hi in CODE for va in range(lo, hi, 4) if (W(va) & 0xFC0007FE) == 0x7C000124)
print('sites', len(sites), 'skipped', dict(skipped), '32-bit mtmsr', mtmsr32, file=sys.stderr)
print('distinct mtmsrd words', dict(collections.Counter('%08X' % s[1] for s in sites)), file=sys.stderr)
for va, x, n in sites:
    print('%08X %08X %08X' % (va, x, n))
