"""Check a built 17489 DD1 patch list against the stock image.

Usage:
    python verify_dd1.py <patches.bin> <se_17489_dec.bin> <HV_1838.1.bin> <dd1_patch.S.kpad|-> [write]

<patches.bin>       the assembled patch list, e.g.
                    src/KHV/17489_XDKBuild/khv_vfuses_flash_dd1.bin
<se_17489_dec.bin>  the decompressed, unpatched SE image (HV at 0, kernel at
                    0x40000)
<HV_1838.1.bin>     the 2.0.1838.1 DD1 hypervisor; the section 3 cave (and
                    sections 1-2, if put back) is compared word for word
                    against it
<...kpad>           the site list gen_dd1.py writes next to dd1_patch.S, or -
                    to skip the per-site checks
[write]             any fifth argument also writes <se_17489_dec.bin>.dd1test,
                    the image with the patches applied

It applies every block (and fails on overlaps) and checks each section. It
follows every section 4 trampoline path word by word, and then runs the debug
kernel's lwarx/stwcx scan (XexpScanImageCodeSection) over the patched .text.
The patched kernel has to flag exactly the 4 sites the stock kernel exempts.
Prints RESULT: PASS or the number of failures.

Sections 1, 2, 2b and 8 were taken out of dd1_patch.S (see "Removed
sections" in notes/DD1Support.md). Their checks stay here: with the sections
absent, their sites and caves must be untouched; if they're put back, they're
checked in full. Section 6 never had code; the HvxBlowFuses check below is for
the base khv_17489.S patch.
"""
import struct, sys

patch_bin, image_fn, dd1hv_fn, sites_fn = sys.argv[1:5]
img = bytearray(open(image_fn, 'rb').read())
orig = bytes(img)
dd1 = open(dd1hv_fn, 'rb').read()
p = open(patch_bin, 'rb').read()

u32 = lambda b, o: struct.unpack('>I', b[o:o + 4])[0]
blocks = []
o = 0
while True:
    a = u32(p, o)
    if a == 0xFFFFFFFF:
        break
    n = u32(p, o + 4)
    data = p[o + 8:o + 8 + 4 * n]
    blocks.append((a, data))
    o += 8 + 4 * n
print('patch blocks:', len(blocks), 'bytes:', len(p))

# overlap check
spans = sorted((a, a + len(d)) for a, d in blocks)
for (a1, e1), (a2, e2) in zip(spans, spans[1:]):
    assert e1 <= a2, 'overlap %X-%X / %X-%X' % (a1, e1, a2, e2)
for a, d in blocks:
    img[a:a + len(d)] = d

W = lambda off: u32(img, off)
O = lambda off: u32(orig, off)


def btarget(off):
    x = W(off)
    assert x >> 26 == 18 and not (x & 3), 'not a plain b at %X: %08X' % (off, x)
    li = x & 0x03FFFFFC
    if li & 0x02000000:
        li -= 0x04000000
    return off + li


fails = 0


def check(cond, msg):
    global fails
    if not cond:
        fails += 1
        print('FAIL', msg)


has = lambda a: any(x == a for x, _ in blocks)
untouched = lambda lo, hi: all(W(a) == O(a) for a in range(lo, hi, 4))

# HV 1: TLB way select (removed; checked in full only if put back)
check(O(0x1188) == 0x7CB2EAA6, 'orig 0x1188 is mfspr r5,0x3B2')
if has(0x1188):
    check(btarget(0x1188) == 0xF000, '0x1188 -> 0xF000')
    check([W(0xF000 + 4 * i) for i in range(4)] == [0x7DB602A6, 0x38A00001, 0x55AD07BE, 0x7CA56830], 'TLB cave == DD1 0x1100 words')
    check(btarget(0xF010) == 0x118C, 'TLB cave returns to 0x118C')
else:
    check(untouched(0x1188, 0x118C) and untouched(0xF000, 0xF040), 'no section 1: 0x1188 and 0xF000-0xF03F untouched')

# HV 2: HTAB setup, plus the 2b kernel changes below (removed; checked in full only if put back)
htab = has(0x1940)
check(O(0x1940) == 0x28150000, 'orig 0x1940 is cmplwi r21,0')
if htab:
    check(btarget(0x1940) == 0xF040, '0x1940 -> 0xF040')
    exp = [u32(dd1, 0x1DA8 + 4 * i) for i in range(29)]
    got = [W(0xF040 + 4 * i) for i in range(29)]
    diff = [(i, '%08X' % e, '%08X' % g) for i, (e, g) in enumerate(zip(exp, got)) if e != g]
    print('HTAB cave vs DD1 0x1DA8 differences:', diff)
    check(diff == [(4, '70800040', '70850040'), (7, '70800080', '70850080'), (22, '4320FFF8', '4200FFF8')],
          'HTAB cave differs from DD1 only in the two andi. (r0 -> r5) and the bdnz hint')
    check(W(0xF040 + 29 * 4) == 0x28150000, 'HTAB cave ends with cmplwi r21,0')
    check(btarget(0xF040 + 30 * 4) == 0x1944, 'HTAB cave returns to 0x1944')
else:
    check(untouched(0x1940, 0x1944) and untouched(0xF040, 0xF100), 'no section 2: 0x1940 and 0xF040-0xF0FF untouched')

# HV 3: HID1
check(O(0x8E18) == 0x3D80FFFF, 'orig 0x8E18 is lis r12,-1')
check(btarget(0x8E18) == 0xF100, '0x8E18 -> 0xF100')
exp = [u32(dd1, 0x580C + 4 * i) for i in range(13)]
got = [W(0xF100 + 4 * i) for i in range(13)]
check(exp == got, 'HID1 cave == DD1 0x580C-0x583C words')
check(W(0xF100 + 13 * 4) == 0x3D80FFFF, 'HID1 cave replays lis r12,-1')
check(btarget(0xF100 + 14 * 4) == 0x8E1C, 'HID1 cave returns to 0x8E1C')

# HV 5: VID choice
check(O(0x90E4) == 0x57E907FE and btarget(0x90E4) == 0xF180, '0x90E4 (clrlwi r9,r31,31) -> 0xF180')
check(W(0xF180) == 0x57E907FE, 'VID cave replays clrlwi r9,r31,31')
check(W(0xF184) == O(0x9148) == 0x790AC760, 'VID cave extrdi r10,r8,3,21 == 17489 encoding at 0x9148')
check(W(0xF188) == O(0x90C8) == 0x790B46A0, 'VID cave extrdi r11,r8,6,2 == 17489 encoding at 0x90C8')
check(W(0xF19C) == 0x39400000 and W(0xF1A0) == 0x7FA7EB78, 'VID cave li r10,0 / mr r7,r29')
check(W(0xF1AC) == 0x7CEAE850, 'VID cave subf r7,r10,r29')
check(btarget(0xF1B4) == 0x9160, 'VID cave returns to 0x9160')
check(O(0x9160) == 0x2B090000, '0x9160 is cmplwi cr6,r9,0')

# HvxBlowFuses: only the base khv_17489.S patch (li r3,1; blr at 0xA1C8) may touch it
check(all(W(a) == O(a) for a in range(0xA1C8, 0xA3F8, 4)) or
      (W(0xA1C8) == 0x38600001 and W(0xA1CC) == 0x4E800020 and all(W(a) == O(a) for a in range(0xA1D0, 0xA3F8, 4))),
      'HvpBlowFuses: untouched, or only the base li r3,1; blr at 0xA1C8')

# 9: 2BL re-check in HvxKeysInitialize skipped (only caller 0x74D8)
check(O(0x74D8) >> 26 == 18 and (O(0x74D8) & 3) == 1 and 0x74D8 + ((O(0x74D8) & 0x03FFFFFC) - ((O(0x74D8) & 0x02000000) << 1)) == 0x6DB8, '0x74D8 is bl 0x6DB8')
check([W(0x6DB8 + 4 * i) for i in range(3)] == [0x39600000, 0x91600074, 0x4E800020], 'sub_6DB8 -> li r11,0; stw r11,0x74(0); blr')

# 7: kernel console type
check(O(0x1B210C) == 0x0FE00019 and btarget(0x1B210C) == 0x1B24DC, 'kernel 0x801B210C twui -> b 0x801B24DC')

# 8: SoC stores (removed; checked in full only if put back)
soc = [0x2B24, 0x2B34, 0x2B48, 0x2BC8, 0x2BEC, 0x2C20, 0x2C54, 0x2C6C, 0x8CD4, 0x8F84]
if any(a == 0x2B24 for a, _ in blocks):
    for a in soc:
        check(O(a) >> 26 == 62 and W(a) == 0x60000000, 'SoC store %X -> nop' % a)
    print('section 8 SoC stores checked')
else:
    check(all(W(a) == O(a) for a in soc), 'no section 8: SoC stores untouched')

# caves were empty
for lo, hi in ((0xF000, 0xF1C0), (0x1C2000, 0x1C3AC0)):
    check(not any(orig[lo:hi]), 'cave %X-%X was zero' % (lo, hi))

# 2b: only with section 2
check(O(0xAEB6C) == 0x616BFFFF and O(0x1D0860) == 0x0001FFFF and O(0xAE894) == 0x614AFFFF, '2b originals')
if htab:
    check(W(0xAEB6C) == 0x616BFFBF, 'MmInit ori 0xFFFF -> 0xFFBF')
    check(W(0x1D0860) == 0x0001FFBF, 'MmHighestPhysicalPage init 0x1FFFF -> 0x1FFBF')
    check(W(0xAE894) == 0x614AFFBF, 'title PFN region end 0x1FFFF -> 0x1FFBF')
else:
    check(all(W(a) == O(a) for a in (0xAEB6C, 0x1D0860, 0xAE894)), 'no section 2: 2b sites untouched')

# 4: kernel trampolines (sites_fn is the .kpad list from gen_dd1.py:
#    va kind cave orig next). Each path is followed word by word, skipping
#    plain b's, and must run the expected instructions and land back in .text.
MR8 = 0x7D084378


def run(pc, stop, limit=12):
    seq = []
    for _ in range(limit):
        if pc == stop:
            return seq, pc
        x = W(pc)
        if x >> 26 == 18 and (x & 3) == 0:
            pc = btarget(pc)
            continue
        seq.append((pc, x))
        pc += 4
    return seq, pc


if sites_fn != '-' and any(a == 0x1C2000 for a, _ in blocks):
    cnt = {}
    ends = []
    for line in open(sites_fn):
        va, kind, cave, ow, nx = line.split()
        s, cave, ow, nx = int(va, 16) - 0x80000000, int(cave, 16) - 0x80000000, int(ow, 16), int(nx, 16)
        cnt[kind] = cnt.get(kind, 0) + 1
        ok = O(s) == ow and O(s + 4) == nx
        if kind == 'A':
            seq, end = run(s, s + 8)
            ok = ok and [x for _, x in seq] == [ow, MR8, MR8, MR8, nx] and end == s + 8
            seq2, end2 = run(s + 4, s + 8)          # entry at the lwarx (branch target)
            ok = ok and [x for _, x in seq2] == [MR8, MR8, MR8, nx] and end2 == s + 8
            ok = ok and btarget(s) == cave and btarget(s + 4) == cave + 4
            ends.append(cave + 24)
        elif kind == 'B':
            ok = ok and W(s) == ow and btarget(s + 4) == cave
            if nx >> 26 == 18:                      # re-encoded b
                ok = ok and W(cave) == W(cave + 4) == W(cave + 8) == MR8
                li = nx & 0x03FFFFFC
                li -= (li & 0x02000000) << 1
                ok = ok and btarget(cave + 12) == s + 4 + li and btarget(cave + 16) == s + 8
            else:
                seq, end = run(s, s + 8)
                ok = ok and [x for _, x in seq] == [ow, MR8, MR8, MR8, nx] and end == s + 8
            ends.append(cave + 20)
        else:
            seq, end = run(s, s + 4)
            ok = ok and [x for _, x in seq] == [ow, MR8, MR8, MR8] and end == s + 4
            ok = ok and btarget(s) == cave and W(s + 4) == O(s + 4)
            ends.append(cave + 20)
        check(ok, 'kernel site %s (%s)' % (va, kind))
    print('kernel sites checked:', cnt, 'cave end %X' % max(ends))

# the debug kernel's own lwarx/stwcx scan (XexpScanImageCodeSection) over .text
def scan(b):
    Wb = lambda va: u32(b, va - 0x80000000)
    k = b[0x40000:]
    pe = struct.unpack('<I', k[0x3C:0x40])[0]
    nsec = struct.unpack('<H', k[pe + 6:pe + 8])[0]
    opt = struct.unpack('<H', k[pe + 20:pe + 22])[0]
    flags = []
    for i in range(nsec):
        h = k[pe + 24 + opt + 40 * i: pe + 64 + opt + 40 * i]
        vs, va = struct.unpack('<II', h[8:16])
        if not struct.unpack('<I', h[36:40])[0] & 0x20:
            continue
        a = 0x80040000 + va
        end = a + (vs & ~3)
        for x in range(a, end, 4):
            w = Wb(x)
            if w & 0xFC000000 != 0x7C000000:
                continue
            xo = (w >> 1) & 0x3FF
            if xo in (20, 84):
                if not (Wb(x - 4) == 0x7DA10164 or (Wb(x - 16) == 0x7DA10164 and Wb(x - 12) in (MR8, 0x60000000)
                        and Wb(x - 8) in (MR8, 0x60000000) and Wb(x - 4) == MR8)):
                    flags.append(x)
            elif xo in (150, 214) and (w & 1):
                if not (end - x > 4 and (Wb(x + 4) & 0xFC1FFFFF) == 0x7C010164):
                    flags.append(x)
    return flags


sf, pf = scan(orig), scan(img)
print('lwarx/stwcx scan: stock %d %s, patched %d' % (len(sf), ['%X' % x for x in sf], len(pf)))
check(pf == sf, 'patched kernel passes the lwarx/stwcx scan exactly like stock')

touched = sum(1 for i in range(len(img)) if img[i] != orig[i])
print('bytes changed:', touched)
print('RESULT:', 'PASS' if fails == 0 else '%d FAILURES' % fails)
open(image_fn + '.dd1test', 'wb').write(img) if len(sys.argv) > 5 else None
