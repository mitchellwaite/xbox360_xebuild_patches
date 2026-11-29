# Builds the 17559 kernel patch set for a DD1 Waternoose (vfuses=1, as glitch2m, plus inc/dd1_patch.S)

.set vfuses, 1
.set dd1, 1

.include "khv_17559.S"
