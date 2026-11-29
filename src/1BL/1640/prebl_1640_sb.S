# Builds the patch for the 1640 NAND boot blob (dd1build's pre_bl.bin) that
# lets it load a DD2 SB as well as the DD1 S2, so a stock DD2 1838 chain
# (SB, SC, SD, SE) can boot on a DD1. Apply it with
#   tools/patch_bl/patch_bl.py pre_bl.bin src/1BL/1640/prebl_1640_sb.bin <out>
# which also writes the blob's new length at +0xC.

.include "prebl_1640.S"
