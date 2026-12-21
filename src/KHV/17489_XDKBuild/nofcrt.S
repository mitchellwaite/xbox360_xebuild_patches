.include "macros.S"

# Any DVD drive with the console's DVD key works, old or new (17489 devkit kernel).
# Port of src\KHV\17559\nofcrt.S; see that file for how it works.
# Built once here and used by both the XDKBuild and RGLoader patch sets.
#
# Pairing: the HV picks the NV page format from ODD features bit 0x200 (KV+0x1C, copied to
# HV page +0x604): the new page (0x28) if set, the old page (0x3B) if not. When pairing fails,
# the HV flips 0x200 and the kernel tries once more, so the other format gets used.
#
# fcrt: fcrt.bin is never loaded and the boot firmware challenge never runs, so images work
# with or without fcrt.bin.

# ============================================================================
# HvpDvdAuthVerifyNVPage: every exit passes 0x269F0 with the result in r3.
# On failure, flip the NV page format for the next pairing.
# ============================================================================
MAKEPATCH 0x000269F0
0:
    MAKEBRANCH 0x0002FF00
9:

MAKEPATCH 0x0002FF00
0:
    cmpwi   cr6, %r3, 0
    beq     cr6, done               # paired: keep the current format
    addis   %r11, %r2, 1
    ld      %r11, 0x61F0(%r11)      # HV page
    lhz     %r10, 0x604(%r11)       # ODD features in use
    xori    %r10, %r10, 0x200       # other NV page format next time
    sth     %r10, 0x604(%r11)
done:
    addi    %r1, %r1, 0x210         # replaced instruction
    MAKEBRANCH 0x000269F4
9:

# ============================================================================
# Phase1Initialization: don't load fcrt.bin (was bl XeKeysFcrtLoad).
# Without the file, the HV would get leftover bytes from XeKeysDataBuffer as fcrt data.
# ============================================================================
KMAKEPATCH 0x800816E0
0:
    nop
9:

# ============================================================================
# SataCdRomInitializeContinue: skip the boot firmware challenge
# (was bl SataCdRomHvFirmwareAuthentication). Without fcrt.bin it always fails, and a failure
# clears HV status 0x800 (drive authenticated), which every disc auth call needs.
# ============================================================================
KMAKEPATCH 0x800C95A0
0:
    nop
9:

# ============================================================================
# SataCdRomDriveAuthentication: retry pairing once after a failure.
# Rewritten in place; the two SataCdRomSetBootPerfStat calls (timestamps only) make room.
# ============================================================================
KMAKEPATCH 0x800C7F0C
.set EmaExecute, 0x800C2B28
.set SataCdRomDVDAP20AuthenticateDrive, 0x800C5978
0:
    li      %r3, 1
    KMAKEBRANCHL EmaExecute
    KMAKEBRANCHL SataCdRomDVDAP20AuthenticateDrive
    cmpwi   %r3, 0
    bge     auth_result
    KMAKEBRANCHL SataCdRomDVDAP20AuthenticateDrive

auth_result:
    mr.     %r5, %r3
    blt     auth_failed
    li      %r3, 2
    KMAKEBRANCHL EmaExecute
    mr      %r5, %r3

auth_failed:
    nop                             # was SataCdRomSetBootPerfStat(4)
9:
