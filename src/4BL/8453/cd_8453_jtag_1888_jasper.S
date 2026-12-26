# Builds 8453 CD patch set for JTAG machines. Skip the patch slots after loading CE 1888 from flash

.set skip_patch_slots, 1
.set jtag_5bl_offset, 0x00016C40

.include "cd_8453_jtag_base.S"
