# Builds the 17559 kernel patch set with the appropriate options for shadowbooting on a machine with good fuses

.set shadowboot, 1
.set sysroot_hdd, 1
.set settings_hdd, 1

.include "khv_17559.S"
