# Builds 9452 SD patch set with vfuse support

.set vfuses, 1
.set xell_offset_hi, 0xC807
.set xell_offset_lo, 0x3000

.include "cd_9452.S"
