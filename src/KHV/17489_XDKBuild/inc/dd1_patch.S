# ============================================================================
#  dd1_patch.S - Waternoose DD1 workarounds for the 17489 HV and kernel
# ============================================================================
#
#  Include this after macros.S and before the 0xFFFFFFFF terminator, e.g. in
#  khv_17489.S:
#
#      .ifdef dd1
#      .include "dd1_patch.S"
#      .endif
#
#  Each change copies something the 2.0.1838.1 DD1 build (HV + xboxkrnlw1d)
#  does differently from the 2.0.1838 DD2 build (HV + xboxkrnlw2d). Apart
#  from layout shifts and the HV header magic (0x5E3E vs 0x5E4E), these were
#  the only CPU-related differences found between the two. None of this has
#  been run on hardware.
#
#  Sections 5-7 handle the DD1 PVR (0x00710100) itself. The HV only does
#  ordered PVR compares (0x710500, 0x710700, 0x710900), so a DD1 takes the
#  same paths as the original 90nm Xenon parts (0x7102xx/0x7103xx). Those
#  paths have no voltage cap, no VCS, and the old wrapped 6-bit VID encoding.
#  The kernel's console-type check is the one exact match (section 7).
#
#  Optional flags:
#    dd1_skip_kpad     leave out the kernel mtmsrd padding (section 4) so
#                      the HV changes can be tested on their own
#    dd1_soc_like_1838 skip the SoC register writes 17489 added after 1838
#                      (section 8); for A/B testing if the HV hangs early
#
#  Caves (all zero in the stock 17489 image):
#    HV      0xF000-0xF1BF         (FlagFixer uses 0xB188, FixFuses 0xB400;
#                                   the RGLoader set also uses 0xB208-0xB328,
#                                   0xB500, 0xC000 and 0xCC00)
#    kernel  0x801C2000-0x801C3747 (.text ends at 0x801C1770; kdnet uses
#                                   0x801C17C0-0x801C1807, sysroot_hdd
#                                   0x801C1850-0x801C187F)
# ============================================================================

.set SPR_SDR1,  25
.set SPR_LPCR,  318
.set SPR_HID1,  1009

# ============================================================================
#  1. TLB miss handler: choose the TLB way from the decrementer
#
#  17489 (like 1838 DD2) picks the way from TLB_Index_Hint (SPR 0x3B2). The
#  1838 DD1 HV never reads that SPR and uses 1 << (DEC & 3) instead (DD1 HV
#  0x1100). r5 and r13 are scratch here; r13 is reloaded from HSPRG1 by the
#  instruction after the patch site.
# ============================================================================
.set DD1_TlbMissHint, 0x00001188    # mfspr r5, 0x3B2
.set DD1_TlbWayCave,  0x0000F000

MAKEPATCH DD1_TlbMissHint
0:
    MAKEBRANCH DD1_TlbWayCave
9:

MAKEPATCH DD1_TlbWayCave
0:
    mfdec   %r13
    li      %r5, 1
    clrlwi  %r13, %r13, 30
    slw     %r5, %r5, %r13
    MAKEBRANCH (DD1_TlbMissHint + 4)
9:

# ============================================================================
#  2. Hardware page table instead of software TLB reload
#
#  The DD1 HV reset path (DD1 HV 0x1DA8-0x1E18) points SDR1 at the top
#  256KB of RAM, has thread 0 zero that table, and clears LPCR bit 53 (the
#  software-TLB bit the 1BL/2BL set). The table is never filled, so the
#  hardware walk always fails and the miss arrives at the software handler
#  as an ordinary storage fault. 17489 has the same reset code without this
#  block, and it goes in at the same spot, after the HID 0x399 setup. r3-r5
#  are dead here (r5 is reloaded at 0x1988), and r21 is the thread number.
#
#  The SDR1 write and LPCR change are done on even threads only, as in DD1.
#  The 17489 shadowboot path sets LPCR bit 53 again before it hands off
#  (HV 0x30048), the same as DD1 HV 0x2338.
# ============================================================================
.set DD1_ResetHtab, 0x00001940      # cmplwi r21, 0
.set DD1_HtabCave,  0x0000F040

MAKEPATCH DD1_ResetHtab
0:
    MAKEBRANCH DD1_HtabCave
9:

MAKEPATCH DD1_HtabCave
0:
    andi.   %r3, %r21, 1            # odd threads: nothing to do
    bne     4f
    lhz     %r4, 6(0)               # boot flags from the HV header
    lis     %r3, 0x2000             # 512MB
    andi.   %r5, %r4, 0x40          # 256MB
    beq     1f
    srwi    %r3, %r3, 1
1:
    andi.   %r5, %r4, 0x80          # 1GB
    beq     2f
    slwi    %r3, %r3, 1
2:
    addis   %r3, %r3, -4            # HTABORG = top - 256KB, HTABSIZE = 0
    mtspr   SPR_SDR1, %r3
    cmplwi  %r21, 0
    bne     3f
    mfspr   %r3, SPR_SDR1           # thread 0 zeroes the 256KB table
    clrrwi  %r3, %r3, 16
    li      %r4, 1
    insrdi  %r3, %r4, 1, 0          # set bit 0: real address, no HRMOR
    li      %r4, 0x800
    mtctr   %r4
5:
    .long   0x7C201FEC              # dcbz128 0, r3 (xenon-as lacks it)
    addi    %r3, %r3, 0x80
    bdnz    5b                      # DD1 has 0x4320FFF8 (bdnz+); xenon-as
                                    # rejects BO=25, so no hint here
3:
    mfspr   %r3, SPR_LPCR           # clear LPCR bit 53
    li      %r4, 0
    insrdi  %r3, %r4, 1, 53
    isync
    mtspr   SPR_LPCR, %r3
    isync
4:
    cmplwi  %r21, 0                 # replaced instruction
    MAKEBRANCH (DD1_ResetHtab + 4)
9:

# ----------------------------------------------------------------------------
#  2b. Keep the kernel out of that 256KB
#
#  The DD1 kernel sets MmHighestPhysicalPage to 0x1FFBF/0x3FFBF where DD2
#  uses 0x1FFFF/0x3FFFF (w1d MmInitializeSystemPhase0, plus the .data
#  initial value). 17489 MmInitializeSystemPhase0 does the same with
#  lis 1/3 + ori 0xFFFF and stores it at 0x801D0860.
# ----------------------------------------------------------------------------
KMAKEPATCH 0x800AEB6C               # ori r11, r11, 0xFFFF
0:
    ori     %r11, %r11, 0xFFBF
9:

KMAKEPATCH 0x801D0860               # MmHighestPhysicalPage initial value
0:
    .long   0x0001FFBF
9:

# ============================================================================
#  3. Power-mode change: clear HID1 bit 25 before changing the clock ratio
#
#  In the routine that writes PRV (SoC 0x61188), the DD1 HV inserts this
#  between the IIC priority write (+8 = 0x78, eieio, read back, isync) and
#  the PRV update (DD1 HV 0x580C-0x583C). The 2BL sets the bit; the DD1 HV
#  clears it here and never sets it again. 17489 has the same sequence at
#  0x8DF8-0x8E14 (the HvpSetPowerMode transition), and the PRV update starts
#  at 0x8E18. The replaced code reloads r11 and r12. The other 17489 PRV
#  writes (0x8B6C, 0x9278, 0x9378) only run when PVR >= 0x710700, and
#  0x8898/0x88C0 match DD1 0x5530/0x5558, which the DD1 HV left alone.
# ============================================================================
.set DD1_PowerModePrv, 0x00008E18   # lis r12, -1
.set DD1_Hid1Cave,     0x0000F100

MAKEPATCH DD1_PowerModePrv
0:
    MAKEBRANCH DD1_Hid1Cave
9:

MAKEPATCH DD1_Hid1Cave
0:
    mfspr   %r11, SPR_HID1
    sync
    li      %r12, -2
    rldicr  %r12, %r12, 38, 63      # ~(1 << 38): HID1 bit 25 (IBM order)
    and     %r11, %r11, %r12
    mtspr   SPR_HID1, %r11
    sync
    isync
    ld      %r11, 0(0)              # dummy load + isync, as DD1 does
    cmpldi  %cr6, %r11, 0
    beq     %cr6, 1f
    nop
1:
    isync
    lis     %r12, -1                # replaced instruction
    MAKEBRANCH (DD1_PowerModePrv + 4)
9:

# ============================================================================
#  5. HvpSetPowerMode: pick the VID the way the 1838 DD1 HV does
#
#  Both builds read a base VID from PRV bits 48-53 and an offset from bits
#  40-42. If bits 56-61 are 0 or 0x3B, both use a base of 0x30 instead
#  (1838 also zeroes the offset then). The difference is how they use them:
#    1838 DD1 (HV 0x5998):  full = (base - offset) & 0x3F,  slow = base
#    17489    (HV 0x90E4):  full = base + AAPS,  slow = base + 2 * offset
#  AAPS is XConfig(2,7) - 0x80, applied only if it is 0x79-0x87, so +/-7.
#  A larger VID code means a lower voltage. So on a DD1 with a programmed
#  VID, 17489 runs full speed `offset` steps lower than 1838 did, and an
#  AAPS byte in the config could move it either way. This puts the 1838
#  choice back. The base in r29, the full/slow flag in r9 and the ratio
#  selection after 0x9160 stay as they are. The transition routine still
#  writes the VID through PRV (0x8840); for this PVR, sub_86F8 applies no
#  cap. r10 and r11 are dead until 0x9198.
# ============================================================================
.set DD1_PowerModeVid,    0x000090E4   # clrlwi r9, r31, 31
.set DD1_PowerModeVidRet, 0x00009160   # cmplwi cr6, r9, 0
.set DD1_VidCave,         0x0000F180

MAKEPATCH DD1_PowerModeVid
0:
    MAKEBRANCH DD1_VidCave
9:

MAKEPATCH DD1_VidCave
0:
    clrlwi  %r9, %r31, 31           # replaced: r9 = full-speed request
    extrdi  %r10, %r8, 3, 21        # offset = (PRV >> 40) & 7
    extrdi  %r11, %r8, 6, 2         # PRV bits 56-61
    cmpldi  %cr6, %r11, 0
    beq     %cr6, 1f
    cmpldi  %cr6, %r11, 0x3B
    bne     %cr6, 2f
1:
    li      %r10, 0                 # no programmed VID: base 0x30, no offset
2:
    mr      %r7, %r29               # slow (ratio 4): base
    cmplwi  %cr6, %r9, 0
    beq     %cr6, 3f
    subf    %r7, %r10, %r29         # full (ratio 1): base - offset
    clrldi  %r7, %r7, 58
3:
    MAKEBRANCH DD1_PowerModeVidRet
9:

# ============================================================================
#  6. HvxBlowFuses: covered by khv_17489.S
#
#  The 1838 DD1 HV stubs HvxBlowFuses (syscall 0x26, HV 0x5AA0). In 17489
#  it's syscall 0x22 at 0xA1C8, and the stock code switches the CPU to VID
#  0x38 at ratio 4 even when no fuse bits are requested. The base
#  khv_17489.S already makes 0xA1C8 return 1 straight away (the same patch
#  as the RGLoader set), so nothing is needed here.
# ============================================================================

# ============================================================================
#  7. Kernel console-type detection: treat PVR 0x00710100 like 0x00710200
#
#  The function at 0x801B2010 sets the XboxHardwareInfo console type from
#  the GPU PCI ID and the PVR. It only runs when the board value it reads
#  first (0x801E6FC0) is >= 0x11. PVR 0x00710100 hits `twui r0, 0x19` (an
#  assert) at 0x801B210C. It then fails the 0x7102/0x7103 test, asserts
#  twice more, and ends up as WINCHESTER (type 6). This turns the first
#  assert into a branch to the 0x7102/0x7103 path at 0x801B24DC. That path
#  requires a GPU below 0x5831 and gives type 1 ("ZEPHYR"), the same as a
#  DD2 part on the same board. The only other kernel PVR read (0x800F84B0) checks just
#  0x710700/0x710800.
# ============================================================================
KMAKEPATCH 0x801B210C               # twui r0, 0x19
0:
    KMAKEBRANCH 0x801B24DC
9:

# ============================================================================
#  8. Optional: leave out the SoC writes 17489 added after 1838
#
#  For PVR < 0x710700, the 17489 HV init at 0x2AC0 writes registers that the
#  1838 HV init (DD1/DD2 0x2B50) never touches. These are 0x60430, 0x60530,
#  0x60630, 0x60700, 0x60840, 0x40000, 0x48000 and 0x30000. The 1838 init
#  only writes 0x43000, 0x43110 and 0x33110, which 17489 still writes too.
#  The power transition (0x8AC0) also sets a nibble of 0x48000 before
#  switching to slow (0x8CD4) and after reaching full speed (0x8F84). No
#  1838 HV, 2BL, 4BL or 1BL writes 0x48000 at all. This turns those ten
#  stores into nops so 17489 programs the SoC the way 1838 did.
# ============================================================================
.ifdef dd1_soc_like_1838
.irp addr, 0x2B24, 0x2B34, 0x2B48, 0x2BC8, 0x2BEC, 0x2C20, 0x2C54, 0x2C6C, 0x8CD4, 0x8F84
MAKEPATCH \addr
0:
    nop
9:
.endr
.endif  # dd1_soc_like_1838

# ============================================================================
#  4. Kernel: 3-slot gap after mtmsrd
#
#  The DD1 kernel follows mtmsrd with three `mr r8,r8` (or `nop; nop;
#  mr r8,r8` before an atomic) unless the next instruction is a conditional
#  branch. The DD2 kernel kept 8 of those 53 sites, and 17489 has none.
#  This sends each of the 298 17489 sites (mtmsrd in .xedata/.text that is
#  not followed by a bc) through a trampoline. The trampoline runs the
#  original mtmsrd and the three-instruction gap, then branches back. 32-bit
#  mtmsr is left alone; the DD1 kernel doesn't pad it either.
#
#  Not checked: whether any of these routines is copied and run from
#  another address, which would break the relative branches.
# ============================================================================
.ifndef dd1_skip_kpad

.set DD1_KpadCave, 0x801C2000

.macro DD1_KPAD_TRAMP site, orig
    .long   \orig
    mr      %r8, %r8
    mr      %r8, %r8
    mr      %r8, %r8
    KMAKEBRANCH (\site + 4)
.endm

.macro DD1_KPAD_SITE site, idx
KMAKEPATCH \site
0:
    KMAKEBRANCH (DD1_KpadCave + (\idx * 20))
9:
.endm

KMAKEPATCH DD1_KpadCave
0:
    DD1_KPAD_TRAMP 0x80081CE8, 0x7DA10164    #   0 -> lwarx
    DD1_KPAD_TRAMP 0x80081E1C, 0x7DA10164    #   1 -> lwarx
    DD1_KPAD_TRAMP 0x80081E60, 0x7DA10164    #   2 -> lwarx
    DD1_KPAD_TRAMP 0x800821D8, 0x7DA10164    #   3 -> lwarx
    DD1_KPAD_TRAMP 0x80082360, 0x7DA10164    #   4 -> lwarx
    DD1_KPAD_TRAMP 0x800823D8, 0x7DA10164    #   5 -> lwarx
    DD1_KPAD_TRAMP 0x8008244C, 0x7DA10164    #   6 -> lwarx
    DD1_KPAD_TRAMP 0x80082DAC, 0x7DA10164    #   7 -> lwarx
    DD1_KPAD_TRAMP 0x80082DF4, 0x7DA10164    #   8 -> lwarx
    DD1_KPAD_TRAMP 0x80082E40, 0x7DA10164    #   9 -> lwarx
    DD1_KPAD_TRAMP 0x80082E9C, 0x7DA10164    #  10 -> lwarx
    DD1_KPAD_TRAMP 0x80082FEC, 0x7DA10164    #  11 -> lwarx
    DD1_KPAD_TRAMP 0x80083308, 0x7DA10164    #  12 -> lwarx
    DD1_KPAD_TRAMP 0x8008332C, 0x7D410164    #  13 -> alu
    DD1_KPAD_TRAMP 0x80083400, 0x7DA10164    #  14 -> lwarx
    DD1_KPAD_TRAMP 0x80083430, 0x7DA10164    #  15 -> lwarx
    DD1_KPAD_TRAMP 0x80083D1C, 0x7DA10164    #  16 -> lwarx
    DD1_KPAD_TRAMP 0x80083ED4, 0x7DA10164    #  17 -> lwarx
    DD1_KPAD_TRAMP 0x80083EF8, 0x7D410164    #  18 -> alu
    DD1_KPAD_TRAMP 0x80083F70, 0x7DA10164    #  19 -> lwarx
    DD1_KPAD_TRAMP 0x80083F94, 0x7D210164    #  20 -> alu
    DD1_KPAD_TRAMP 0x80084034, 0x7DA10164    #  21 -> lwarx
    DD1_KPAD_TRAMP 0x80084CA8, 0x7DA10164    #  22 -> lwarx
    DD1_KPAD_TRAMP 0x80084D7C, 0x7DA10164    #  23 -> lwarx
    DD1_KPAD_TRAMP 0x80084EDC, 0x7DA10164    #  24 -> lwarx
    DD1_KPAD_TRAMP 0x80084F00, 0x7CE10164    #  25 -> alu
    DD1_KPAD_TRAMP 0x80084F3C, 0x7DA10164    #  26 -> lwarx
    DD1_KPAD_TRAMP 0x80084F60, 0x7DA10164    #  27 -> lwarx
    DD1_KPAD_TRAMP 0x80085C68, 0x7DA10164    #  28 -> lwarx
    DD1_KPAD_TRAMP 0x80085C8C, 0x7D210164    #  29 -> alu
    DD1_KPAD_TRAMP 0x80086794, 0x7DA10164    #  30 -> lwarx
    DD1_KPAD_TRAMP 0x800867B4, 0x7DA10164    #  31 -> lwarx
    DD1_KPAD_TRAMP 0x80086870, 0x7DA10164    #  32 -> lwarx
    DD1_KPAD_TRAMP 0x80086894, 0x7DA10164    #  33 -> lwarx
    DD1_KPAD_TRAMP 0x80086B94, 0x7DA10164    #  34 -> lwarx
    DD1_KPAD_TRAMP 0x8008711C, 0x7DA10164    #  35 -> lwarx
    DD1_KPAD_TRAMP 0x8008A5D8, 0x7DA10164    #  36 -> ldarx
    DD1_KPAD_TRAMP 0x8008A614, 0x7DA10164    #  37 -> ldarx
    DD1_KPAD_TRAMP 0x8008A638, 0x7CE10164    #  38 -> alu
    DD1_KPAD_TRAMP 0x8008A64C, 0x7CE10164    #  39 -> b
    DD1_KPAD_TRAMP 0x8008A65C, 0x7DA10164    #  40 -> ldarx
    DD1_KPAD_TRAMP 0x8008A678, 0x7CE10164    #  41 -> alu
    DD1_KPAD_TRAMP 0x8008B17C, 0x7DA10164    #  42 -> lwarx
    DD1_KPAD_TRAMP 0x8008B7DC, 0x7DA10164    #  43 -> lwarx
    DD1_KPAD_TRAMP 0x8008BB14, 0x7DA10164    #  44 -> lwarx
    DD1_KPAD_TRAMP 0x8008BB34, 0x7DA10164    #  45 -> lwarx
    DD1_KPAD_TRAMP 0x8008C058, 0x7DA10164    #  46 -> lwarx
    DD1_KPAD_TRAMP 0x8008C1CC, 0x7DA10164    #  47 -> lwarx
    DD1_KPAD_TRAMP 0x8008C5CC, 0x7DA10164    #  48 -> lwarx
    DD1_KPAD_TRAMP 0x8008D5D8, 0x7DA10164    #  49 -> lwarx
    DD1_KPAD_TRAMP 0x8008F1B4, 0x7DA10164    #  50 -> lwarx
    DD1_KPAD_TRAMP 0x8008F228, 0x7DA10164    #  51 -> lwarx
    DD1_KPAD_TRAMP 0x80091E20, 0x7DA10164    #  52 -> lwarx
    DD1_KPAD_TRAMP 0x80091E44, 0x7D210164    #  53 -> alu
    DD1_KPAD_TRAMP 0x800923AC, 0x7DA10164    #  54 -> lwarx
    DD1_KPAD_TRAMP 0x80092414, 0x7DA10164    #  55 -> lwarx
    DD1_KPAD_TRAMP 0x800925B8, 0x7DA10164    #  56 -> lwarx
    DD1_KPAD_TRAMP 0x80094CBC, 0x7DA10164    #  57 -> lwarx
    DD1_KPAD_TRAMP 0x80094D3C, 0x7DA10164    #  58 -> load
    DD1_KPAD_TRAMP 0x80094D4C, 0x7CE10164    #  59 -> b
    DD1_KPAD_TRAMP 0x80094D9C, 0x7DA10164    #  60 -> lwarx
    DD1_KPAD_TRAMP 0x80094E1C, 0x7DA10164    #  61 -> load
    DD1_KPAD_TRAMP 0x80094E2C, 0x7CE10164    #  62 -> b
    DD1_KPAD_TRAMP 0x80094E60, 0x7DA10164    #  63 -> lwarx
    DD1_KPAD_TRAMP 0x80096128, 0x7DA10164    #  64 -> lwarx
    DD1_KPAD_TRAMP 0x80096194, 0x7DA10164    #  65 -> lwarx
    DD1_KPAD_TRAMP 0x800961F8, 0x7DA10164    #  66 -> lwarx
    DD1_KPAD_TRAMP 0x8009621C, 0x7DA10164    #  67 -> lwarx
    DD1_KPAD_TRAMP 0x800962C4, 0x7DA10164    #  68 -> lwarx
    DD1_KPAD_TRAMP 0x800962F8, 0x7DA10164    #  69 -> lwarx
    DD1_KPAD_TRAMP 0x800969DC, 0x7DA10164    #  70 -> lwarx
    DD1_KPAD_TRAMP 0x800989AC, 0x7C810164    #  71 -> blr
    DD1_KPAD_TRAMP 0x800989B8, 0x7C610164    #  72 -> blr
    DD1_KPAD_TRAMP 0x80098AAC, 0x7D210164    #  73 -> alu
    DD1_KPAD_TRAMP 0x80098C28, 0x7D210164    #  74 -> store
    DD1_KPAD_TRAMP 0x80098C40, 0x7D010164    #  75 -> load
    DD1_KPAD_TRAMP 0x8009A3B0, 0x7DA10164    #  76 -> lwarx
    DD1_KPAD_TRAMP 0x8009ABA4, 0x7DA10164    #  77 -> load
    DD1_KPAD_TRAMP 0x8009ABB4, 0x7C810164    #  78 -> b
    DD1_KPAD_TRAMP 0x8009ABC4, 0x7DA10164    #  79 -> lwarx
    DD1_KPAD_TRAMP 0x8009ACA0, 0x7DA10164    #  80 -> load
    DD1_KPAD_TRAMP 0x8009ACB0, 0x7CC10164    #  81 -> b
    DD1_KPAD_TRAMP 0x8009ACF4, 0x7DA10164    #  82 -> lwarx
    DD1_KPAD_TRAMP 0x8009AE98, 0x7C010164    #  83 -> load
    DD1_KPAD_TRAMP 0x8009AFAC, 0x7CA10164    #  84 -> bl
    DD1_KPAD_TRAMP 0x8009AFB8, 0x7CA10164    #  85 -> load
    DD1_KPAD_TRAMP 0x8009AFDC, 0x7FA10164    #  86 -> mtspr
    DD1_KPAD_TRAMP 0x8009B008, 0x7CA10164    #  87 -> store
    DD1_KPAD_TRAMP 0x8009B018, 0x7CA10164    #  88 -> load
    DD1_KPAD_TRAMP 0x8009B02C, 0x7FA10164    #  89 -> mtspr
    DD1_KPAD_TRAMP 0x8009B068, 0x7FC10164    #  90 -> alu
    DD1_KPAD_TRAMP 0x8009B0C0, 0x7C810164    #  91 -> load
    DD1_KPAD_TRAMP 0x8009B0F8, 0x7DA10164    #  92 -> lwarx
    DD1_KPAD_TRAMP 0x8009B1A8, 0x7D210164    #  93 -> bl
    DD1_KPAD_TRAMP 0x8009B1B0, 0x7FC10164    #  94 -> alu
    DD1_KPAD_TRAMP 0x8009B1C0, 0x7DA10164    #  95 -> lwarx
    DD1_KPAD_TRAMP 0x8009B228, 0x7D210164    #  96 -> alu
    DD1_KPAD_TRAMP 0x8009B254, 0x7FC10164    #  97 -> load
    DD1_KPAD_TRAMP 0x8009B284, 0x7D210164    #  98 -> load
    DD1_KPAD_TRAMP 0x8009B2CC, 0x7DA10164    #  99 -> load
    DD1_KPAD_TRAMP 0x8009B2DC, 0x7CE10164    # 100 -> b
    DD1_KPAD_TRAMP 0x8009B388, 0x7FC10164    # 101 -> load
    DD1_KPAD_TRAMP 0x8009B3B0, 0x7C610164    # 102 -> mtspr
    DD1_KPAD_TRAMP 0x8009B3F0, 0x7F410164    # 103 -> alu
    DD1_KPAD_TRAMP 0x8009B40C, 0x7F210164    # 104 -> load
    DD1_KPAD_TRAMP 0x8009B438, 0x7F410164    # 105 -> load
    DD1_KPAD_TRAMP 0x8009B46C, 0x7DA10164    # 106 -> lwarx
    DD1_KPAD_TRAMP 0x8009BA28, 0x7C010164    # 107 -> load
    DD1_KPAD_TRAMP 0x8009BD70, 0x7D210164    # 108 -> load
    DD1_KPAD_TRAMP 0x8009BDC4, 0x7D410164    # 109 -> mfmsr
    DD1_KPAD_TRAMP 0x8009BDCC, 0x7DA10164    # 110 -> lwarx
    DD1_KPAD_TRAMP 0x8009BE20, 0x7C010164    # 111 -> alu
    DD1_KPAD_TRAMP 0x8009BE84, 0x7DA10164    # 112 -> load
    DD1_KPAD_TRAMP 0x8009BE94, 0x7D410164    # 113 -> b
    DD1_KPAD_TRAMP 0x8009BEE4, 0x7C810164    # 114 -> load
    DD1_KPAD_TRAMP 0x8009C73C, 0x7D410164    # 115 -> b
    DD1_KPAD_TRAMP 0x8009C8C4, 0x7C810164    # 116 -> load
    DD1_KPAD_TRAMP 0x8009CE40, 0x7CE10164    # 117 -> alu
    DD1_KPAD_TRAMP 0x8009CF30, 0x7C010164    # 118 -> alu
    DD1_KPAD_TRAMP 0x8009CFD4, 0x7CE10164    # 119 -> b
    DD1_KPAD_TRAMP 0x8009E1A4, 0x7DA10164    # 120 -> lwarx
    DD1_KPAD_TRAMP 0x8009E228, 0x7DA10164    # 121 -> lwarx
    DD1_KPAD_TRAMP 0x8009E25C, 0x7D610164    # 122 -> alu
    DD1_KPAD_TRAMP 0x8009E27C, 0x7DA10164    # 123 -> lwarx
    DD1_KPAD_TRAMP 0x8009E2CC, 0x7CE10164    # 124 -> alu
    DD1_KPAD_TRAMP 0x8009E2DC, 0x7DA10164    # 125 -> lwarx
    DD1_KPAD_TRAMP 0x8009E498, 0x7C010164    # 126 -> alu
    DD1_KPAD_TRAMP 0x8009E544, 0x7DA10164    # 127 -> alu
    DD1_KPAD_TRAMP 0x8009E588, 0x7FA10164    # 128 -> alu
    DD1_KPAD_TRAMP 0x8009E5BC, 0x7DA10164    # 129 -> load
    DD1_KPAD_TRAMP 0x8009E5DC, 0x7FE10164    # 130 -> load
    DD1_KPAD_TRAMP 0x8009EC74, 0x7DA10164    # 131 -> alu
    DD1_KPAD_TRAMP 0x8009ECB0, 0x7DA10164    # 132 -> load
    DD1_KPAD_TRAMP 0x8009ED60, 0x7CE10164    # 133 -> alu
    DD1_KPAD_TRAMP 0x8009ED78, 0x7C010164    # 134 -> alu
    DD1_KPAD_TRAMP 0x8009F654, 0x7DA10164    # 135 -> lwarx
    DD1_KPAD_TRAMP 0x800B2E58, 0x7DA10164    # 136 -> lwarx
    DD1_KPAD_TRAMP 0x800B2EBC, 0x7DA10164    # 137 -> lwarx
    DD1_KPAD_TRAMP 0x800B2EEC, 0x7DA10164    # 138 -> lwarx
    DD1_KPAD_TRAMP 0x800B2F8C, 0x7DA10164    # 139 -> load
    DD1_KPAD_TRAMP 0x800B2F9C, 0x7D610164    # 140 -> b
    DD1_KPAD_TRAMP 0x800B2FC0, 0x7DA10164    # 141 -> load
    DD1_KPAD_TRAMP 0x800B2FD0, 0x7D610164    # 142 -> b
    DD1_KPAD_TRAMP 0x800B30B8, 0x7DA10164    # 143 -> lwarx
    DD1_KPAD_TRAMP 0x800B30E0, 0x7DA10164    # 144 -> lwarx
    DD1_KPAD_TRAMP 0x800B3130, 0x7DA10164    # 145 -> lwarx
    DD1_KPAD_TRAMP 0x800B3180, 0x7DA10164    # 146 -> lwarx
    DD1_KPAD_TRAMP 0x800B5D98, 0x7DA10164    # 147 -> lwarx
    DD1_KPAD_TRAMP 0x800B5E88, 0x7DA10164    # 148 -> lwarx
    DD1_KPAD_TRAMP 0x800B5EE0, 0x7DA10164    # 149 -> lwarx
    DD1_KPAD_TRAMP 0x800B5FA4, 0x7DA10164    # 150 -> lwarx
    DD1_KPAD_TRAMP 0x800B609C, 0x7DA10164    # 151 -> lwarx
    DD1_KPAD_TRAMP 0x800C2BC0, 0x7DA10164    # 152 -> lwarx
    DD1_KPAD_TRAMP 0x800C2C2C, 0x7DA10164    # 153 -> lwarx
    DD1_KPAD_TRAMP 0x800C2C8C, 0x7DA10164    # 154 -> lwarx
    DD1_KPAD_TRAMP 0x800C2CEC, 0x7DA10164    # 155 -> lwarx
    DD1_KPAD_TRAMP 0x800C2D5C, 0x7DA10164    # 156 -> lwarx
    DD1_KPAD_TRAMP 0x800C3480, 0x7DA10164    # 157 -> lwarx
    DD1_KPAD_TRAMP 0x800CB60C, 0x7DA10164    # 158 -> lwarx
    DD1_KPAD_TRAMP 0x800CB6BC, 0x7DA10164    # 159 -> lwarx
    DD1_KPAD_TRAMP 0x800CB71C, 0x7DA10164    # 160 -> lwarx
    DD1_KPAD_TRAMP 0x800CB7C0, 0x7DA10164    # 161 -> lwarx
    DD1_KPAD_TRAMP 0x800CB7E8, 0x7DA10164    # 162 -> lwarx
    DD1_KPAD_TRAMP 0x800EA3D0, 0x7DA10164    # 163 -> lwarx
    DD1_KPAD_TRAMP 0x800EB9AC, 0x7DA10164    # 164 -> lwarx
    DD1_KPAD_TRAMP 0x800EBA3C, 0x7DA10164    # 165 -> lwarx
    DD1_KPAD_TRAMP 0x800F87C8, 0x7DA10164    # 166 -> lwarx
    DD1_KPAD_TRAMP 0x800F87EC, 0x7D010164    # 167 -> alu
    DD1_KPAD_TRAMP 0x801053D4, 0x7DA10164    # 168 -> lwarx
    DD1_KPAD_TRAMP 0x801053F8, 0x7D410164    # 169 -> alu
    DD1_KPAD_TRAMP 0x801058A0, 0x7DA10164    # 170 -> lwarx
    DD1_KPAD_TRAMP 0x80105A74, 0x7DA10164    # 171 -> lwarx
    DD1_KPAD_TRAMP 0x80105AB0, 0x7DA10164    # 172 -> lwarx
    DD1_KPAD_TRAMP 0x80105C68, 0x7DA10164    # 173 -> lwarx
    DD1_KPAD_TRAMP 0x80105F88, 0x7DA10164    # 174 -> lwarx
    DD1_KPAD_TRAMP 0x801061E0, 0x7DA10164    # 175 -> lwarx
    DD1_KPAD_TRAMP 0x8011F6A8, 0x7DA10164    # 176 -> lwarx
    DD1_KPAD_TRAMP 0x8011FE54, 0x7DA10164    # 177 -> lwarx
    DD1_KPAD_TRAMP 0x80122D94, 0x7DA10164    # 178 -> lwarx
    DD1_KPAD_TRAMP 0x80124044, 0x7DA10164    # 179 -> lwarx
    DD1_KPAD_TRAMP 0x80125530, 0x7DA10164    # 180 -> lwarx
    DD1_KPAD_TRAMP 0x80125DF0, 0x7DA10164    # 181 -> lwarx
    DD1_KPAD_TRAMP 0x80125E14, 0x7D210164    # 182 -> alu
    DD1_KPAD_TRAMP 0x80125EE4, 0x7DA10164    # 183 -> lwarx
    DD1_KPAD_TRAMP 0x80125F08, 0x7D210164    # 184 -> alu
    DD1_KPAD_TRAMP 0x80126358, 0x7DA10164    # 185 -> lwarx
    DD1_KPAD_TRAMP 0x80126F30, 0x7DA10164    # 186 -> lwarx
    DD1_KPAD_TRAMP 0x80127014, 0x7DA10164    # 187 -> lwarx
    DD1_KPAD_TRAMP 0x80127910, 0x7DA10164    # 188 -> lwarx
    DD1_KPAD_TRAMP 0x80127934, 0x7D010164    # 189 -> alu
    DD1_KPAD_TRAMP 0x80129394, 0x7DA10164    # 190 -> lwarx
    DD1_KPAD_TRAMP 0x801299A4, 0x7DA10164    # 191 -> lwarx
    DD1_KPAD_TRAMP 0x801299C0, 0x7DA10164    # 192 -> lwarx
    DD1_KPAD_TRAMP 0x8012A28C, 0x7DA10164    # 193 -> lwarx
    DD1_KPAD_TRAMP 0x8012A2A8, 0x7DA10164    # 194 -> lwarx
    DD1_KPAD_TRAMP 0x8012A340, 0x7DA10164    # 195 -> lwarx
    DD1_KPAD_TRAMP 0x8012A594, 0x7DA10164    # 196 -> lwarx
    DD1_KPAD_TRAMP 0x8012A638, 0x7DA10164    # 197 -> lwarx
    DD1_KPAD_TRAMP 0x8012A6B0, 0x7DA10164    # 198 -> lwarx
    DD1_KPAD_TRAMP 0x8012A728, 0x7DA10164    # 199 -> lwarx
    DD1_KPAD_TRAMP 0x8012A8C4, 0x7DA10164    # 200 -> lwarx
    DD1_KPAD_TRAMP 0x8012BEF8, 0x7DA10164    # 201 -> lwarx
    DD1_KPAD_TRAMP 0x8012BF14, 0x7DA10164    # 202 -> lwarx
    DD1_KPAD_TRAMP 0x8012EBB4, 0x7DA10164    # 203 -> lwarx
    DD1_KPAD_TRAMP 0x8012FBB0, 0x7DA10164    # 204 -> lwarx
    DD1_KPAD_TRAMP 0x801306E4, 0x7DA10164    # 205 -> lwarx
    DD1_KPAD_TRAMP 0x8013B388, 0x7DA10164    # 206 -> lwarx
    DD1_KPAD_TRAMP 0x80147D68, 0x7DA10164    # 207 -> lwarx
    DD1_KPAD_TRAMP 0x80148314, 0x7DA10164    # 208 -> lwarx
    DD1_KPAD_TRAMP 0x801483BC, 0x7DA10164    # 209 -> lwarx
    DD1_KPAD_TRAMP 0x801484D0, 0x7DA10164    # 210 -> lwarx
    DD1_KPAD_TRAMP 0x80148510, 0x7DA10164    # 211 -> lwarx
    DD1_KPAD_TRAMP 0x8014856C, 0x7DA10164    # 212 -> lwarx
    DD1_KPAD_TRAMP 0x8016C3BC, 0x7DA10164    # 213 -> lwarx
    DD1_KPAD_TRAMP 0x8016C3E4, 0x7DA10164    # 214 -> lwarx
    DD1_KPAD_TRAMP 0x8016C40C, 0x7DA10164    # 215 -> lwarx
    DD1_KPAD_TRAMP 0x8016C434, 0x7DA10164    # 216 -> lwarx
    DD1_KPAD_TRAMP 0x8016C45C, 0x7DA10164    # 217 -> lwarx
    DD1_KPAD_TRAMP 0x8016C484, 0x7DA10164    # 218 -> lwarx
    DD1_KPAD_TRAMP 0x8016C4B4, 0x7DA10164    # 219 -> lwarx
    DD1_KPAD_TRAMP 0x8016C4D8, 0x7D210164    # 220 -> blr
    DD1_KPAD_TRAMP 0x80178938, 0x7DA10164    # 221 -> lwarx
    DD1_KPAD_TRAMP 0x80178B74, 0x7DA10164    # 222 -> lwarx
    DD1_KPAD_TRAMP 0x80178BE8, 0x7DA10164    # 223 -> lwarx
    DD1_KPAD_TRAMP 0x80178CCC, 0x7DA10164    # 224 -> lwarx
    DD1_KPAD_TRAMP 0x8017C7DC, 0x7DA10164    # 225 -> lwarx
    DD1_KPAD_TRAMP 0x8017C880, 0x7DA10164    # 226 -> lwarx
    DD1_KPAD_TRAMP 0x8017CA08, 0x7DA10164    # 227 -> lwarx
    DD1_KPAD_TRAMP 0x8017EAE8, 0x7DA10164    # 228 -> lwarx
    DD1_KPAD_TRAMP 0x8017FF4C, 0x7DA10164    # 229 -> lwarx
    DD1_KPAD_TRAMP 0x8017FF6C, 0x7DA10164    # 230 -> ldarx
    DD1_KPAD_TRAMP 0x8017FF90, 0x7DA10164    # 231 -> lwarx
    DD1_KPAD_TRAMP 0x801800A4, 0x7DA10164    # 232 -> lwarx
    DD1_KPAD_TRAMP 0x80180294, 0x7DA10164    # 233 -> lwarx
    DD1_KPAD_TRAMP 0x8018032C, 0x7DA10164    # 234 -> lwarx
    DD1_KPAD_TRAMP 0x80180488, 0x7DA10164    # 235 -> lwarx
    DD1_KPAD_TRAMP 0x801804AC, 0x7DA10164    # 236 -> ldarx
    DD1_KPAD_TRAMP 0x801804E0, 0x7DA10164    # 237 -> lwarx
    DD1_KPAD_TRAMP 0x80180504, 0x7DA10164    # 238 -> ldarx
    DD1_KPAD_TRAMP 0x80180560, 0x7DA10164    # 239 -> lwarx
    DD1_KPAD_TRAMP 0x80180584, 0x7DA10164    # 240 -> ldarx
    DD1_KPAD_TRAMP 0x80180680, 0x7DA10164    # 241 -> lwarx
    DD1_KPAD_TRAMP 0x801806E4, 0x7DA10164    # 242 -> lwarx
    DD1_KPAD_TRAMP 0x80180738, 0x7DA10164    # 243 -> lwarx
    DD1_KPAD_TRAMP 0x80180790, 0x7DA10164    # 244 -> lwarx
    DD1_KPAD_TRAMP 0x801807B4, 0x7DA10164    # 245 -> ldarx
    DD1_KPAD_TRAMP 0x80183B30, 0x7DA10164    # 246 -> lwarx
    DD1_KPAD_TRAMP 0x80188520, 0x7DA10164    # 247 -> lwarx
    DD1_KPAD_TRAMP 0x8019921C, 0x7DA10164    # 248 -> lwarx
    DD1_KPAD_TRAMP 0x80199304, 0x7DA10164    # 249 -> lwarx
    DD1_KPAD_TRAMP 0x80199328, 0x7DA10164    # 250 -> lwarx
    DD1_KPAD_TRAMP 0x8019C1FC, 0x7DA10164    # 251 -> lwarx
    DD1_KPAD_TRAMP 0x8019CFE4, 0x7DA10164    # 252 -> lwarx
    DD1_KPAD_TRAMP 0x8019DA40, 0x7DA10164    # 253 -> lwarx
    DD1_KPAD_TRAMP 0x8019DBEC, 0x7DA10164    # 254 -> lwarx
    DD1_KPAD_TRAMP 0x8019E704, 0x7DA10164    # 255 -> lwarx
    DD1_KPAD_TRAMP 0x8019F064, 0x7DA10164    # 256 -> lwarx
    DD1_KPAD_TRAMP 0x8019F264, 0x7DA10164    # 257 -> lwarx
    DD1_KPAD_TRAMP 0x8019F2D4, 0x7DA10164    # 258 -> lwarx
    DD1_KPAD_TRAMP 0x8019F35C, 0x7DA10164    # 259 -> lwarx
    DD1_KPAD_TRAMP 0x8019F4A8, 0x7DA10164    # 260 -> lwarx
    DD1_KPAD_TRAMP 0x8019F514, 0x7DA10164    # 261 -> lwarx
    DD1_KPAD_TRAMP 0x8019F624, 0x7DA10164    # 262 -> lwarx
    DD1_KPAD_TRAMP 0x8019F878, 0x7DA10164    # 263 -> lwarx
    DD1_KPAD_TRAMP 0x801AB134, 0x7DA10164    # 264 -> lwarx
    DD1_KPAD_TRAMP 0x801AB15C, 0x7DA10164    # 265 -> lwarx
    DD1_KPAD_TRAMP 0x801AE52C, 0x7DA10164    # 266 -> lwarx
    DD1_KPAD_TRAMP 0x801AE6B8, 0x7DA10164    # 267 -> lwarx
    DD1_KPAD_TRAMP 0x801AE6EC, 0x7DA10164    # 268 -> lwarx
    DD1_KPAD_TRAMP 0x801AEF20, 0x7DA10164    # 269 -> lwarx
    DD1_KPAD_TRAMP 0x801AF038, 0x7DA10164    # 270 -> lwarx
    DD1_KPAD_TRAMP 0x801AF504, 0x7DA10164    # 271 -> lwarx
    DD1_KPAD_TRAMP 0x801AF598, 0x7DA10164    # 272 -> lwarx
    DD1_KPAD_TRAMP 0x801AFE80, 0x7DA10164    # 273 -> lwarx
    DD1_KPAD_TRAMP 0x801AFEA8, 0x7DA10164    # 274 -> lwarx
    DD1_KPAD_TRAMP 0x801AFF04, 0x7DA10164    # 275 -> lwarx
    DD1_KPAD_TRAMP 0x801B0114, 0x7DA10164    # 276 -> lwarx
    DD1_KPAD_TRAMP 0x801B0140, 0x7DA10164    # 277 -> lwarx
    DD1_KPAD_TRAMP 0x801B12EC, 0x7DA10164    # 278 -> lwarx
    DD1_KPAD_TRAMP 0x801B1EA0, 0x7DA10164    # 279 -> lwarx
    DD1_KPAD_TRAMP 0x801B20D0, 0x7DA10164    # 280 -> lwarx
    DD1_KPAD_TRAMP 0x801B2508, 0x7DA10164    # 281 -> lwarx
    DD1_KPAD_TRAMP 0x801B5480, 0x7DA10164    # 282 -> lwarx
    DD1_KPAD_TRAMP 0x801B57CC, 0x7DA10164    # 283 -> lwarx
    DD1_KPAD_TRAMP 0x801B5830, 0x7DA10164    # 284 -> lwarx
    DD1_KPAD_TRAMP 0x801B5ABC, 0x7DA10164    # 285 -> lwarx
    DD1_KPAD_TRAMP 0x801B7018, 0x7DA10164    # 286 -> lwarx
    DD1_KPAD_TRAMP 0x801B9D88, 0x7DA10164    # 287 -> lwarx
    DD1_KPAD_TRAMP 0x801BA2B8, 0x7DA10164    # 288 -> lwarx
    DD1_KPAD_TRAMP 0x801BA340, 0x7DA10164    # 289 -> lwarx
    DD1_KPAD_TRAMP 0x801BA674, 0x7DA10164    # 290 -> lwarx
    DD1_KPAD_TRAMP 0x801BA8EC, 0x7DA10164    # 291 -> lwarx
    DD1_KPAD_TRAMP 0x801BE318, 0x7DA10164    # 292 -> lwarx
    DD1_KPAD_TRAMP 0x801C0628, 0x7DA10164    # 293 -> lwarx
    DD1_KPAD_TRAMP 0x801C06F0, 0x7DA10164    # 294 -> lwarx
    DD1_KPAD_TRAMP 0x801C0868, 0x7DA10164    # 295 -> lwarx
    DD1_KPAD_TRAMP 0x801C0E94, 0x7DA10164    # 296 -> lwarx
    DD1_KPAD_TRAMP 0x801C0F8C, 0x7DA10164    # 297 -> lwarx
9:

    DD1_KPAD_SITE 0x80081CE8, 0
    DD1_KPAD_SITE 0x80081E1C, 1
    DD1_KPAD_SITE 0x80081E60, 2
    DD1_KPAD_SITE 0x800821D8, 3
    DD1_KPAD_SITE 0x80082360, 4
    DD1_KPAD_SITE 0x800823D8, 5
    DD1_KPAD_SITE 0x8008244C, 6
    DD1_KPAD_SITE 0x80082DAC, 7
    DD1_KPAD_SITE 0x80082DF4, 8
    DD1_KPAD_SITE 0x80082E40, 9
    DD1_KPAD_SITE 0x80082E9C, 10
    DD1_KPAD_SITE 0x80082FEC, 11
    DD1_KPAD_SITE 0x80083308, 12
    DD1_KPAD_SITE 0x8008332C, 13
    DD1_KPAD_SITE 0x80083400, 14
    DD1_KPAD_SITE 0x80083430, 15
    DD1_KPAD_SITE 0x80083D1C, 16
    DD1_KPAD_SITE 0x80083ED4, 17
    DD1_KPAD_SITE 0x80083EF8, 18
    DD1_KPAD_SITE 0x80083F70, 19
    DD1_KPAD_SITE 0x80083F94, 20
    DD1_KPAD_SITE 0x80084034, 21
    DD1_KPAD_SITE 0x80084CA8, 22
    DD1_KPAD_SITE 0x80084D7C, 23
    DD1_KPAD_SITE 0x80084EDC, 24
    DD1_KPAD_SITE 0x80084F00, 25
    DD1_KPAD_SITE 0x80084F3C, 26
    DD1_KPAD_SITE 0x80084F60, 27
    DD1_KPAD_SITE 0x80085C68, 28
    DD1_KPAD_SITE 0x80085C8C, 29
    DD1_KPAD_SITE 0x80086794, 30
    DD1_KPAD_SITE 0x800867B4, 31
    DD1_KPAD_SITE 0x80086870, 32
    DD1_KPAD_SITE 0x80086894, 33
    DD1_KPAD_SITE 0x80086B94, 34
    DD1_KPAD_SITE 0x8008711C, 35
    DD1_KPAD_SITE 0x8008A5D8, 36
    DD1_KPAD_SITE 0x8008A614, 37
    DD1_KPAD_SITE 0x8008A638, 38
    DD1_KPAD_SITE 0x8008A64C, 39
    DD1_KPAD_SITE 0x8008A65C, 40
    DD1_KPAD_SITE 0x8008A678, 41
    DD1_KPAD_SITE 0x8008B17C, 42
    DD1_KPAD_SITE 0x8008B7DC, 43
    DD1_KPAD_SITE 0x8008BB14, 44
    DD1_KPAD_SITE 0x8008BB34, 45
    DD1_KPAD_SITE 0x8008C058, 46
    DD1_KPAD_SITE 0x8008C1CC, 47
    DD1_KPAD_SITE 0x8008C5CC, 48
    DD1_KPAD_SITE 0x8008D5D8, 49
    DD1_KPAD_SITE 0x8008F1B4, 50
    DD1_KPAD_SITE 0x8008F228, 51
    DD1_KPAD_SITE 0x80091E20, 52
    DD1_KPAD_SITE 0x80091E44, 53
    DD1_KPAD_SITE 0x800923AC, 54
    DD1_KPAD_SITE 0x80092414, 55
    DD1_KPAD_SITE 0x800925B8, 56
    DD1_KPAD_SITE 0x80094CBC, 57
    DD1_KPAD_SITE 0x80094D3C, 58
    DD1_KPAD_SITE 0x80094D4C, 59
    DD1_KPAD_SITE 0x80094D9C, 60
    DD1_KPAD_SITE 0x80094E1C, 61
    DD1_KPAD_SITE 0x80094E2C, 62
    DD1_KPAD_SITE 0x80094E60, 63
    DD1_KPAD_SITE 0x80096128, 64
    DD1_KPAD_SITE 0x80096194, 65
    DD1_KPAD_SITE 0x800961F8, 66
    DD1_KPAD_SITE 0x8009621C, 67
    DD1_KPAD_SITE 0x800962C4, 68
    DD1_KPAD_SITE 0x800962F8, 69
    DD1_KPAD_SITE 0x800969DC, 70
    DD1_KPAD_SITE 0x800989AC, 71
    DD1_KPAD_SITE 0x800989B8, 72
    DD1_KPAD_SITE 0x80098AAC, 73
    DD1_KPAD_SITE 0x80098C28, 74
    DD1_KPAD_SITE 0x80098C40, 75
    DD1_KPAD_SITE 0x8009A3B0, 76
    DD1_KPAD_SITE 0x8009ABA4, 77
    DD1_KPAD_SITE 0x8009ABB4, 78
    DD1_KPAD_SITE 0x8009ABC4, 79
    DD1_KPAD_SITE 0x8009ACA0, 80
    DD1_KPAD_SITE 0x8009ACB0, 81
    DD1_KPAD_SITE 0x8009ACF4, 82
    DD1_KPAD_SITE 0x8009AE98, 83
    DD1_KPAD_SITE 0x8009AFAC, 84
    DD1_KPAD_SITE 0x8009AFB8, 85
    DD1_KPAD_SITE 0x8009AFDC, 86
    DD1_KPAD_SITE 0x8009B008, 87
    DD1_KPAD_SITE 0x8009B018, 88
    DD1_KPAD_SITE 0x8009B02C, 89
    DD1_KPAD_SITE 0x8009B068, 90
    DD1_KPAD_SITE 0x8009B0C0, 91
    DD1_KPAD_SITE 0x8009B0F8, 92
    DD1_KPAD_SITE 0x8009B1A8, 93
    DD1_KPAD_SITE 0x8009B1B0, 94
    DD1_KPAD_SITE 0x8009B1C0, 95
    DD1_KPAD_SITE 0x8009B228, 96
    DD1_KPAD_SITE 0x8009B254, 97
    DD1_KPAD_SITE 0x8009B284, 98
    DD1_KPAD_SITE 0x8009B2CC, 99
    DD1_KPAD_SITE 0x8009B2DC, 100
    DD1_KPAD_SITE 0x8009B388, 101
    DD1_KPAD_SITE 0x8009B3B0, 102
    DD1_KPAD_SITE 0x8009B3F0, 103
    DD1_KPAD_SITE 0x8009B40C, 104
    DD1_KPAD_SITE 0x8009B438, 105
    DD1_KPAD_SITE 0x8009B46C, 106
    DD1_KPAD_SITE 0x8009BA28, 107
    DD1_KPAD_SITE 0x8009BD70, 108
    DD1_KPAD_SITE 0x8009BDC4, 109
    DD1_KPAD_SITE 0x8009BDCC, 110
    DD1_KPAD_SITE 0x8009BE20, 111
    DD1_KPAD_SITE 0x8009BE84, 112
    DD1_KPAD_SITE 0x8009BE94, 113
    DD1_KPAD_SITE 0x8009BEE4, 114
    DD1_KPAD_SITE 0x8009C73C, 115
    DD1_KPAD_SITE 0x8009C8C4, 116
    DD1_KPAD_SITE 0x8009CE40, 117
    DD1_KPAD_SITE 0x8009CF30, 118
    DD1_KPAD_SITE 0x8009CFD4, 119
    DD1_KPAD_SITE 0x8009E1A4, 120
    DD1_KPAD_SITE 0x8009E228, 121
    DD1_KPAD_SITE 0x8009E25C, 122
    DD1_KPAD_SITE 0x8009E27C, 123
    DD1_KPAD_SITE 0x8009E2CC, 124
    DD1_KPAD_SITE 0x8009E2DC, 125
    DD1_KPAD_SITE 0x8009E498, 126
    DD1_KPAD_SITE 0x8009E544, 127
    DD1_KPAD_SITE 0x8009E588, 128
    DD1_KPAD_SITE 0x8009E5BC, 129
    DD1_KPAD_SITE 0x8009E5DC, 130
    DD1_KPAD_SITE 0x8009EC74, 131
    DD1_KPAD_SITE 0x8009ECB0, 132
    DD1_KPAD_SITE 0x8009ED60, 133
    DD1_KPAD_SITE 0x8009ED78, 134
    DD1_KPAD_SITE 0x8009F654, 135
    DD1_KPAD_SITE 0x800B2E58, 136
    DD1_KPAD_SITE 0x800B2EBC, 137
    DD1_KPAD_SITE 0x800B2EEC, 138
    DD1_KPAD_SITE 0x800B2F8C, 139
    DD1_KPAD_SITE 0x800B2F9C, 140
    DD1_KPAD_SITE 0x800B2FC0, 141
    DD1_KPAD_SITE 0x800B2FD0, 142
    DD1_KPAD_SITE 0x800B30B8, 143
    DD1_KPAD_SITE 0x800B30E0, 144
    DD1_KPAD_SITE 0x800B3130, 145
    DD1_KPAD_SITE 0x800B3180, 146
    DD1_KPAD_SITE 0x800B5D98, 147
    DD1_KPAD_SITE 0x800B5E88, 148
    DD1_KPAD_SITE 0x800B5EE0, 149
    DD1_KPAD_SITE 0x800B5FA4, 150
    DD1_KPAD_SITE 0x800B609C, 151
    DD1_KPAD_SITE 0x800C2BC0, 152
    DD1_KPAD_SITE 0x800C2C2C, 153
    DD1_KPAD_SITE 0x800C2C8C, 154
    DD1_KPAD_SITE 0x800C2CEC, 155
    DD1_KPAD_SITE 0x800C2D5C, 156
    DD1_KPAD_SITE 0x800C3480, 157
    DD1_KPAD_SITE 0x800CB60C, 158
    DD1_KPAD_SITE 0x800CB6BC, 159
    DD1_KPAD_SITE 0x800CB71C, 160
    DD1_KPAD_SITE 0x800CB7C0, 161
    DD1_KPAD_SITE 0x800CB7E8, 162
    DD1_KPAD_SITE 0x800EA3D0, 163
    DD1_KPAD_SITE 0x800EB9AC, 164
    DD1_KPAD_SITE 0x800EBA3C, 165
    DD1_KPAD_SITE 0x800F87C8, 166
    DD1_KPAD_SITE 0x800F87EC, 167
    DD1_KPAD_SITE 0x801053D4, 168
    DD1_KPAD_SITE 0x801053F8, 169
    DD1_KPAD_SITE 0x801058A0, 170
    DD1_KPAD_SITE 0x80105A74, 171
    DD1_KPAD_SITE 0x80105AB0, 172
    DD1_KPAD_SITE 0x80105C68, 173
    DD1_KPAD_SITE 0x80105F88, 174
    DD1_KPAD_SITE 0x801061E0, 175
    DD1_KPAD_SITE 0x8011F6A8, 176
    DD1_KPAD_SITE 0x8011FE54, 177
    DD1_KPAD_SITE 0x80122D94, 178
    DD1_KPAD_SITE 0x80124044, 179
    DD1_KPAD_SITE 0x80125530, 180
    DD1_KPAD_SITE 0x80125DF0, 181
    DD1_KPAD_SITE 0x80125E14, 182
    DD1_KPAD_SITE 0x80125EE4, 183
    DD1_KPAD_SITE 0x80125F08, 184
    DD1_KPAD_SITE 0x80126358, 185
    DD1_KPAD_SITE 0x80126F30, 186
    DD1_KPAD_SITE 0x80127014, 187
    DD1_KPAD_SITE 0x80127910, 188
    DD1_KPAD_SITE 0x80127934, 189
    DD1_KPAD_SITE 0x80129394, 190
    DD1_KPAD_SITE 0x801299A4, 191
    DD1_KPAD_SITE 0x801299C0, 192
    DD1_KPAD_SITE 0x8012A28C, 193
    DD1_KPAD_SITE 0x8012A2A8, 194
    DD1_KPAD_SITE 0x8012A340, 195
    DD1_KPAD_SITE 0x8012A594, 196
    DD1_KPAD_SITE 0x8012A638, 197
    DD1_KPAD_SITE 0x8012A6B0, 198
    DD1_KPAD_SITE 0x8012A728, 199
    DD1_KPAD_SITE 0x8012A8C4, 200
    DD1_KPAD_SITE 0x8012BEF8, 201
    DD1_KPAD_SITE 0x8012BF14, 202
    DD1_KPAD_SITE 0x8012EBB4, 203
    DD1_KPAD_SITE 0x8012FBB0, 204
    DD1_KPAD_SITE 0x801306E4, 205
    DD1_KPAD_SITE 0x8013B388, 206
    DD1_KPAD_SITE 0x80147D68, 207
    DD1_KPAD_SITE 0x80148314, 208
    DD1_KPAD_SITE 0x801483BC, 209
    DD1_KPAD_SITE 0x801484D0, 210
    DD1_KPAD_SITE 0x80148510, 211
    DD1_KPAD_SITE 0x8014856C, 212
    DD1_KPAD_SITE 0x8016C3BC, 213
    DD1_KPAD_SITE 0x8016C3E4, 214
    DD1_KPAD_SITE 0x8016C40C, 215
    DD1_KPAD_SITE 0x8016C434, 216
    DD1_KPAD_SITE 0x8016C45C, 217
    DD1_KPAD_SITE 0x8016C484, 218
    DD1_KPAD_SITE 0x8016C4B4, 219
    DD1_KPAD_SITE 0x8016C4D8, 220
    DD1_KPAD_SITE 0x80178938, 221
    DD1_KPAD_SITE 0x80178B74, 222
    DD1_KPAD_SITE 0x80178BE8, 223
    DD1_KPAD_SITE 0x80178CCC, 224
    DD1_KPAD_SITE 0x8017C7DC, 225
    DD1_KPAD_SITE 0x8017C880, 226
    DD1_KPAD_SITE 0x8017CA08, 227
    DD1_KPAD_SITE 0x8017EAE8, 228
    DD1_KPAD_SITE 0x8017FF4C, 229
    DD1_KPAD_SITE 0x8017FF6C, 230
    DD1_KPAD_SITE 0x8017FF90, 231
    DD1_KPAD_SITE 0x801800A4, 232
    DD1_KPAD_SITE 0x80180294, 233
    DD1_KPAD_SITE 0x8018032C, 234
    DD1_KPAD_SITE 0x80180488, 235
    DD1_KPAD_SITE 0x801804AC, 236
    DD1_KPAD_SITE 0x801804E0, 237
    DD1_KPAD_SITE 0x80180504, 238
    DD1_KPAD_SITE 0x80180560, 239
    DD1_KPAD_SITE 0x80180584, 240
    DD1_KPAD_SITE 0x80180680, 241
    DD1_KPAD_SITE 0x801806E4, 242
    DD1_KPAD_SITE 0x80180738, 243
    DD1_KPAD_SITE 0x80180790, 244
    DD1_KPAD_SITE 0x801807B4, 245
    DD1_KPAD_SITE 0x80183B30, 246
    DD1_KPAD_SITE 0x80188520, 247
    DD1_KPAD_SITE 0x8019921C, 248
    DD1_KPAD_SITE 0x80199304, 249
    DD1_KPAD_SITE 0x80199328, 250
    DD1_KPAD_SITE 0x8019C1FC, 251
    DD1_KPAD_SITE 0x8019CFE4, 252
    DD1_KPAD_SITE 0x8019DA40, 253
    DD1_KPAD_SITE 0x8019DBEC, 254
    DD1_KPAD_SITE 0x8019E704, 255
    DD1_KPAD_SITE 0x8019F064, 256
    DD1_KPAD_SITE 0x8019F264, 257
    DD1_KPAD_SITE 0x8019F2D4, 258
    DD1_KPAD_SITE 0x8019F35C, 259
    DD1_KPAD_SITE 0x8019F4A8, 260
    DD1_KPAD_SITE 0x8019F514, 261
    DD1_KPAD_SITE 0x8019F624, 262
    DD1_KPAD_SITE 0x8019F878, 263
    DD1_KPAD_SITE 0x801AB134, 264
    DD1_KPAD_SITE 0x801AB15C, 265
    DD1_KPAD_SITE 0x801AE52C, 266
    DD1_KPAD_SITE 0x801AE6B8, 267
    DD1_KPAD_SITE 0x801AE6EC, 268
    DD1_KPAD_SITE 0x801AEF20, 269
    DD1_KPAD_SITE 0x801AF038, 270
    DD1_KPAD_SITE 0x801AF504, 271
    DD1_KPAD_SITE 0x801AF598, 272
    DD1_KPAD_SITE 0x801AFE80, 273
    DD1_KPAD_SITE 0x801AFEA8, 274
    DD1_KPAD_SITE 0x801AFF04, 275
    DD1_KPAD_SITE 0x801B0114, 276
    DD1_KPAD_SITE 0x801B0140, 277
    DD1_KPAD_SITE 0x801B12EC, 278
    DD1_KPAD_SITE 0x801B1EA0, 279
    DD1_KPAD_SITE 0x801B20D0, 280
    DD1_KPAD_SITE 0x801B2508, 281
    DD1_KPAD_SITE 0x801B5480, 282
    DD1_KPAD_SITE 0x801B57CC, 283
    DD1_KPAD_SITE 0x801B5830, 284
    DD1_KPAD_SITE 0x801B5ABC, 285
    DD1_KPAD_SITE 0x801B7018, 286
    DD1_KPAD_SITE 0x801B9D88, 287
    DD1_KPAD_SITE 0x801BA2B8, 288
    DD1_KPAD_SITE 0x801BA340, 289
    DD1_KPAD_SITE 0x801BA674, 290
    DD1_KPAD_SITE 0x801BA8EC, 291
    DD1_KPAD_SITE 0x801BE318, 292
    DD1_KPAD_SITE 0x801C0628, 293
    DD1_KPAD_SITE 0x801C06F0, 294
    DD1_KPAD_SITE 0x801C0868, 295
    DD1_KPAD_SITE 0x801C0E94, 296
    DD1_KPAD_SITE 0x801C0F8C, 297

.endif  # dd1_skip_kpad
