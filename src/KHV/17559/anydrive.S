.include "macros.S"

# Any DVD drive with the console's DVD key works, old or new (17559).
#
# The HV works from the KV's ODD features (KV+0x1C), copied to HV page +0x604 by sub_2E220.
#   0x200        drive pairing uses the new NV page (type 0x28) instead of the old one (0x3B).
#                Old drives can't answer 0x28; the drive a console shipped with may refuse 0x3B.
#   0x20/0x100   boot firmware challenge (fcrt). A failure clears HV status 0x800 (drive
#                authenticated), which every disc auth call needs.
#   0x40/0x80    runtime firmware challenges (XAM sends type 1 = 0x40).
#
# Instead of clearing the features for every drive, this tries the drive with the KV's page
# format first and switches format only when pairing fails:
#   - KV format fails with 0x200 set: treat it as an old drive. Clear 0x200 and all firmware
#     challenge bits (0x3E0), which is what the old fcrt patch did for every drive.
#   - KV format fails with 0x200 clear: set 0x200 and try the new page.
# SataCdRomDriveAuthentication retries pairing once, so the second format is tried right away.
# A drive that pairs with the KV format gets stock behaviour.
#
# The HV recomputes +0x604 from the KV on some status updates (sub_2E4C0). Then the next pairing
# just fails once more and switches again, so nothing depends on the switch being kept.
#
# fcrt.bin is never loaded, so images work with or without it. The boot firmware challenge then
# fails before anything is sent to the drive, and the op 4 NOP keeps the drive authenticated.

# ============================================================================
# HvpDvdAuthVerifyNVPage: every exit passes 0x26A08 with the result in r3
# ============================================================================
MAKEPATCH 0x00026A08
0:
    MAKEBRANCH 0x0002FF00
9:

# Code cave (zero padding before 0x30000)
MAKEPATCH 0x0002FF00
0:
    cmpwi   cr6, %r3, 0
    beq     cr6, 2f                 # paired: keep the current format
    addis   %r11, %r2, 1
    ld      %r11, 0x62D0(%r11)      # HV page
    lhz     %r10, 0x604(%r11)       # ODD features in use
    andi.   %r9, %r10, 0x200
    beq     1f
    andi.   %r10, %r10, 0xFC1F      # new page failed: old drive, drop 0x200 and 0x20-0x100
    b       3f
1:
    ori     %r10, %r10, 0x200       # old page failed: try the new one
3:
    sth     %r10, 0x604(%r11)
2:
    addi    %r1, %r1, 0x210         # replaced instruction
    MAKEBRANCH 0x00026A0C           # ba __Rest_R12_lr_29_thru_31
9:

# ============================================================================
# HvxDvdAuthFwcr op 4 (sub_261F8): don't clear HV status 0x800 when the boot challenge fails.
# Covers a drive that pairs with the KV format but isn't the model fcrt.bin was made for.
# ============================================================================
MAKEPATCH 0x0002625C
0:
    nop                             # was bla sub_3830 (or 0, andc 0x800)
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
# SataCdRomDriveAuthentication: retry pairing once after a failure.
# Rewritten in place; the two SataCdRomSetBootPerfStat calls (timestamps only) make room.
# ============================================================================
KMAKEPATCH 0x8009BA9C
0:
    li      %r3, 1
    KMAKEBRANCHL 0x80096CB0         # EmaExecute(1)
    KMAKEBRANCHL 0x80099AF0         # SataCdRomDVDAP20AuthenticateDrive
    cmpwi   %r3, 0
    KMAKEBGE 0x8009BAB4
    KMAKEBRANCHL 0x80099AF0         # second try, other page format
    mr.     %r5, %r3
    KMAKEBRANCHLT 0x8009BAC8
    li      %r3, 2
    KMAKEBRANCHL 0x80096CB0         # EmaExecute(2)
    mr      %r5, %r3
    nop                             # was SataCdRomSetBootPerfStat(4)
9:
