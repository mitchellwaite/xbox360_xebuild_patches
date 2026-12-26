# 17559 kernel: move the RTC epoch from 2001-11-15 to 2019-11-12
#
# The RTC then covers 2019-11-12 00:00:00 to 2054-09-14 19:53:47 UTC.
# The clock must be set again after installing this.

.include "macros.S"

# New epoch, in days since 1601-01-01
.set EPOCH_DAYS, 152986

# Epoch in ms >> 8, and its negative in 100ns units
.set EPOCH,      EPOCH_DAYS * 337500
.set NEG_EPOCH,  -(EPOCH_DAYS * 864000000000)

# HalQueryRealTimeClock
KMAKEPATCH 0x80069618
0:
    lis     %r8, (EPOCH >> 16) & 0xFFFF
    lbz     %r9, 0x54(%r1)
    li      %r7, EPOCH >> 32
9:
KMAKEPATCH 0x8006962C
0:
    ori     %r8, %r8, EPOCH & 0xFFFF
9:

# HalSetRealTimeClock
KMAKEPATCH 0x80069994
0:
    lis     %r10, (NEG_EPOCH >> 16) & 0xFFFF
    lis     %r9, (NEG_EPOCH >> 48) & 0xFFFF
    ld      %r11, 0(%r30)
    ori     %r10, %r10, NEG_EPOCH & 0xFFFF
    ori     %r9, %r9, (NEG_EPOCH >> 32) & 0xFFFF
9:

# HalSetRealTimeClockAlarm
KMAKEPATCH 0x80069AE0
0:
    lis     %r9, (NEG_EPOCH >> 16) & 0xFFFF
    ld      %r11, 0(%r28)
    lis     %r8, (NEG_EPOCH >> 48) & 0xFFFF
    ori     %r9, %r9, NEG_EPOCH & 0xFFFF
    ori     %r8, %r8, (NEG_EPOCH >> 32) & 0xFFFF
9:

    .long 0xFFFFFFFF
