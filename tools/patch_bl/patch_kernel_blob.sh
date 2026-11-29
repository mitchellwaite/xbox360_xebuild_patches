#!/bin/bash

./xenon-bltool decompress se_17489.bin se_17489_dec.bin
python3 patch_bl.py --noheaderupdate --verbose se_17489_dec.bin ../../src/KHV/17489_XDKBuild/khv_vfuses_flash_dd1.bin se_17489_patched.bin
./xenon-bltool compress se_17489_patched.bin s5.bin
