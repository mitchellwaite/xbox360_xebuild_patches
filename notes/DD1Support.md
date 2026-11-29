# 17489 on a DD1 Waternoose

Notes from getting the 17489 devkit kernel and hypervisor (HV 21256.18) running on a DD1 CPU (PVR `0x00710100`). The patches are in `src/KHV/17489_XDKBuild/inc/dd1_patch.S`. The comments in that file say what each change does and why. This page covers the background: how the work went, what was ruled out, and what's still open.

## Status

The 17489 SE boots to the dashboard on a DD1 XeDK. With a real devkit hard drive attached, some of the SDK samples run, so it's stable enough for basic tests.

| Thing | State |
| - | - |
| Boot to dashboard, `khv_vfuses_flash_dd1` | Works on hardware |
| SDK samples from a devkit HDD | Some run (not a full test) |
| Kernel debugger over serial | Not tried with a host attached |
| `dd1_skip_kpad` | Assembles, not tested |
| `dd1_soc_like_1838` | Assembles, not tested (not needed to boot) |
| Other 17489 XDKBuild variants (`sb`, `jtag`, `jtag_flash`) with `dd1` | Not built or tested |

To build it, use `src\KHV\17489_XDKBuild\khv_vfuses_flash_dd1.S`, which sets `vfuses` and `dd1`. Without `dd1`, the XDKBuild output is unchanged.

## Boot chain

The DD1 needs its own bootloaders, so only the SE comes from 17489:

| Stage | What was used |
| - | - |
| Reset vector | The 1640 NAND boot blob at flash `0x80`, entered through the PicoTitan's NAND-boot config ring |
| 2BL | 1838 DD1 S2 (magic `0x5332`, flags `0x0800`), with dd1build's `patches/s2_1838.S` |
| 3BL | 1838 DD1 S3 (magic `0x5333`) |
| 4BL | SD 12611, patched |
| 5BL | 17489 SE, patched offline with this repo's patch list |

The image is built with dd1build's `1838prebl` layout: the blob at 0x80, then SMC, KV, the S2–S5 chain, virtual fuses in patch slot 2, and XeLL after the slots. The SE is patched offline:

```
tools/patch_bl/patch_kernel_blob.sh
  xenon-bltool decompress se_17489.bin se_17489_dec.bin
  patch_bl.py --noheaderupdate se_17489_dec.bin khv_vfuses_flash_dd1.bin se_17489_patched.bin
  xenon-bltool compress se_17489_patched.bin s5.bin
```

The first S5 tried had the HV header's size field (+0xC) changed from `0x40000` to `0x280000`. That was put back, but it wasn't the cause of any of the hangs below.

## What it took

Each fix only uncovered the next problem. POST codes are listed [below](#post-codes).

| # | Symptom | Cause | Fix |
| - | - | - | - |
| 1 | — (static work before hardware) | DD1-only code in the 1838 DD1 HV and kernel that 17489 lacks, plus PVR handling | `dd1_patch.S` sections 1–3 and 5–8, and the kernel padding in section 4 |
| 2 | Kernel hangs at POST `0x63` (INIT_KERNEL_DEBUGGER) | The section 4 trampolines tripped the debug kernel's lwarx/stwcx check, which ends in `DbgBreakPoint`. With serial KD on and no host attached, that breakpoint is reported to the debugger forever | Rework the trampolines so the check passes (section 4, [below](#the-lwarxstwcx-check)) |
| 3 | HV panic (POST `0xFF`) after `0x69` (INIT_KEY_VAULT) | `HvxKeysInitialize` calls `sub_6DB8` ("BigAnnoyingKeyFunction"), which re-reads the 2BL from flash and only accepts CB/SB-style magics. It rejects "S2", and then "S3" as the second stage | Section 9 stubs it (fallback branch patches are in the comment) |
| 4 | E79 | No flash filesystem in the image | Added the filesystem. It then booted to the dashboard |

Fixing the flash header in dd1build didn't change problem 3. The KV read in `HvxKeysInitialize` (`sub_3728`) only uses header +0x6C (KeyVaultAddr).

There's one more kernel fix with no symptom behind it. On the 512MB path, `MiInitializePfnDatabase` hard-codes the end of the title PFN region as page `0x1FFFF` at `0x800AE894`, instead of using `MmHighestPhysicalPage`. That gives the 256KB HTAB the DD1 HV keeps at the top of RAM to the title allocator. Section 2b changes it to `0x1FFBF`. It went in after a run that died with `0xFF` after `0x64`. That run had the POST-masking trace build on, though ([below](#dd1_kdtrace)), and the `0xFF` was most likely problem 3. So hardware never showed a failure from this one. It's kept because the analysis says those pages must stay reserved.

## Patch reference

All in `dd1_patch.S`. HV addresses are HV offsets; kernel addresses are VAs.

| Section | Where | What |
| - | - | - |
| 1 | HV `0x1188` → cave `0xF000` | TLB miss: pick the way from `1 << (DEC & 3)` instead of `mfspr 0x3B2`, as the DD1 HV does |
| 2 | HV `0x1940` → cave `0xF040` | Reset path: SDR1 = top of RAM − 256KB, thread 0 zeroes it, clear LPCR bit 53. A hardware page table that's always empty, as in DD1 HV `0x1DA8` |
| 2b | Kernel `0x800AEB6C`, `0x801D0860` | `MmHighestPhysicalPage` `0x1FFFF` → `0x1FFBF`, as in the DD1 kernel |
| 2b | Kernel `0x800AE894` | Title PFN region end `0x1FFFF` → `0x1FFBF` (see above) |
| 3 | HV `0x8E18` → cave `0xF100` | Power-mode change: clear HID1 bit 25 and do a dummy load before the PRV write, as in DD1 HV `0x580C` |
| 5 | HV `0x90E4` → cave `0xF180` | VID choice: put back the 1838 formula (full = base − offset, slow = base) |
| 6 | — | HvxBlowFuses: the base `khv_17489.S` already returns 1 at `0xA1C8`, for everyone |
| 7 | Kernel `0x801B210C` | Console type: PVR `0x710100` asserts there. Branch to the `0x7102/0x7103` path (`0x801B24DC`), which gives ZEPHYR |
| 8 | HV, ten stores | Optional (`dd1_soc_like_1838`): nop the SoC writes 17489 added after 1838 |
| 9 | HV `0x6DB8` | Stub `sub_6DB8` to `li r11,0; stw r11,0x74(0); blr` |
| 4 | Kernel, 298 sites, cave `0x801C2000`–`0x801C3ABF` | DD1 gap after `mtmsrd` (three `mr r8,r8`) |

Caves: HV `0xF000`–`0xF1BF`, kernel `0x801C2000`–`0x801C3ABF`. Kernel `.text` ends at `0x801C1770` and `.data` starts at `0x801D0000`. In the gap, `kdnetJTAG_17489.S` uses `0x801C17C0`–`0x801C1807` and `sysroot_hdd.S` uses `0x801C1850`–`0x801C187F`. RGLoader's loader sits at `0x801C1774`–`0x801C17B0`.

### The lwarx/stwcx check

After KD init, the debug kernel scans its own code sections (`XexScanKernelImage` → `XexpScanImageCodeSection`, `0x8009FA90`):

- A `lwarx`/`ldarx` must come right after `mtmsree r13`, or after the DD1 pattern `mtmsree r13; mr r8,r8|nop; mr r8,r8|nop; mr r8,r8`.
- A `stwcx.`/`stdcx.` must be followed by an `mtmsree`.

If anything fails, it prints a warning per site and calls `DbgBreakPoint` (`0x8009FDE8`). Stock 17489 is clean apart from its four built-in exceptions: `0x8009BBF0`, `0x8009BBF4`, `0x8009E560` and `0x8009E568`. The first trampolines replaced the `mtmsrd` with a `b`, which tripped the check at 238 sites.

Section 4 now uses three kinds of trampoline, so `.text` has nothing for the check to flag:

| Kind | Sites | In `.text` | Cave |
| - | - | - | - |
| A: `mtmsrd` then `lwarx`/`ldarx` | 222 | `S` → `b cave`, `S+4` → `b cave+4` | `mtmsrd; mr r8,r8 ×3; lwarx; b S+8` |
| B: `stwcx.` then `mtmsrd` | 16 | `mtmsrd` stays, `S+4` → `b cave` | `mr r8,r8 ×3; <word from S+4>; b S+8` |
| C: everything else | 60 | `S` → `b cave` | `mtmsrd; mr r8,r8 ×3; b S+4` |

Kind A runs exactly the DD1 sequence. Code that branches straight to the old `lwarx` lands on `b cave+4`. One kind B follower is a relative `b` (`0x8008A650`), and it's re-encoded for the cave so it still goes to `0x8008A610`.

### Regenerating `dd1_patch.S`

`dd1_patch.S` is generated, so don't edit it by hand. The scripts are in [`dd1_tools/`](dd1_tools/):

| File | What |
| - | - |
| `find_kpad_sites.py` | Lists the kernel `mtmsrd` sites that need the gap: every 64-bit `mtmsrd` in `.xedata`/`.text` that isn't followed by a `bc` and isn't already padded |
| `kpad_sites.txt` | Its output for stock 17489 (298 sites) |
| `gen_dd1.py` | Writes `dd1_patch.S`. Sections 1–3 and 5–9 are fixed text in the script (`HEAD`), and section 4 is generated from the site list. It also writes `<out>.kpad`, which lists each site's kind and cave address |
| `verify_dd1.py` | Applies a built patch list to the stock image and checks every section. It follows every trampoline path word by word, then runs the kernel's lwarx/stwcx scan on the result, which must flag only the 4 stock exceptions. It compares the section 1–3 caves against the 1838.1 DD1 HV |

They all read the decompressed, unpatched SE image (HV at 0, kernel at `0x40000`). The first line of `tools/patch_bl/patch_kernel_blob.sh` writes it as `se_17489_dec.bin`. From the repo root:

```sh
mkdir -p output
# only needed if the kernel changes; the result should match kpad_sites.txt
python notes/dd1_tools/find_kpad_sites.py tools/patch_bl/se_17489_dec.bin > output/kpad_sites.txt
python notes/dd1_tools/gen_dd1.py notes/dd1_tools/kpad_sites.txt tools/patch_bl/se_17489_dec.bin output/dd1_patch.S
cp output/dd1_patch.S src/KHV/17489_XDKBuild/inc/
# build khv_vfuses_flash_dd1.S as usual, then:
python notes/dd1_tools/verify_dd1.py src/KHV/17489_XDKBuild/khv_vfuses_flash_dd1.bin tools/patch_bl/se_17489_dec.bin <HV_1838.1.bin> output/dd1_patch.S.kpad
```

The verifier ends with `RESULT: PASS` or a failure count. The 1838.1 HV isn't in the repo, so pass your own dump. To change the text of any other section, edit `HEAD` in `gen_dd1.py` and regenerate. With the files as they are now, the generator reproduces `dd1_patch.S` exactly, and the current build passes.

## Ruled out

These were checked and found not to be the problem, so they don't need checking again:

- **HV header +0x10 / `HvxGetVersions`.** The kernel's version check (`twui` at `0x801B02DC`) compares against HV +0x10, and the 4BL doesn't rewrite it.
- **UART.** `KdpSerialPortInitialize` and `KdpSerialPortPollStatus` match the 1838 DD1 kernel's code once branch and data offsets are masked. That kernel boots on this hardware through the same serial KD path. The 1746 DD1 kernel's KD serial code is the same apart from a 0.25s timeout instead of 1s.
- **Timebase.** It runs under the 17489 HV. The trace build showed the `KdpPortPollByte` wait advancing.
- **The `mr r31,r31` spin-loop hint.** The 1838 DD1 kernel and HV use the same stall loop.
- **`HvxFlushDcacheRange(0xC8000000, …)` from `MmDbgTranslatePhysicalAddress64`.** The HV clamps the range to `[0x40000, top of RAM)`, so it's a no-op.
- **Other `mfspr 0x3B2` TLB paths.** There are none apart from section 1's site. The only other TLB writes are in the shadowboot code (`0x30098`), which matches DD1.
- **DABR get/set syscalls** (KD saves DABR). These are the same as the DD1 HV except DABRX: 3 is written before DABR, versus 2 written after. With DABR = 0 nothing matches either way.
- **Program interrupt delivery.** The vectors are the same apart from one branch offset, neither HV uses HSRR0/1, and each has one `hrfid`.
- **`KdpFreezeExecution`.** Only processor 0 is active in phase 0.
- **HV full TLB flush** (syscall 3, `0x1864`). It's byte-identical to the 1838 DD1 HV's (`0x2034`).
- **HV use of the top of RAM.** The HV only keeps top-of-RAM (`0x20000000`, or `0x40000000` with boot flag `0x80`) and range-checks against it. It stores nothing of its own up there.

## Debugging notes

### POST codes

Kernel (`KiInitializeKernel`, `Phase1Initialization`):

| Code | Step | Code | Step |
| - | - | - | - |
| `0x60` | INIT_KERNEL | `0x6D` | INIT_KEY_EX_VAULT |
| `0x61` | INIT_HAL_PHASE_0 | `0x6E` | INIT_SETTINGS |
| `0x62` | INIT_PROCESS_OBJECTS | `0x6F` | INIT_POWER_MODE |
| `0x63` | INIT_KERNEL_DEBUGGER | `0x70` | INIT_VIDEO_DRIVER |
| `0x64` | INIT_MEMORY_MANAGER | `0x71` | INIT_AUDIO_DRIVER |
| `0x65` | INIT_STACKS | `0x72` | INIT_BOOT_ANIMATION |
| `0x66` | INIT_OBJECT_SYSTEM | `0x73` | INIT_SATA_DRIVER |
| `0x67` | INIT_PHASE1_THREAD | `0x74` | INIT_SHADOWBOOT |
| `0x68` | INIT_PROCESSORS | `0x75` | INIT_DUMP_SYSTEM |
| `0x69` | INIT_KEY_VAULT (`XeKeysInitialize`) | `0x76` | INIT_SYSTEM_ROOT |
| `0x6A` | INIT_HAL_PHASE_1 | `0x77` | INIT_OTHER_DRIVERS |
| `0x6B` | INIT_SFC_DRIVER | `0x78` | INIT_STFS_DRIVER |
| `0x6C` | INIT_SECURITY | `0x79` | LOAD_XAM |

The HV posts `0x59`, `0x5A`, `0x5C`, `0x5E` and `0x5F` through `sub_2200`. `hv_panic` at `0x218` writes `0xFF` straight to the POST register and spins. The PicoTitan polls at about 1ms, so codes that only last microseconds are missed. A run of 0x61, 0x63, 0x64, 0x66, … is normal.

POST `0xFF` with a valid IDCODE is an HV panic. Right after the PicoTitan powers the console off, JTAG briefly reads all ones (IDCODE `ffffffff`), which also shows up as POST `0xFF`.

### PicoTitan

The MMIO engine only reaches SoC-internal space. Address 0 reads the DD1 ROM, `0xC8000000` wraps back onto the ROM, and a `0x200` prefix is ignored. So RAM, flash and the southbridge UART (`0xEA001018`) can't be read. There's no GPR or NIA access either, so the POST code is the only signal from the CPU.

### Kernel debugger with no host

- KdNet is used only if flash+0x80 (`0xC8000080`) holds a parameter block with magic `0xCA4A`. On this layout the NAND boot blob is there, so KD always runs over the serial UART.
- At `0x63`, `KdInitializeSystem` waits 1s for a byte. It then sends the load-symbols packet and gives up after 5 × 1s ACK timeouts, clearing XboxHardwareInfo `0x100`. That's about 6s with nothing attached.
- `KdpSerialSendPacket` only gives up after 5 tries on print-string and load-symbols packets. A breakpoint, assert or exception report is resent until a host answers, so in the debug kernel any `DbgBreakPoint` or assert with no host attached looks like a hang at the last POST code.
- Once KD is up, `KiBootProgressPrint` sends a `DbgPrint` for every later POST code.

### dd1_kdtrace

To find hang 2, a temporary `dd1_kdtrace.S` replaced 23 `bl` calls around KD init with wrappers. Each wrapper saved r3–r10, CR and CTR, called `HvxPostOutput` (`0x80081000`) with a code, then tail-branched to the original target. It used three kinds of code:

- **Step codes:** A1–A9 for KD init steps and B1–BD for `KdpTrap` branches.
- **State codes:** in the three serial wait loops, the code carried state: `0xC0 | (TB >> 24) & 0xF` in the byte poll (this showed the timebase was running), `0xD0 | status` in the TX wait, and `0xE0 | (status >> 2) & 0xF` in the status-error loop.
- **Read back:** the codes were read with `wn_por_sequence.py`.

That found the endless KD resend loop. It has been removed. One drawback for future traces: a hook on the `DbgPrint` path overwrote the kernel's own POST codes after `0x63`, and `wn_por_sequence.py` prints only changes. Identical consecutive codes merge, so steps disappear.

## PVR and voltage

- The HV's PVR checks are all ordered compares (`0x710500`, `0x710700`, `0x710900`), so the DD1 takes the original 90nm Xenon paths. That means no VID cap (`sub_86F8`), VCS 0, and the old wrapped VID encoding clamped to 0x15–0x52.
- PRV (SoC `0x61188`) on this console read `3b3700000000ac01`: ratio 1, VID 0x2C as the PicoTitan POR script sets it, and marker 0x3B, which means unprogrammed, so the HV uses base VID 0x30.
- The HV only changes the PRV ratio (1 = full, 4 = slow) and never touches the PLL. The kernel timebase constant is 50MHz in 1838 and 17489 alike.
- `ExpPowerModeInitialize` asks for full speed plus XConfig (2,7) AAPS and (2,9) VCS. Section 5 removes the 17489 AAPS adjustment.

## Open items

- **XAM, xbdm and titles have no DD1 padding.** Only the kernel gets the gap after `mtmsrd`. It boots and runs samples, but the erratum risk in that code hasn't been looked at.
- **`lwarx` in the cave.** In kind A trampolines the `lwarx` runs from the cave, so a fault on it would report a cave address with no function table entry. Kernel data isn't paged, so this shouldn't come up.
- **Copied code isn't checked.** If any trampolined routine is copied and run from another address, its relative branches break.
- **Other 2BL parsers.** The HV parses the 2BL from flash in two more places, `sub_31C40` and `sub_2DD78`, in the shadowboot/expansion code. Neither is on the boot path. They'd probably reject "S2" too, if shadowboot or an update path ever runs them.
- **256MB isn't handled.** The 17489 HV only checks boot flag `0x80` (1GB); it ignores `0x40` (256MB), which the DD1 HV handles.
- **Section 9 stub vs. fallback.** If the stub misbehaves, the comment in section 9 has three branch patches that let the function run normally instead (S2 at `0x6F58`, S3 at `0x70C4` or `0x7028`).
