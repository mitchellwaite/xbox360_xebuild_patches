.include "macros.S"

# Brent's version of the nofcrt patch that doesn't fuck the drive if an fcrt is required

MAKEPATCH 0x0002E2E0
0:
    MAKEBRANCH 0x0002E888
9:

MAKEPATCH 0x0002E888
0:
    andi.   %r31, %r31, 0xFEDF
    sth     %r31, 0x604(%r11)
    MAKEBRANCH 0x0002E2E4
9:

# AddonNoFcrtPhase1Patch
KMAKEPATCH 0x800611a0
0:
    nop
9:
