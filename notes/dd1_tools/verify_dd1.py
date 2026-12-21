"""Check a built DD1 patch list against the stock image.

Usage:
    python verify_dd1.py <version> <patches.bin> <image> <HV_1838.1.bin> <dd1_patch.S.kpad|-> [write]

<version>           17489 or 17559
<patches.bin>       the assembled patch list, e.g.
                    src/KHV/17489_XDKBuild/khv_vfuses_flash_dd1.bin or
                    src/KHV/17559/khv_17559_dd1.bin
<image>             the decompressed, unpatched SE/CE image (HV at 0, kernel
                    at 0x40000)
<HV_1838.1.bin>     the 2.0.1838.1 DD1 hypervisor; the section 3 cave (and
                    the section 2 cave, when present) is compared word for
                    word against it
<...kpad>           the site list gen_dd1.py writes next to dd1_patch.S, or -
                    to skip the per-site checks
[write]             any sixth argument also writes <image>.dd1test, the
                    image with the patches applied

It applies every block (and fails on overlaps) and checks each section. It
follows every section 4 trampoline path word by word, and then runs the debug
kernel's lwarx/stwcx scan (XexpScanImageCodeSection) over the patched .text.
The patched kernel has to flag exactly the sites the stock kernel does (the
17489 debug kernel exempts 4; the 17559 retail kernel has no such scan, but
the same rule still shows the trampolines leave no new unguarded atomics).
Prints RESULT: PASS or the number of failures.

Sections 1, 2 and 2b are in both sets (they were out of 17489 for a while;
see notes/DD1Support.md). Section 8 was taken out of 17489. 17559 has no
section 9: the base khv_17559.S nops the call to that function. For either
version, an absent section must leave its sites and caves untouched, and a
present one is checked in full. Section 6 never had code in either
version; the HvxBlowFuses checks are for the base khv_<version>.S patch.
"""
import struct, sys

version, patch_bin, image_fn, dd1hv_fn, sites_fn = sys.argv[1:6]
KCAVE = {'17489': 0x1C2000, '17559': 0x162000}[version]      # kernel cave, image offset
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
    if x >> 26 != 18 or (x & 3):
        return None                         # not a plain b: any target check fails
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

def checks_tlb_htab(reset, mm):
    """Sections 1, 2 and 2b. reset: the HV reset-path site (cmplwi r21,0);
    mm: the 2b kernel sites as (image offset, stock word, patched word)."""
    # HV 1: TLB way select
    check(O(0x1188) == 0x7CB2EAA6, 'orig 0x1188 is mfspr r5,0x3B2')
    if has(0x1188):
        check(btarget(0x1188) == 0xF000, '0x1188 -> 0xF000')
        check([W(0xF000 + 4 * i) for i in range(4)] == [0x7DB602A6, 0x38A00001, 0x55AD07BE, 0x7CA56830], 'TLB cave == DD1 0x1100 words')
        check(btarget(0xF010) == 0x118C, 'TLB cave returns to 0x118C')
    else:
        check(untouched(0x1188, 0x118C) and untouched(0xF000, 0xF040), 'no section 1: 0x1188 and 0xF000-0xF03F untouched')

    # HV 2: HTAB setup
    htab = has(reset)
    check(O(reset) == 0x28150000, 'orig 0x%X is cmplwi r21,0' % reset)
    if htab:
        check(btarget(reset) == 0xF040, '0x%X -> 0xF040' % reset)
        exp = [u32(dd1, 0x1DA8 + 4 * i) for i in range(29)]
        got = [W(0xF040 + 4 * i) for i in range(29)]
        diff = [(i, '%08X' % e, '%08X' % g) for i, (e, g) in enumerate(zip(exp, got)) if e != g]
        print('HTAB cave vs DD1 0x1DA8 differences:', diff)
        check(diff == [(4, '70800040', '70850040'), (7, '70800080', '70850080'), (22, '4320FFF8', '4200FFF8')],
              'HTAB cave differs from DD1 only in the two andi. (r0 -> r5) and the bdnz hint')
        check(W(0xF040 + 29 * 4) == 0x28150000, 'HTAB cave ends with cmplwi r21,0')
        check(btarget(0xF040 + 30 * 4) == reset + 4, 'HTAB cave returns to 0x%X' % (reset + 4))
    else:
        check(untouched(reset, reset + 4) and untouched(0xF040, 0xF100), 'no section 2: 0x%X and 0xF040-0xF0FF untouched' % reset)

    # 2b: only with section 2
    check(all(O(a) == o for a, o, _ in mm), '2b originals')
    if htab:
        for a, o, n in mm:
            check(W(a) == n, '2b 0x%X: %08X -> %08X' % (a + 0x80000000, o, n))
    else:
        check(all(W(a) == O(a) for a, _, _ in mm), 'no section 2: 2b sites untouched')


def checks_17489():
    # HV 1, 2 and kernel 2b (checked in full when present, else untouched)
    checks_tlb_htab(0x1940, [(0xAEB6C, 0x616BFFFF, 0x616BFFBF),      # MmInitializeSystemPhase0 ori
                             (0x1D0860, 0x0001FFFF, 0x0001FFBF),     # MmHighestPhysicalPage init
                             (0xAE894, 0x614AFFFF, 0x614AFFBF)])     # title PFN region end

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



def checks_17559():
    # HV 1, 2 and kernel 2b (17559 reset site is 17489's 0x1940 moved by -0x40;
    # this kernel never writes MmHighestPhysicalPage, so 2b is its .data value
    # and the title PFN region end)
    checks_tlb_htab(0x1900, [(0x170778, 0x0001FFFF, 0x0001FFBF),     # MmHighestPhysicalPage init
                             (0x85DC8, 0x614AFFFF, 0x614AFFBF)])     # title PFN region end

    # HV 3: HID1
    check(O(0x9158) == 0x3D80FFFF, 'orig 0x9158 is lis r12,-1')
    check(btarget(0x9158) == 0xF100, '0x9158 -> 0xF100')
    exp = [u32(dd1, 0x580C + 4 * i) for i in range(13)]
    got = [W(0xF100 + 4 * i) for i in range(13)]
    check(exp == got, 'HID1 cave == DD1 0x580C-0x583C words')
    check(W(0xF100 + 13 * 4) == 0x3D80FFFF, 'HID1 cave replays lis r12,-1')
    check(btarget(0xF100 + 14 * 4) == 0x915C, 'HID1 cave returns to 0x915C')

    # HV 5: VID choice
    check(O(0x9424) == 0x57E907FE and btarget(0x9424) == 0xF180, '0x9424 (clrlwi r9,r31,31) -> 0xF180')
    check(W(0xF180) == 0x57E907FE, 'VID cave replays clrlwi r9,r31,31')
    check(W(0xF184) == O(0x9488) == 0x790AC760, 'VID cave extrdi r10,r8,3,21 == 17559 encoding at 0x9488')
    check(W(0xF188) == O(0x9408) == 0x790B46A0, 'VID cave extrdi r11,r8,6,2 == 17559 encoding at 0x9408')
    check(W(0xF19C) == 0x39400000 and W(0xF1A0) == 0x7FA7EB78, 'VID cave li r10,0 / mr r7,r29')
    check(W(0xF1AC) == 0x7CEAE850, 'VID cave subf r7,r10,r29')
    check(btarget(0xF1B4) == 0x94A0, 'VID cave returns to 0x94A0')
    check(O(0x94A0) == 0x2B090000, '0x94A0 is cmplwi cr6,r9,0')

    # HvxBlowFuses: only the base khv_17559.S patch (li r3,1; blr at 0xA560) may touch it
    check(all(W(a) == O(a) for a in range(0xA560, 0xA7CC, 4)) or
          (W(0xA560) == 0x38600001 and W(0xA564) == 0x4E800020 and all(W(a) == O(a) for a in range(0xA568, 0xA7CC, 4))),
          'HvpBlowFuses: untouched, or only the base li r3,1; blr at 0xA560')

    # no section 9: the base khv_17559.S nops the only call to the 2BL re-check
    x = O(0x76D0)
    check(x >> 26 == 18 and (x & 3) == 1 and 0x76D0 + ((x & 0x03FFFFFC) - ((x & 0x02000000) << 1)) == 0x6E68, '0x76D0 is bl 0x6E68')
    check(W(0x76D0) == 0x60000000, '0x76D0 bl 0x6E68 -> nop (base set)')
    check(untouched(0x6E68, 0x7310), 'no section 9: 0x6E68-0x730F untouched')

    # 10: retail-HV fuse-mode check in sub_A120 (mode 0/2 with header 0x30 bit 0x8000 set)
    check(O(0x30) == 0x00008000, 'HV header dword 0x30 is 0x8000 (retail)')
    check(O(0xA3E4) == 0x81400030 and O(0xA3E8) == 0x554A0420 and O(0xA3F0) == 0x419A001C, '0xA3E4-0xA3F0 test dword 0x30 bit 0x8000')
    check(O(0xA3F4) == 0x4BFF5E25 and W(0xA3F4) == 0x60000000, '0xA3F4 bl hv_panic -> nop')
    check(W(0xA408) == O(0xA408) == 0x4BFF5E11 and W(0xA438) == O(0xA438), '0xA408/0xA438 panics left alone')

    # HV header flags: sub_7310 (0x7310, manufacturing-mode switch) is left
    # alone, and the FlagFixer at 0xB510 is the base one (clear 0x21). The DD1
    # images' DevGL chain sets 0x2, 0x8 and 0x1000 itself (commit 3fa9b98)
    check(untouched(0x7310, 0x73B8), 'sub_7310 (manufacturing-mode switch) untouched')
    check([W(0xB510 + 4 * i) for i in range(5)] == [0x7D0802A6, 0xA0600006, 0x38800021, 0x7C632078, 0xB0600006],
          'FlagFixer: lhz r3,6(0); andc 0x21; sth r3,6(0)')

    # 7: kernel console type (VdDetectSystemType)
    check(O(0x15EC2C) == 0x7D7F42A6, '0x8015EC2C is mfpvr r11')
    check(O(0x15EC38) == 0x61290200 and O(0x15EC48) == 0x61290300, 'compares against 0x710200 and 0x710300')
    check(O(0x15EC34) == 0x556B003E and W(0x15EC34) == 0x616B0200, '0x8015EC34 clrlwi r11,r11,0 -> ori r11,r11,0x200')

    # caves were empty
    for lo, hi in ((0xF000, 0xF1C0), (0x162000, 0x170000)):
        check(not any(orig[lo:hi]), 'cave %X-%X was zero' % (lo, hi))


{'17489': checks_17489, '17559': checks_17559}[version]()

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


if sites_fn != '-' and any(a == KCAVE for a, _ in blocks):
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
open(image_fn + '.dd1test', 'wb').write(img) if len(sys.argv) > 6 else None
