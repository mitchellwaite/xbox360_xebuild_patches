.include "macros.S"

# Any DVD drive with the console's DVD key works, old or new (17559).
#
# Pairing: the HV pairs the drive using an NV page whose format comes from ODD features bit
# 0x200 (KV+0x1C, copied to HV page +0x604 by sub_2E220): the new page (0x28) if set, the old
# page (0x3B) if not. Old drives can't answer 0x28, and the drive a console shipped with may
# refuse 0x3B. When pairing fails, the HV flips 0x200 and the kernel tries once more, so the
# other format gets used. A drive that pairs with the KV's format gets stock behaviour.
# The HV recomputes +0x604 from the KV on some status updates (sub_2E4C0); the next pairing
# then fails once and flips again, so nothing depends on the flip being kept.
#
# fcrt: fcrt.bin is never loaded and the boot firmware challenge never runs, so images work
# with or without fcrt.bin.
#
# This patch replaces the old nofcrt patch that clears the ODD features flags, which
# breaks drives that use the "new" page format 

# ============================================================================
# HvpDvdAuthVerifyNVPage: every exit passes 0x26A08 with the result in r3.
# On failure, flip the NV page format for the next pairing.
# ============================================================================
MAKEPATCH 0x00026A08
0:
    MAKEBRANCH 0x0002FF00
9:

MAKEPATCH 0x0002FF00
0:
    cmpwi   cr6, %r3, 0
    beq     cr6, done               # paired: keep the current format
    addis   %r11, %r2, 1
    ld      %r11, 0x62D0(%r11)      # HV page
    lhz     %r10, 0x604(%r11)       # ODD features in use
    xori    %r10, %r10, 0x200       # other NV page format next time
    sth     %r10, 0x604(%r11)
done:
    addi    %r1, %r1, 0x210         # replaced instruction
    MAKEBRANCH 0x00026A0C
9:

# ============================================================================
# Phase1Initialization: don't load fcrt.bin (was bl XeKeysFcrtLoad).
# XeKeysReadFile calls XeKeysFcrtDataProcessor even when the file is missing, and the processor
# ignores the error, so the HV would get secdata.bin's leftover bytes from XeKeysDataBuffer.
# With the base set's RSA bypass (0x264F0) the HV trusts that header: its decrypt can run past
# the buffer (likely HV crash), or the hash check fails and it sets status 0x8 (mfg mode).
# The same happens with an fcrt.bin from another console.
# ============================================================================
KMAKEPATCH 0x800611A0
0:
    nop
9:

# ============================================================================
# SataCdRomInitializeContinue: skip the boot firmware challenge
# (was bl SataCdRomHvFirmwareAuthentication). Without fcrt.bin it always fails, and a failure
# clears HV status 0x800 (drive authenticated), which every disc auth call needs.
# ============================================================================
KMAKEPATCH 0x8009CBFC
0:
    nop
9:

# ============================================================================
# SataCdRomDriveAuthentication: retry pairing once after a failure.
# Rewritten in place; the two SataCdRomSetBootPerfStat calls (timestamps only) make room.
# ============================================================================
KMAKEPATCH 0x8009BA9C
.set EmaExecute, 0x80096CB0
.set SataCdRomDVDAP20AuthenticateDrive, 0x80099AF0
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
