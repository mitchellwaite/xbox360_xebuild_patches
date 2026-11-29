"""List the 17489 kernel mtmsrd sites that need the DD1 3-slot gap.

Usage:
    python find_kpad_sites.py <se_17489_dec.bin> > kpad_sites.txt

<se_17489_dec.bin> is the decompressed, unpatched SE image (HV at 0, kernel
at 0x40000), e.g. the se_17489_dec.bin that tools/patch_bl/patch_kernel_blob.sh
writes. Each output line is "va mtmsrd_word next_word". A site is any 64-bit
mtmsrd in the kernel code ranges that is not followed by a conditional branch
and isn't already padded with three `mr r8,r8`. 32-bit mtmsr is counted but
not listed; the DD1 kernel doesn't pad it either.

For the stock image this gives the 298 sites in kpad_sites.txt.
"""
import collections
import struct
import sys

img = open(sys.argv[1], 'rb').read()
BASE = 0x80000000
CODE = [(0x80080000, 0x80080EB8), (0x80081000, 0x801C1770)]   # .xedata, .text
MR8 = 0x7D084378

W = lambda va: struct.unpack('>I', img[va - BASE:va - BASE + 4])[0]
is_bc = lambda x: (x >> 26) == 16

sites, skipped = [], collections.Counter()
for lo, hi in CODE:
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

mtmsr32 = sum(1 for lo, hi in CODE for va in range(lo, hi, 4) if (W(va) & 0xFC0007FE) == 0x7C000124)
print('sites', len(sites), 'skipped', dict(skipped), '32-bit mtmsr', mtmsr32, file=sys.stderr)
print('distinct mtmsrd words', dict(collections.Counter('%08X' % s[1] for s in sites)), file=sys.stderr)
for va, x, n in sites:
    print('%08X %08X %08X' % (va, x, n))
