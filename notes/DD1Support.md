# 17489 and 17559 on a DD1 Waternoose

Notes from getting the 17489 devkit kernel and hypervisor (HV 21256.18) running on a DD1 CPU (PVR `0x00710100`). The patches are in `src/KHV/17489_XDKBuild/inc/dd1_patch.S`. The comments in that file say what each change does and why. This page covers the background: how the work went, what was ruled out, and what's still open. The same set ported to the 17559 retail HV and kernel is in `src/KHV/17559/inc/dd1_patch.S` ([17559 retail](#17559-retail)).

## Status

The 17489 SE boots to the dashboard on a DD1 XeDK. With a real devkit hard drive attached, some of the SDK samples run, so it's stable enough for basic tests.

| Thing | State |
| - | - |
| Boot to dashboard, `khv_vfuses_flash_dd1` | Works on hardware |
| SDK samples from a devkit HDD | Some run (not a full test) |
| Kernel debugger over serial | Not tried with a host attached |
| 17489 without sections 1, 2 and 2b (TLB way select, hardware page table) | Boots, so they were removed from 17489 ([below](#removed-sections)) |
| `dd1_skip_kpad` | Assembles, not tested |
| Other 17489 XDKBuild variants (`sb`, `jtag`, `jtag_flash`) with `dd1` | Not built or tested |
| 17559 retail, `khv_17559_dd1` | With the real fuses and the FlagFixer change, boots to the dashboard. A game launch locked up until sections 1, 2 and 2b went back in; with them, basic tests pass. Fonts looked wrong without patch-slot flag `0x1000`, now set; not yet retested |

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

Once it booted, sections 1, 2 and 2b were left out as a test. It still booted, so they were removed ([below](#removed-sections)).

## Patch reference

All in the 17489 `dd1_patch.S` (the 17559 addresses are [below](#17559-retail)). HV addresses are HV offsets; kernel addresses are VAs. Sections 1, 2, 6 and 8 were [removed](#removed-sections), and the rest kept their numbers.

| Section | Where | What |
| - | - | - |
| 3 | HV `0x8E18` → cave `0xF100` | Power-mode change: clear HID1 bit 25 and do a dummy load before the PRV write, as in DD1 HV `0x580C` |
| 5 | HV `0x90E4` → cave `0xF180` | VID choice: put back the 1838 formula (full = base − offset, slow = base) |
| 7 | Kernel `0x801B210C` | Console type: PVR `0x710100` asserts there. Branch to the `0x7102/0x7103` path (`0x801B24DC`), which gives ZEPHYR |
| 9 | HV `0x6DB8` | Stub `sub_6DB8` to `li r11,0; stw r11,0x74(0); blr` |
| 4 | Kernel, 298 sites, cave `0x801C2000`–`0x801C3ABF` | DD1 gap after `mtmsrd` (three `mr r8,r8`) |

One optional flag is left: `.set dd1_skip_kpad, 1` before the include in the entry file leaves out section 4.

Sections 3, 5, 7 and 9 have no flag:

- Without 9, the HV panics after POST `0x69` on this boot chain (seen on hardware).
- Without 7, the console-type code asserts on this PVR whenever the board value at `0x801E6FC0` is `0x11` or higher. With KD on and no host attached, that assert waits forever.
- 3 and 5 have no flag yet.

Caves: HV `0xF100`–`0xF1BF` (`0xF000`–`0xF0FF` held sections 1 and 2 and is free now), kernel `0x801C2000`–`0x801C3ABF`. Kernel `.text` ends at `0x801C1770` and `.data` starts at `0x801D0000`. In the gap, `kdnetJTAG_17489.S` uses `0x801C17C0`–`0x801C1807` and `sysroot_hdd.S` uses `0x801C1850`–`0x801C187F`. RGLoader's loader sits at `0x801C1774`–`0x801C17B0`.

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

`dd1_patch.S` is generated for both versions, so don't edit it by hand. The scripts are in [`dd1_tools/`](dd1_tools/):

| File | What |
| - | - |
| `find_kpad_sites.py` | Lists the kernel `mtmsrd` sites that need the gap: every 64-bit `mtmsrd` in the kernel's code sections (from its PE headers) that isn't followed by a `bc` and isn't already padded |
| `kpad_sites_17489.txt`, `kpad_sites_17559.txt` | Its output for the stock images (298 and 256 sites) |
| `head_17489.S`, `head_17559.S` | The fixed text of each version's `dd1_patch.S`: every section except the section 4 trampolines |
| `gen_dd1.py` | Writes `dd1_patch.S` for one version: its head file, then section 4 generated from the site list and packed into that version's kernel cave. It also writes `<out>.kpad`, which lists each site's kind and cave address |
| `verify_dd1.py` | Applies a built patch list to the stock image and checks every section for that version. It follows every trampoline path word by word, then runs the 17489 debug kernel's lwarx/stwcx scan on the result, which must flag only what it flags on the stock image. It compares the section 3 cave against the 1838.1 DD1 HV, and for 17489 checks the removed sections too if they're put back |

They all read the decompressed, unpatched SE/CE image (HV at 0, kernel at `0x40000`). For 17489, the first line of `tools/patch_bl/patch_kernel_blob.sh` writes it as `se_17489_dec.bin`. From the repo root:

```sh
mkdir -p output
# only needed if the kernel changes; the result should match kpad_sites_17489.txt
python notes/dd1_tools/find_kpad_sites.py tools/patch_bl/se_17489_dec.bin > output/kpad_sites.txt
python notes/dd1_tools/gen_dd1.py 17489 notes/dd1_tools/kpad_sites_17489.txt tools/patch_bl/se_17489_dec.bin output/dd1_patch.S
cp output/dd1_patch.S src/KHV/17489_XDKBuild/inc/
# build khv_vfuses_flash_dd1.S as usual, then:
python notes/dd1_tools/verify_dd1.py 17489 src/KHV/17489_XDKBuild/khv_vfuses_flash_dd1.bin tools/patch_bl/se_17489_dec.bin <HV_1838.1.bin> output/dd1_patch.S.kpad
```

For 17559, use `17559`, `kpad_sites_17559.txt`, the decompressed 17559 CE, `src/KHV/17559/inc/` and `src/KHV/17559/khv_17559_dd1.bin` instead.

The verifier ends with `RESULT: PASS` or a failure count. The 1838.1 HV isn't in the repo, so pass your own dump. To change the text of any other section, edit that version's head file and regenerate. With the files as they are now, the generator reproduces both `dd1_patch.S` files exactly, and both current builds pass.

## 17559 retail

`src/KHV/17559/inc/dd1_patch.S` is the 17489 set ported to the 17559 retail HV and kernel. It's built by `src\KHV\17559\khv_17559_dd1.S`, which sets `vfuses` (as `khv_17559_glitch2m` does) and `dd1`. `khv_17559.S` includes the file only when `dd1` is set, so the other 17559 builds are unchanged. It boots to the dashboard on the DD1 XeDK, but launching a game locks up ([below](#sections-1-2-and-2b-in-17559)). The CE would be patched offline the same way as the SE ([Boot chain](#boot-chain)); booting a retail CE from the devkit SD 12611 is fine.

The 17559 HV code these patches touch is the 17489 code at another address, so the reasoning above carries over. It keeps the 17489 section numbers:

| Section | 17489 | 17559 |
| - | - | - |
| 1 | HV `0x1188` → cave `0xF000` ([removed](#removed-sections)) | Same address, cave and code |
| 2 | HV `0x1940` → cave `0xF040` ([removed](#removed-sections)) | HV `0x1900` → cave `0xF040`: 17489's site moved by `-0x40`, same cave |
| 2b | Kernel `0x800AEB6C`, `0x801D0860`, `0x800AE894` ([removed](#removed-sections)) | Kernel `0x80170778` (`MmHighestPhysicalPage` initial value) and `0x80085DC8` (title PFN region end) |
| 3 | HV `0x8E18` → cave `0xF100` | HV `0x9158` → cave `0xF100`. The power transition (`0x8E00`) is 17489's moved by `0x340`, word for word apart from one `r2` offset |
| 5 | HV `0x90E4`–`0x9160` → cave `0xF180` | HV `0x9424`–`0x94A0` → cave `0xF180`. `HvpSetPowerMode` (`0x9370`) moved by `0x340` |
| 7 | Kernel `0x801B210C`: `twui` → `b 0x801B24DC` | Kernel `0x8015EC34`: `clrlwi r11,r11,0` → `ori r11,r11,0x200` |
| 9 | HV `0x6DB8` stub, stores 0 | HV `0x6E68` stub (`TheBigAnnoyingHvKeyFunction`, only caller `0x76D0`), stores 1 |
| 10 | — | HV `0xA3F4`: `bl hv_panic` → `nop` (17559 only) |
| FlagFixer | — | `khv_17559.S` FlagFixer (`0xB510`), with `dd1`: `word_6 \|= 0x100A` after the `0x21` clear (17559 only) |
| 4 | 298 sites, cave `0x801C2000`–`0x801C3ABF` | 256 sites (A 199, B 15, C 42), cave `0x80162000`–`0x8016371B` |

What's different from 17489:

- **Section 7.** The retail `VdDetectSystemType` (`0x8015EB40`) has no asserts. PVR `0x710200` or `0x710300` goes straight to type 1, and anything else is sorted by GPU ID, which with a Xenon GPU ends at type 6, as 17489 does after its asserts. The patch replaces the no-op `clrlwi` after `mfpvr` with `ori r11,r11,0x200`, so `0x710100` reads as `0x710300` and gets type 1. The compares are exact, so other PVRs keep their result (apart from `0x710000`).
- **Section 9.** The function is the same as 17489's `sub_6DB8`. It rejects S2 at `0x701C` and S3 at `0x7178`, both ending in `hv_panic` (`0x218`, POST `0xFF`). The base 17559 set patches its final store (`0x72F0`) to write 1 to dword `0x74`, where the 17489 set writes 0, so the stub stores 1. The HV only reads bytes `0x74` and `0x75` (the fuse/LDV check at `0x9738`), which are 0 either way. The fallback patches in the comment are at `0x7008` (S2) and `0x7174` or `0x70D8` (S3); they assemble to the encodings given there. The vfuses-only base patch at `0x71EC` is inside the stubbed function, so it never runs.
- **Section 4.** The retail kernel has no lwarx/stwcx scan (no message string, nothing builds the `mtmsree` constant). The three trampoline kinds are the same anyway, so the cave runs the DD1 sequence exactly. The one re-encoded follower is the `b` at `0x800671A0` (kind B site `0x8006719C`), which still goes to `0x80067160`. Run over the retail kernel, the 17489-style scan flags the same 4 places before and after the patches (`0x80076018`, `0x8007601C`, `0x80078684`, `0x8007868C`).
- **Kernel cave.** `.text` ends at `0x801616C8`. The rest of that 64KB page, up to `.data` at `0x80170000`, is zero, and no other 17559 patch uses it. That's the same position the 17489 cave has relative to its `.text`. The base set's own kernel code lives in `XeKeysConsoleSignatureVerification` (`0x8010BF40`).
- **HV caves.** `0xF100`–`0xF1BF` is zero in 17559 too. The base set's FlagFixer and syscall 0 backdoor use `0xB510`–`0xB633`.
- **Section 10, retail HV on devkit fuses.** The first boot (2026-11-29) went from the 4BL's POST `0x52` straight to `0xFF`, with a valid IDCODE. The PicoTitan misses the HV's `0x59` and `0x5A` even on 17489, so this only says the panic came before `0x5B`. The cause is a check 17559 adds at the end of the fuse parser `sub_A120` (17489's `sub_9DD0`, which ends without it):
  - It builds a mode byte (`r2+0x16615`) from fuse line 1, one bit per byte. `0F0F0F0F0F0F0F0F` gives 0 and `…0FF0` gives 1.
  - HV header dword `0x30` bit `0x8000` is set in the retail HV (`0x00008000`) and clear in the 17489 XDK HV (`0x00046000`).
  - Mode 0 or 2 with the bit set panics at `0xA3F4`. Mode 1, 3 or 4 with it clear panics at `0xA408`.

  dd1build's placeholder virtual fuses had line 1 = `0F0F0F0F0F0F0F0F`, so mode 0, the same mode the 17489 HV ran with. The console's real fuses (line 1 = `0F0F0F0F0F0F0FF0`, line 2 = `0x00000000000F0000`) give mode 1 and pass this check, and `sub_1C50`'s minimum (line 2 count 12 ≥ `0x0B`) too. Section 10 nops the `0xA3F4` panic. The other mode-0 paths are ones 17489 already ran, and the minimum-version check in `sub_1C50` (new in 17559) returns early for mode 0, because `sub_1B10` sets `r2+0x16AAC` to -1. Retail-pattern virtual fuses would avoid the patch, but mode 1 then needs fuse line 2's nibble count (`r2+0x163A0`) to be at least `0x0B` (line 2 here is 0), and the HV would treat the XeDK as retail. The other 17559-only panics on the path to the kernel are a static range check in `generate_hypervisor_hash_F0` and the shared assert helper `sub_29D8`.
- **HV header flags, manufacturing mode.** With the real fuses, the second boot went all the way to kernel POST `0x79` (LOAD_XAM), and XAM then started `MfgBootLauncher.xex` (ring of light alternating red and green). The chain to that:
  - XAM's `XamIsSystemInManufacturingMode` is `XeKeysGetStatus() & 8`. With bit 8 set, `XamSystemStartupTaskProc` uses launch reason 6, and `DetermineTitleParamsFromReason` maps that to `\SystemRoot\MfgBootLauncher.xex`.
  - The kernel's `XeKeysGetStatus` returns `HvxKeysGetStatus` (syscall `0x32`) unchanged, which returns HV dword `0x30`. Its only writer is `sub_3830(set, clear)`, and the only caller that sets bit 8 is `sub_7310`, run after the KV is loaded (`0x7478`).
  - `sub_7310` leaves bit 8 clear only if the KV is loaded (status `0x80`), KV byte `0x18` (its manufacturing-mode byte) is 0, and either status `0x2000` is set (nothing sets it) or the HV header flags (`word_6`) have bit 0 clear and bits 1 and 3 set.
  - Status `0x80` comes from `sub_73C0`: every field in a 57-entry table (offsets at HV `0x10E48`, sizes at `0x10EC0`) must be non-zero. Right before that, `HvpKeysInitialize` fills KV `+0xF0` with an HMAC keyed by HV `0x18`, so a KV without that key (like the donor KV here) still passes. Checked offline against this KV: nothing else is empty, and its region (`0x00FF`) doesn't trigger the retail-HV KV wipe at `0x7868`.
  - On the DD1 chain `word_6` is 0. SD 12611 ORs in its own header flags (`0`), and adds patch-slot bits (`0x1000`/`0x2000`/`0x4000`/`0x8000`) only for a valid update slot. FlagFixer then clears `0x21`. A retail CB/CD chain leaves bits 1 and 3 set; the base set's RGH1 FlagFixer writes `0xD01E`.

  With `dd1` set, the FlagFixer in `khv_17559.S` now ORs `0xA` into `word_6` right after clearing `0x21` (`0x100A` with the patch-slot flag below). With that, 17559 boots to the dashboard. `sub_7310` itself is unpatched. The kernel also gets `word_6` in `r3` at entry. 17489's copy of `sub_7310` (`0x7260`, called at `0x73C8`) is the same, so 17489 probably set bit 8 too and the devkit XAM went to the dashboard anyway; that wasn't checked.
- **Patch-slot flag, fonts.** With the console otherwise working, the dashboard fonts looked slightly wrong. On a retail console 17559 always runs from patch slot 1 (CF/CG on top of the 1888 base), and the flash filesystem has the 1888-era `.xtt` fonts plus `.xttp1` deltas, and `.xexp1` deltas for a few XEX files (`aac`, `nomni`, `nomnifwk`, `nomnifwm`, `ximedic`). The patch-slot flags in `word_6` pick which deltas apply: `0x1000` for slot 1 (`p1`), `0x2000` for slot 2 (`p2`). The base set's RGH1 FlagFixer writes `0xD01E` (slot 1) or `0xE01E` (slot 2). SD 12611 on the DD1 chain sets neither, since nothing booted from a slot. The kernel copies `word_6` into `XboxHardwareInfo+0xE`, and the readers of `0x1000`/`0x2000` are:
  - Kernel `Phase1Initialization` (`0x800611F4`): registers `XexpFlashPatch1Descriptor` (`\Device\Flash` + `p1`) or `XexpFlashPatch2Descriptor`, which `XexpSelectPatch` uses for every XEX loaded from flash.
  - XAM `XamGetLanguageTypefacePatch` (`0x81699190`): returns `file://media:/XenonCLatin.xttp1` (or `JKLatin`/`SCLatin`, or the `p2` names), or NULL with neither flag set, so `XamSetUILanguage` loads the font unpatched.
  - XAM `CPatchRegistration::Register` (`0x8168E1E0`): the same `\Device\Flash` descriptor for the XAM driver loader.
  - Kernel `HalpFlagsInitialization` (`0x8015C070`): with `0x1000` it reads a 16-byte header at flash header `+0x64` + `+0x70` (the second slot) and, if it has magic `0x0949` and the kernel version, ORs one flag bit into `XboxHardwareInfo`. In the dd1build image that's `0xC4000`, the virtual fuses (`C0FF…`), so nothing happens.
  - HV `HvpKeysSaveSystemUpdate` (`0x5BAC`, `0x5DE8`): only when a system update is being saved. The slot check there only runs with flag `0x1` set.
  - HV `HvpKeysSetKey` (`0x7C14`): needs `0x3000` non-zero only on the PVR/GPU branch a DD1 skips.

  So the DD1 FlagFixer also sets `0x1000`, as a retail chain booted from slot 1 does: `ori 0x100A`. The rest of XAM only reads `0x400` (recovery/MfgBoot) from these flags.
- **One more PVR compare.** `HvpKeysSetKey` (`0x7BE4`) restricts a key set for PVR > `0x710200` or a GPU above `0x58110011`. A DD1 with a Xenon GPU skips it, as a Xenon does. Every other HV PVR compare is one of the 17489 ones.


### Sections 1, 2 and 2b in 17559

With the dashboard up, launching a game locked the console up (2026-11-29). Sections 1, 2 and 2b, which 17489 dropped, are back in the 17559 set for that. They're the only DD1 HV behaviour the set had left out, and a game leans on TLB replacement much harder than the dashboard does: far more memory, large pages, and all six threads busy. The DD1 HV never reads TLB_Index_Hint at all, which looks like a workaround for a DD1 bug. With them back in, basic tests pass and the lockup hasn't come back (2026-11-29). Which of the three matters wasn't narrowed down.

- **Section 1.** The 17559 TLB miss handler is 17489's word for word from `0x116C` to `0x11B0`, at the same address, so the site (`0x1188`), the cave (`0xF000`) and the return (`0x118C`) are unchanged. The code after `0x11C4` moves by `0x3C`, but the patch doesn't touch it.
- **Section 2.** The reset path is 17489's moved by `-0x40`, so the site is `0x1900` (`cmplwi r21, 0`, right after the HID `0x399` setup at `0x18F8`). The cave is the same. After the site, 17559 differs from 17489. `r3` and `r4` are written again before use (`0x1938`, `0x1924`), and `r5` is next read after `li r5, 0` at `0x195C`. Thread 0's init call in between (`0x1958`: `sub_364` → `sub_200A8`, then `sub_3100`) doesn't read `r5`. There's no shadowboot path setting LPCR bit 53 again, as 17489 has. The other LPCR writes (`0x218`, `0x398`, `0x18BC`) only change bit 62. Nothing in the HV uses the top 256KB: its `0x1FFBFFFF` and `0x1FFFFFFF` constants are range checks (`HvpPhysicalToReal` and similar).
- **2b.** The retail kernel never writes `MmHighestPhysicalPage`. It keeps the `.data` initial value (`0x80170778`), which only `MiQueryStatistics` and `DumpWriteDump` read. The allocator bound is the title PFN region. As in 17489, `MiInitializePfnDatabase` sets `MmTitlePfnRegion` (`0x80170780`) to pages `0x2000`–`0x1FFFF` with a hard-coded `ori 0xFFFF` (`0x80085DC8`) and then reclaims it. So 2b here is that `ori`, plus the `.data` value to match the DD1 kernel. The system region is pages `0`–`0x1FFF`. The other hard-coded `0x1FFFF` values (`MmLockUnlockBufferPages`, `MiDoubleMapPage`, `MiUnmapPages`) are below-512MB range checks.

Not carried over:

- **Section 8** was never needed.
- **Section 6.** The base 17559 set already stubs `HvpBlowFuses` (`li r3,1; blr` at `0xA560`).

Checked offline: the rebuilt `khv_17559_glitch2m`, `glitch2`, `glitch` and `jtag` bins are byte-identical to the repo's; `khv_17559_dd1` (11884 bytes, with sections 1, 2 and 2b back) passes `verify_dd1.py`; the plain `glitch2m` build fails it with 15 failures, as it should.

## Removed sections

These were in `dd1_patch.S` at some point and were taken out once they turned out not to be needed. The other sections kept their numbers.

### 1, 2 and 2b: TLB way select and hardware page table

Sections 1, 2 and 2b copied two more things the 1838 DD1 HV does that the DD2 HV doesn't. They were in the first build that booted to the dashboard. On 2026-11-29 the console also booted with all three left out, so they were taken out of the 17489 `dd1_patch.S`. The 17559 set has them again, after a game launch locked up there ([above](#sections-1-2-and-2b-in-17559)).

| Section | Where | What it did |
| - | - | - |
| 1 | HV `0x1188` → cave `0xF000` | TLB miss handler: choose the way as `1 << (DEC & 3)` instead of reading TLB_Index_Hint (`mfspr r5, 0x3B2`), as in DD1 HV `0x1100`. The low 4 bits of r5 become the way mask in TLB_Index (`insrwi` at `0x1190`, `mtspr 0x3B3` at `0x11B8`) |
| 2 | HV `0x1940` → cave `0xF040` | Reset path, after the HID `0x399` setup, as in DD1 HV `0x1DA8`–`0x1E18`. On even threads it points SDR1 at the top 256KB of RAM and clears LPCR bit 53, the software-TLB bit the 1BL/2BL set; thread 0 also zeroes the table. The table is never filled, so every hardware walk fails, and the miss reaches the HV's software handler as a storage fault |
| 2b | Kernel `0x800AEB6C`, `0x801D0860`, `0x800AE894` | Keep the kernel out of that 256KB. It set `MmHighestPhysicalPage` to `0x1FFBF` instead of `0x1FFFF`, as the DD1 kernel does, and made the same change to the hard-coded end of the title PFN region in `MiInitializePfnDatabase` |

What booting without them shows:

- The 17489 TLB miss handler's `mfspr 0x3B2` works on DD1. If the read trapped or returned a way mask of 0, the boot would have stopped at the first TLB misses.
- The software-TLB mode the 2BL leaves set works too.

Why the DD1 HV avoids both isn't known. If a DD1 shows random hangs, machine checks or memory corruption under load that a DD2 doesn't, try putting these back first.

2b's title-PFN change (`0x800AE894`) never had a hardware failure behind it either. It went in after a run that died with `0xFF` after `0x64`, but that run had the POST-masking trace build on ([below](#dd1_kdtrace)), so the `0xFF` was most likely the section 9 panic.

To put them back into 17489, paste this into `dd1_tools/head_17489.S` just before the section 3 header, then regenerate and rebuild. Keep section 2 and 2b together. Without the table, 2b only hides 256KB of RAM, but the table without 2b lets the kernel write into memory the hardware walks. `verify_dd1.py` still checks these sections in full when they're present, including the section 1 and 2 caves against the 1838.1 DD1 HV. Pasted back, this block rebuilds the earlier 12392-byte image byte for byte.

```asm
.set SPR_SDR1,  25
.set SPR_LPCR,  318

# ============================================================================
#  1. TLB miss handler: choose the TLB way from the decrementer
#
#  17489 (like 1838 DD2) picks the way from TLB_Index_Hint (SPR 0x3B2). The
#  1838 DD1 HV never reads that SPR and uses 1 << (DEC & 3) instead (DD1 HV
#  0x1100). r5 and r13 are scratch here; r13 is reloaded from HSPRG1 by the
#  instruction after the patch site.
#
#  The low 4 bits of r5 become the way mask in TLB_Index (insrwi at 0x1190,
#  mtspr 0x3B3 at 0x11B8). The DD1 boots with the stock mfspr, so the hint
#  SPR works well enough there to boot.
# ============================================================================
.set DD1_TlbMissHint, 0x00001188    # mfspr r5, 0x3B2
.set DD1_TlbWayCave,  0x0000F000

MAKEPATCH DD1_TlbMissHint
0:
    MAKEBRANCH DD1_TlbWayCave
9:

MAKEPATCH DD1_TlbWayCave
0:
    mfdec   %r13
    li      %r5, 1
    clrlwi  %r13, %r13, 30
    slw     %r5, %r5, %r13
    MAKEBRANCH (DD1_TlbMissHint + 4)
9:

# ============================================================================
#  2. Hardware page table instead of software TLB reload
#
#  The DD1 HV reset path (DD1 HV 0x1DA8-0x1E18) points SDR1 at the top
#  256KB of RAM, has thread 0 zero that table, and clears LPCR bit 53 (the
#  software-TLB bit the 1BL/2BL set). The table is never filled, so the
#  hardware walk always fails and the miss arrives at the software handler
#  as an ordinary storage fault. 17489 has the same reset code without this
#  block, and it goes in at the same spot, after the HID 0x399 setup. r3-r5
#  are dead here (r5 is reloaded at 0x1988), and r21 is the thread number.
#
#  The SDR1 write and LPCR change are done on even threads only, as in DD1.
#  The 17489 shadowboot path sets LPCR bit 53 again before it hands off
#  (HV 0x30048), the same as DD1 HV 0x2338.
# ============================================================================
.set DD1_ResetHtab, 0x00001940      # cmplwi r21, 0
.set DD1_HtabCave,  0x0000F040

MAKEPATCH DD1_ResetHtab
0:
    MAKEBRANCH DD1_HtabCave
9:

MAKEPATCH DD1_HtabCave
0:
    andi.   %r3, %r21, 1            # odd threads: nothing to do
    bne     4f
    lhz     %r4, 6(0)               # boot flags from the HV header
    lis     %r3, 0x2000             # 512MB
    andi.   %r5, %r4, 0x40          # 256MB
    beq     1f
    srwi    %r3, %r3, 1
1:
    andi.   %r5, %r4, 0x80          # 1GB
    beq     2f
    slwi    %r3, %r3, 1
2:
    addis   %r3, %r3, -4            # HTABORG = top - 256KB, HTABSIZE = 0
    mtspr   SPR_SDR1, %r3
    cmplwi  %r21, 0
    bne     3f
    mfspr   %r3, SPR_SDR1           # thread 0 zeroes the 256KB table
    clrrwi  %r3, %r3, 16
    li      %r4, 1
    insrdi  %r3, %r4, 1, 0          # set bit 0: real address, no HRMOR
    li      %r4, 0x800
    mtctr   %r4
5:
    .long   0x7C201FEC              # dcbz128 0, r3 (xenon-as lacks it)
    addi    %r3, %r3, 0x80
    bdnz    5b                      # DD1 has 0x4320FFF8 (bdnz+); xenon-as
                                    # rejects BO=25, so no hint here
3:
    mfspr   %r3, SPR_LPCR           # clear LPCR bit 53
    li      %r4, 0
    insrdi  %r3, %r4, 1, 53
    isync
    mtspr   SPR_LPCR, %r3
    isync
4:
    cmplwi  %r21, 0                 # replaced instruction
    MAKEBRANCH (DD1_ResetHtab + 4)
9:

# ----------------------------------------------------------------------------
#  2b. Keep the kernel out of that 256KB
#
#  The DD1 kernel sets MmHighestPhysicalPage to 0x1FFBF/0x3FFBF where DD2
#  uses 0x1FFFF/0x3FFFF (w1d MmInitializeSystemPhase0, plus the .data
#  initial value). 17489 MmInitializeSystemPhase0 does the same with
#  lis 1/3 + ori 0xFFFF and stores it at 0x801D0860.
# ----------------------------------------------------------------------------
KMAKEPATCH 0x800AEB6C               # ori r11, r11, 0xFFFF
0:
    ori     %r11, %r11, 0xFFBF
9:

KMAKEPATCH 0x801D0860               # MmHighestPhysicalPage initial value
0:
    .long   0x0001FFBF
9:

#  17489 also hard-codes the top of the 512MB title PFN region.
#  MiInitializePfnDatabase sets it to pages 0x2000-0x1FFFF (lis 1 + ori 0xFFFF
#  at 0x800AE894) instead of using MmHighestPhysicalPage, then reclaims it
#  for the allocator. That hands the HTAB pages out right after POST 0x64.
#  The other hard-coded 0x1FFFF values in the kernel are below-512MB range
#  checks, not allocation bounds.
KMAKEPATCH 0x800AE894               # ori r10, r10, 0xFFFF (title region end)
0:
    ori     %r10, %r10, 0xFFBF
9:
```

### 6: HvxBlowFuses

Section 6 never had any code, only a note. The 1838 DD1 HV stubs HvxBlowFuses (syscall `0x26`, HV `0x5AA0`). In 17489 it's syscall `0x22` at `0xA1C8`, and the stock code switches the CPU to VID `0x38` at ratio 4 even when no fuse bits are requested. The base `khv_17489.S` already makes `0xA1C8` return 1 straight away for every console, the same patch as the RGLoader set, so `dd1_patch.S` doesn't need its own. If that base patch is ever dropped, a DD1 build needs it back. `verify_dd1.py` checks that nothing but the base patch touches the function.

### 8: SoC writes added after 1838

Section 8 was never in the default build. It was an A/B option behind `dd1_soc_like_1838`, in case the HV hung early. It didn't, so this was never tried on hardware.

For PVR < `0x710700`, the 17489 HV init at `0x2AC0` writes SoC registers that the 1838 HV init (DD1/DD2 `0x2B50`) never touches: `0x60430`, `0x60530`, `0x60630`, `0x60700`, `0x60840`, `0x40000`, `0x48000` and `0x30000`. The 1838 init only writes `0x43000`, `0x43110` and `0x33110`, which 17489 still writes too. The power transition (`0x8AC0`) also sets a nibble of `0x48000` before switching to slow (`0x8CD4`) and after reaching full speed (`0x8F84`). No 1838 HV, 2BL, 4BL or 1BL writes `0x48000` at all. Section 8 turned those ten stores into nops, so 17489 programs the SoC the way 1838 did.

To put it back:

1. Paste this into `HEAD` in `gen_dd1.py` just before the section 9 header.
2. Regenerate.
3. Add `.set dd1_soc_like_1838, 1` to the entry file.

`verify_dd1.py` checks the ten nops when they're there. Without the flag, the build is the same as without the block.

```asm
# ============================================================================
#  8. Optional: leave out the SoC writes 17489 added after 1838
#
#  For PVR < 0x710700, the 17489 HV init at 0x2AC0 writes registers that the
#  1838 HV init (DD1/DD2 0x2B50) never touches. These are 0x60430, 0x60530,
#  0x60630, 0x60700, 0x60840, 0x40000, 0x48000 and 0x30000. The 1838 init
#  only writes 0x43000, 0x43110 and 0x33110, which 17489 still writes too.
#  The power transition (0x8AC0) also sets a nibble of 0x48000 before
#  switching to slow (0x8CD4) and after reaching full speed (0x8F84). No
#  1838 HV, 2BL, 4BL or 1BL writes 0x48000 at all. This turns those ten
#  stores into nops so 17489 programs the SoC the way 1838 did.
# ============================================================================
.ifdef dd1_soc_like_1838
.irp addr, 0x2B24, 0x2B34, 0x2B48, 0x2BC8, 0x2BEC, 0x2C20, 0x2C54, 0x2C6C, 0x8CD4, 0x8F84
MAKEPATCH \addr
0:
    nop
9:
.endr
.endif  # dd1_soc_like_1838
```

## Ruled out

These were checked and found not to be the problem, so they don't need checking again:

- **HV header +0x10 / `HvxGetVersions`.** The kernel's version check (`twui` at `0x801B02DC`) compares against HV +0x10, and the 4BL doesn't rewrite it.
- **UART.** `KdpSerialPortInitialize` and `KdpSerialPortPollStatus` match the 1838 DD1 kernel's code once branch and data offsets are masked. That kernel boots on this hardware through the same serial KD path. The 1746 DD1 kernel's KD serial code is the same apart from a 0.25s timeout instead of 1s.
- **Timebase.** It runs under the 17489 HV. The trace build showed the `KdpPortPollByte` wait advancing.
- **The `mr r31,r31` spin-loop hint.** The 1838 DD1 kernel and HV use the same stall loop.
- **`HvxFlushDcacheRange(0xC8000000, …)` from `MmDbgTranslatePhysicalAddress64`.** The HV clamps the range to `[0x40000, top of RAM)`, so it's a no-op.
- **Other `mfspr 0x3B2` TLB paths.** There are none apart from the TLB miss handler at `0x1188`. The only other TLB writes are in the shadowboot code (`0x30098`), which matches DD1.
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

- **XAM, xbdm and titles have no DD1 padding.** Only the kernel gets the gap after `mtmsrd`. It boots and runs samples, but the erratum risk in that code hasn't been looked at. If sections 1 and 2 don't fix the 17559 game hang, this is the next thing to check, starting with the game's own code.
- **`lwarx` in the cave.** In kind A trampolines the `lwarx` runs from the cave, so a fault on it would report a cave address with no function table entry. Kernel data isn't paged, so this shouldn't come up.
- **Copied code isn't checked.** If any trampolined routine is copied and run from another address, its relative branches break.
- **Other 2BL parsers.** The HV parses the 2BL from flash in two more places, `sub_31C40` and `sub_2DD78`, in the shadowboot/expansion code. Neither is on the boot path. They'd probably reject "S2" too, if shadowboot or an update path ever runs them.
- **256MB isn't handled.** The 17489 HV only checks boot flag `0x80` (1GB); it ignores `0x40` (256MB), which the DD1 HV handles.
- **17559 game-launch lockup.** It went away with sections 1, 2 and 2b back in, but only basic tests have been run. If it comes back, reading POST during the hang shows whether the HV panicked (`0xFF`), which would point to another retail-HV check like section 10 instead of the TLB.
- **17559 fonts.** The patch-slot flag `0x1000` is set for the `.xttp1` font patches but hasn't been tested. The `.xexp1` patches it also turns on are new on this chain as well.
- **Section 9 stub vs. fallback.** If the stub misbehaves, the comment in section 9 has three branch patches that let the function run normally instead (S2 at `0x6F58`, S3 at `0x70C4` or `0x7028`).
