# Builds the 17559 kernel patch set for shadowbooting on a machine that has 17559 in patch slot 2

.set shadowboot, 1
.set patch_slot2, 1

.include "khv_17559.S"
