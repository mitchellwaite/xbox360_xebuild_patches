# Bootloader Flags (`BldrFlags`)

What each bit of the bootloader flags means, who sets it and who reads it, in the stock bootloaders, hypervisor, kernel and XAM.

The field is a 16-bit **halfword** at offset `+6` of every bootloader header (magic, build, QFE, **flags**, entry, size). The same field in the HV header (`word_6`, absolute address 6) is where the chain leaves its result. The kernel keeps it as `XboxHardwareInfo.BldrFlags` (`+0xE`).

Everything here is static analysis from 2026-12-01. Nothing was tried on hardware. Addresses are file offsets for bootloaders and the HV, and virtual addresses for the kernel and XAM. The binaries used are listed under [Sources](#sources).

## How the flags travel

1. **1BL.** It never touches the field. The Xenon, phat and DD1 1BL ROMs have no load or store at `+6`. The first 2BL starts with whatever its flash header holds:
   - `0x0000`: CB 1888, 1921, 5761 and 5771; SB 10375 and 14352.
   - `0x0800`: CB_A 9188, CB_A 15432 (CB_X) and DD1 S2 1838.
   - `0x0801`: CB_A 9188 mfg and CB_A 10918.
2. **CB_A → CB_B.** CB_A copies its header flags into CB_B's header (CB_A 9188 `0x838`/`0x844`).
3. **2BL entry.** Each 2BL clears `0x600` from its own flags at entry (`andc` with `0x600`, CB 1888 `0x40C`). A chain booted from NAND can't claim to be shadow-booted. S2 1838 and SB 14352 do this only on the path where `r26` is 0. Every retail CB from 1921 on also ORs in `0x20` right there. That covers CB 1921/5761/5771 and CB_B 4577/5772/6752/9188. CB 1888, SB 10375 and SB 14352 don't.
4. **2BL RAM size check.** It reads the memory-size register at `0x200_E104_0000`: a byte-swapped dword whose top 16 bits are the size in 64KB units. It sets `0x40` or `0x80` from that (CB 1888 `0x6E0`, S2 1838 `0x800`).
5. **2BL fuse and pairing checks.** These set `0x1`, `0x2`, `0x4`, `0x8` and `0x10` (CB 1888 `sub_3xxx` ends `*(cb+6) |= flags`; CB_B 9188 `0x4DCC`–`0x4FF0`). DD1 S2 1838 hard-codes `0x1C`, or `0x1D` when its pairing data is zero (`sub_1260`).
6. **2BL → 4BL.** The 2BL copies its flags into the CD/SD header before jumping (CB 1888 `*(cd+6) = *(cb+6)`; CB_B 9188 `0x5698`).
7. **4BL → HV.**
   - CD 9452:
     - `0x8C4`: `word_6 |= patch-slot bits` after the CF has run.
     - `0xE54`: `word_6 |= CD flags`.
   - CD 1888: `word_6 = CD flags`.
   - SD 12611: the same two steps at `0x8E8` and `0xE60`.
   - The 17559 and 1888 HV headers have `word_6 = 0`.
8. **HV.**
   - The HV itself can add `0x20` (`sub_75B8`) and `0x8000` (`sub_9DB0`).
   - It copies `word_6` into the HV/kernel shared page at `+0x600` (`0x2E190`, `0x2E334`).
   - It enters the kernel with `r3 = word_6` and `r4 = word_0` (the HV magic) (`0x1AF0`).
9. **Kernel.**
   - `KiInitializeKernel` stores `r3` in `XboxHardwareInfo.BldrFlags` and `r4` in `BldrMagic` (17559 `0x8015D1B4`).
   - `XeKeysLockSystemUpdate` can add `0x8000` later.
   - XAM reads the field through its `XboxHardwareInfo` import.

## Summary

| Bit | Meaning | Set by | Main readers |
| - | - | - | - |
| `0x0001` | Zero-paired (manufacturing) | 2BL when `CB[0x20:0x40]` is all zero; static in mfg CB_A | 2BL, CD 1888, SD, HV key init, HV mfg-mode check, kernel |
| `0x0002` | Secure CPU (fuse line 0 programmed) | 2BL | 2BL, HV mfg-mode check |
| `0x0004` | Console-type fuse line (line 1) fully programmed | 2BL | HV console-type check |
| `0x0008` | Lockdown fuses (line 2) match the 2BL's LDV | 2BL | HV mfg-mode check, HV version check |
| `0x0010` | CPU key fuses valid | 2BL | 2BL, CD/SD (panic `0xB6`) |
| `0x0020` | Retail KV policy: KV must carry a valid signature | Retail CB 1921+ at entry; HV for devkit fuses + KV flag | HV KV load, HV privileges |
| `0x0040` | 256MB RAM (1746 and later); 512MB in 1640 | 2BL | 1838 HVs, DD1 HV SDR1, 17559 HV init, devkit kernel Mm |
| `0x0080` | 1GB RAM (1746 and later); 128MB in 1640 | 2BL | 1838 HVs, DD1 HV SDR1, devkit kernel Mm |
| `0x0100` | Kernel debugger "lite" mode | Not found | Debug kernel `KdInitializeSystem` |
| `0x0200` | Shadow boot (chain loaded from memory) | `HvxShadowBoot` caller; cleared on NAND boot | 2BL/4BL loaders, HV init, kernel |
| `0x0400` | Recovery / media boot | Kernel media shadow boot; cleared on NAND boot | Debug kernel system root, XAM |
| `0x0800` | DD1 (1640–1838); later split CB (loaded by a CB_A) | Static in DD1 S2 header; later static in CB_A header | 1640–1838 kernels; later CB_B / SB entry only |
| `0x1000` | Booted from patch slot 1 (1746/1838: apply the flash patch) | CD/SD | Kernel, XAM, HV update saving |
| `0x2000` | Booted from patch slot 2 | CD/SD; also the 1640 NAND blob (S2 header) | Kernel, XAM, HV update saving |
| `0x4000` | The booted update may raise the LDV by one | CD/SD from CF header flag `0x4000` | HV, kernel fuse burn |
| `0x8000` | LDV fuses already match the booted update | CD/SD; HV and kernel after burning | HV LDV checks, kernel fuse burn |

## Differences across DD1, DD2 devkit and DD2 retail

Within one build, DD1 and DD2 read the flags the same way:
- The 1838 DD1 and DD2 HVs test the same bits at the same sites.
- So do the 1838 DD1 (`w1c`/`w1d`) and DD2 (`w2c`/`w2d`) kernels.

The DD1 HV also uses `0x40`/`0x80` for SDR1, with the same meaning.

The differences come from three places: what each platform's 2BL puts in the field, older builds giving a bit a different meaning, and retail builds ignoring some bits.

| Bit | DD1 | DD2 devkit | DD2 retail |
| - | - | - | - |
| `0x0002`–`0x0010` | Not fuse-derived. 1838 DD1 S2 hard-codes `0x1C` (never `0x2`); 1640 S2 sets none of them | From the fuses | From the fuses |
| `0x0020` | Never set | Not set by the SBs; the 17559 HV sets it only if KV byte `0x1A` bit 2. On an XDK HV it doesn't limit privileges | Always set by CB 1921 and later. A retail HV grants only the KV's RestrictedPrivileges, and only with it set |
| `0x0040` / `0x0080` | 1640: `0x40` = 512MB, `0x80` = 128MB. 1746/1838: `0x40` = 256MB, `0x80` = 1GB | `0x40` = 256MB, `0x80` = 1GB | Same encoding, but retail kernels (`c` builds) don't read it, and CB_B 9188 refuses less than 512MB |
| `0x0800` | "DD1": static in the DD1 S2 header, read by 1640–1838 kernels | 1838 devkit SB: clear. Later: split CB (static in CB_A) | Split CB (static in CB_A) |
| `0x1000` / `0x2000` | 1746/1838 kernels: `0x1000` = apply the single flash patch; `0x2000` unread, though the 1640 NAND blob sets it on the S2 | 2099 and later: patch slot 1 / patch slot 2 | Same |

The other bits have one meaning everywhere they're read:
- `0x1`, `0x100`, `0x200`, `0x400`, `0x4000` and `0x8000` from 1838 on.
- `0x200` and `0x400` already in 1640.

Retail kernels (`w1c`/`w2c` 1838, `c` 2099, 17559) don't read `0x40`/`0x80`, `0x400`, or the shadow-boot meaning of `0x200`. They do still read `0x200` and `0x1` to skip the boot animation (2099 `c`, 17559). The 1838 and 2099 retail kernels read `0x100` too; 17559 retail doesn't.

What some bits lead to changed between HV generations, even though their meaning didn't:
- **`0x1`.** The 1838 HVs (DD1 and DD2) only run `HvxKeysSaveBootLoader` (DD1 `0x6260`, DD2 `0x6C10`) when `0x1` is set and `0x200` is clear. The 17559 HV doesn't gate that call on it, and uses `0x1` for manufacturing mode and the CB_B key instead.
- **`0x2`.** In the 1838 HVs, `0x2` only picks the HV status when the KV fails to load: `0x4A` with it, `0x24A` without. A loaded KV gets `0x52` (or `0x25A` if KV byte `0x18` is set) either way. In the 17559 HV, a clear `0x2` puts the console in manufacturing mode (`sub_7310`).

## Bits in detail

### `0x0001`: zero-paired

**Set by.**
- The 2BL sets it when the four qwords at `CB+0x20` are all zero. That field holds the SMC hash HMAC, so it's the console's pairing data.
- It's static in the mfg CB_A header (`0x0801`), which CB_A passes on to CB_B.

**Effects in the bootloaders.**
- The 2BL skips the SMC HMAC check (`0xA2`–`0xA4`).
- CD 1888 skips the CPU-key build, the LDV check and the patch slots entirely.
- SD 12611 (`0x7D0`) and SD 17489 skip the CF pairing HMAC.
- CD 9452 doesn't test it.

**Effects in the HV (17559).**
- **`TheBigAnnoyingHvKeyFunction` `0x71DC`.** When the HV re-reads the CB chain from flash, CB_B's RC4 key is `HMAC(CB_A key, salt, CPU key)`, but the CPU key is left out when `0x1` is set.
- **`sub_7310` (manufacturing mode, called after the KV loads).** Unless HV status `0x2000` is already set, `0x1` forces HV key status `0x8` (manufacturing mode). XAM then launches `MfgBootLauncher.xex` (see [`0x0002`](#0x0002-secure-cpu)).
- **`sub_1C50`.** The 17559 minimum-version check returns early when `(flags & 0x9) == 1`.
- **`HvpKeysSaveSystemUpdate`.**
  - With `0x1`, a new update is accepted only when booted from patch slot 1 (`(flags & 0x3000) == 0x1000`). Without it, the KV must be loaded (status `0x80`).
  - The version rule changes from "strictly greater" to "equal". The KV privilege bit 1 overrides both.
  - The caller's CF block list is copied in only when `0x1` is clear.
  - The new CF's LDV is bumped only when `0x1` is clear or the fuse LDV is 0.

**Effects in the kernel (17559).**
- `AnipShouldPlayAnimation`: no boot animation.
- `XeKeysSaveSystemUpdate`: the new CF goes to the patch slot 1 address instead of slot 2 (`0x80109EAC`).

### `0x0002`: secure CPU

**Set by.** The 2BL, when fuse line 0's low 56 bits are non-zero. SoC `0x61000` bit 61 must agree, or the 2BL panics `0x9C`.

**Effects.**
- In the 2BL, a secure CPU needs a valid CPU key (`0xA1`) and the SMC HMAC.
- HV `sub_7310` stays out of manufacturing mode only if:
  - the KV is loaded and KV byte `0x18` is 0, and
  - HV status `0x2000` is set, or `0x1` is clear with `0x2` and `0x8` set.
- Otherwise the HV:
  - sets status `0x208` (`0x200 | 0x8`), or
  - sets `0x8` and clears `0x200`, when `0x2` is set, status `0x4` is clear and KV byte `0x18` is 0.

XAM's `XamIsSystemInManufacturingMode` is status `& 8`.

### `0x0004`: console-type fuse line programmed

**Set by.** The 2BL, when every byte of fuse line 1 has exactly one nibble set.

**Effects.** HV `0x7298`: if the fuse console type (`r2+0x16615`, built from line 1) is non-zero or the CB build is `0x74C` or later, then with `0x4` set, `CB+0x3B0` must equal the console type, or the HV machine-checks at `0x72B4`.

### `0x0008`: lockdown value matches the 2BL

**Set by.** The 2BL, when the number of set nibbles in fuse line 2 equals `CB+0x3B1`. A count that `CB+0x3B2` doesn't allow panics `0xA0`.

**Effects.** HV `sub_7310` (manufacturing mode, above) and `sub_1C50`.

### `0x0010`: CPU key valid

**Set by.** The 2BL, when fuse lines 3–6 decode to a key with ECD popcount 53.

**Effects.**
- 2BL: required if secure (`0xA1`) or if pairing data is present (`0xA2`).
- CD 9452 (`0x970`) and SD 12611 (`0x998`) panic `0xB6` in their CPU-key builder when it's clear.
- No HV, kernel or XAM reader.

### `0x0020`: retail KV policy (signed KV)

**Set by.**
- Every retail CB from 1921 on sets it at entry, unconditionally. CB 1888 and the devkit SBs (10375, 14352) don't.
- HV `sub_75B8` (17559 `0x764C`, in `HvpKeysInitialize`) also sets it when the fuse console type is 0 (devkit line-1 pattern) and KV byte `0x1A` (RestrictedPrivilegesFlags) has bit 2. That's the only place the HV sets it. On a retail-fused console it's set only if the 2BL set it.

**Effects in the 17559 HV.**
- **KV load.** `sub_75B8` `0x7658` and `HvpKeysSetKey` `0x7BA8` require `sub_7498(KV)` to pass when `0x20` is set. That function is a PKCS#1 check of the KV's HMAC against the signature at KV `+0x1DF8`, with the HV key at `r2+0x11318`. A KV without a valid signature is then dropped (or `HvpKeysSetKey` returns `0xC8002044`).
- **Privileges.** `sub_35B0` is the HV's privilege test. On a retail HV (header dword `0x30` bit `0x8000`), it uses the KV's RestrictedPrivileges (KV `+0x30`) only when `0x20` is set, and otherwise grants nothing. On an XDK HV it grants everything. The only caller found is `HvpKeysSaveSystemUpdate` (privilege bit 1 skips the update version rule).
- **Kernel page.** `sub_2E2F8` (via `sub_35A0`) passes KV `+0x30`, `+0x24` and `+0x28` (RestrictedPrivileges and the two policy sizes) to the kernel page (`+0x618`/`+0x620`) only when `0x20` is set. Otherwise it passes zeros. The kernel side of this wasn't traced.
- **`HvpKeysInitialize`.**
  - `0x7758`: on a retail HV with protected flag `0x16A94` bit 0, the KV is kept only if `0x20` is set and KV byte `0x19` is non-zero. That bit is set by `sub_A120` when a fuse-derived value is 2.
  - `0x77BC`: the region `0x7FFF` branch differs on `0x20`.

### `0x0040` / `0x0080`: RAM size

**Set by.** The 2BL, from `0x200_E104_0000` (size in 64KB units):

| Size | 2BL result |
| - | - |
| Below `0x1000` (256MB) | Panics (CB 1888 POST `0xAF` loop) |
| Below `0x2000` (512MB) | `0x40` |
| `0x4000` (1GB) or more | `0x80` |

CB_B 9188 and SB 14352 panic below 512MB instead of setting `0x40`.

1640 used an older encoding, where 256MB is the default:
- 1640 S2: `0x40` for `0x2000` (512MB) or more, `0x80` below `0x1000` (128MB).
- The 1640 (`wd` 42982F17) kernel: `MmHighestPhysicalPage` is `0x7FFF` with `0x80`, `0x1FFFF` with `0x40`, and `0xFFFF` otherwise, each minus 64 pages.

The current encoding starts with the 1746 kernels (DD1 and DD2).

**Effects.**
- 1838 HVs (DD1 `sub_2B50`, DD2 `sub_2AD0`) store the RAM size as 256MB for `0x40`, 1GB for `0x80`, and 512MB otherwise.
- DD1 1838 HV `0x1DB0`: SDR1 = 512MB, halved for `0x40` and doubled for `0x80`, minus 256KB.
- 1746 and 1838 kernels, `MmInitializeSystemPhase0`: `MmHighestPhysicalPage` is `0xFFFF` with `0x40`, `0x3FFFF` with `0x80`, and `0x1FFFF` otherwise. The DD1 builds subtract 64 pages (`…FFBF`).
- 17489 debug kernel `MmInitializeSystemPhase0`: `0x80` sets `MmDevkitMemoryPresent` and `MmHighestPhysicalPage = 0x3FFFF` (`0x1FFFF` otherwise).
- Retail kernels don't read either bit.
- 17559 HV `sub_22F8`, called twice from the init routine `sub_2E90` (POST `0x5B`), does nothing when `0x40` is set. Otherwise it touches the HV pages, then hashes the HV (first call) or saves cache lines (second call). Why 256MB skips it wasn't traced.

### `0x0100`: kernel debugger lite

**Effects.** 17489 debug kernel `KdInitializeSystem`: sets `KdpLiteOnly = 1`.

**Setter.** None found in the 2BLs, the CD/SD, HV 17559, or the kernel's own shadow-boot path. It probably comes from an outside `HvxShadowBoot` caller. That's unconfirmed.

### `0x0200`: shadow boot

**Set by.**
- 17489 XDK HV `HvxShadowBoot` (syscall `0x21`) ORs the caller's low 16 bits into the new SB's header (`0x302DC`).
- The debug kernel's `ExpTryToBootMediaKernel` calls `KiShadowBoot` with `0x200`, or `0x600` for media.
- Every 2BL clears it on a NAND boot.

**Effects.**
- 2BLs (CB 1888, SB 14352, S2 1838): the next stage is taken from memory rather than flash, the flash range check is skipped, and SB 14352 skips `sub_8C8`.
- SD 12611 `0x2D4`/`0xCA0`: SD 12611 tests it at both sites.
- HV 17559 `sub_3100` `0x3174`: skips `sub_3040`.
- Debug kernel `Phase1Initialization`: doesn't try to shadow-boot again.
- `AnipShouldPlayAnimation`: no boot animation unless the caller forces it.

### `0x0400`: recovery / media boot

**Set by.** The kernel's media shadow boot (with `0x200`). Every 2BL clears it on a NAND boot.

**Effects.**
- 17489 debug kernel:
  - `ExpSetSystemRoot`: the system root becomes `\Device\CdRom0`.
  - `XexpComputeImageMediaTypes`: the media type becomes `0x24` instead of `4`.
- 17559 XAM:
  - `XamIsBootingForRecovery` (`0x816E0D14`) is just this bit, and so is `CXamTitleLoader::IsMediaDetectRequired`.
  - `DetermineTitleParamsFromReason` launches `\SystemRoot\default.xex` instead of `\SystemRoot\xbupdate.xex` when it's set.

### `0x0800`: DD1 (through 1838), then split CB

The bit means two different things depending on the era.

**DD1 era (1640 to 1838).** It's static in the DD1 S2 header (1838.1 S2: `0x0800`). The DD2 1838 devkit chain's SB (SB_A 1835) has `0x0000`.
- The 1640 kernel's `ExpTryToBootMediaKernel` looks for the DD1 media kernel (`ExpMediaKernelDD1CdRom0`, then `…Flash`, then `…Hd0`) only with `0x800` set. It hands it to `HvxLoadMediaKernel` with `0x600` from CdRom0, or `0x200` otherwise.
- The 1746 and 1838 kernels' `XexpScanImageCodeSection` (both DD1 and DD2 builds, `d` and `c`) checks every `lwarx`/`ldarx` in a loaded XEX:
  - Without `0x800`, a preceding `mtmsree r13` is enough.
  - With `0x800`, only the full DD1 sequence passes: `mtmsree r13`, then `mr r8,r8`/`nop` padding, then `mr r8,r8`.
  - Any other site goes down the fix-up path (`KiIpiRelocatePageLwarx`).

**Split-CB era (CB_A builds).** It's static in the CB_A header, and CB_A passes it to CB_B.
- CB_B 9188 `0x420` and SB 14352 `0x434` wipe `0x3800` bytes of SRAM below the stack (CB_A's leftovers) when it's set.
- No kernel from 2099 on reads it, and neither does HV 17559 or XAM 17559, so it just stays set on split-CB consoles.
- The HV's own `0x800` test in `TheBigAnnoyingHvKeyFunction` reads the flash CB header, not `word_6`.

### `0x1000` / `0x2000`: patch slot

Before two patch slots existed, the 1746 and 1838 kernels read only `0x1000`: it registers the single `XexpFlashPatchDescriptor` (1746 in `ExpSetSystemRoot`, 1838 in `Phase1Initialization`). Nothing up to 1838 reads `0x2000`. The two-slot meaning below is from 2099 on.

**Set by.**
- CD 9452 `loc_618` and SD 12611 `0x828` set it after the CF's signature, pairing, slot byte and LDV checks pass:
  - `0x1000` for patch slot 1, at flash header `+0x64`.
  - `0x2000` for patch slot 2, at `+0x64` + `+0x70`.
- The 1640 NAND blob also ORs `0x2000` into the S2 header (`0x3AC`). Neither S2 tests it.

**Effects.**
- Kernel:
  - `Phase1Initialization` registers `XexpFlashPatch1Descriptor` / `Patch2Descriptor` (`*.xexp1`/`.xexp2`).
  - `HalpFlagsInitialization`: with `0x1000`, it checks a header in patch slot 2.
  - `XeKeysSaveSystemUpdate` writes the next CF into the other slot.
- HV:
  - `HvpKeysSaveSystemUpdate` gives the new CF slot byte `1` when booted from `0x1000`.
  - `HvpKeysSetKey` `0x7C14` needs one of them on a PVR above `0x710200` or a GPU above `0x58110011`.
- XAM:
  - `XamGetLanguageTypefacePatch`: the `*.xttp1`/`.xttp2` fonts.
  - `CPatchRegistration::Register`.

### `0x4000` / `0x8000`: lockdown counter (LDV) update

**Set by (CD/SD).** If the CF header has flag `0x4000`, the CD sets `0x4000`. It then accepts either of two cases:
- CF LDV (`CF+0x21C`) equals the fuse LDV: also sets `0x8000`.
- CF LDV equals fuse LDV + 1: leaves `0x8000` clear.

Without CF flag `0x4000`, the LDV must match exactly and neither bit is set.

**HV 17559.**
- `sub_3100` `0x3124`: with `0x4000` set, `0x8000` clear, and the fuse LDV (`r2+0x16620`) below the target (`r2+0x16658`), it stores fuse LDV + 1 at `r2+0x165E4`. That's the value `HvpBlowFuses` (`sub_9DB0`) burns. After burning, `sub_9DB0` sets `0x8000` in `word_6` and in the kernel page's copy.
- `sub_2B70` returns "burn pending" (`0x4000` set, `0x8000` clear, fuse LDV below the target).
- `HvpSecurityLoadSettings` `0x6B2C`, `HvpRevokeLoad` `0x2DDF4` and `sub_285D0` `0x28618` accept data stamped with fuse LDV + 1 only while `0x8000` is clear.
- `HvpKeysSaveBootLoader` `0x4970` uses fuse LDV − 1 when `0x4000` is set.

**Kernel 17559.** `XeKeysLockSystemUpdate` (`0x8010C138`): with `0x4000` set and `0x8000` clear, it calls `XeKeysUpdateSecurityFiles` and `KeBlowFuses(0x40)`, then sets `0x8000`. If the HV status has `0x8000`, it also calls `KeBlowFuses(0x10000000)`.

## Sources

- **Bootloaders.**
  - CB 1888 (`r1888_CB.c`), CB 1921/5761/5771, CB_B 4577/5772/6752/9188, CB_A 9188 and 9188 mfg.
  - SB 10375 and 14352, DD1 S2 1838, 1640 S2.
  - CD 1888 and CD 9452 (`cd/cd_9452.bin`).
  - SD 12611 and 17489.
- **HV.** 17559 (`ce_17559.bin`), DD1 1838 HV, 17489 XDK HV (shadow boot).
- **Kernel and XAM.**
  - Kernel 17559 (`xboxkrnl.17559.exe.i64`) and 17489 debug kernel (`symsrv_17489/xboxkrnld.exe`, with symbols).
  - Older kernels:
    - 1640 `wd` 42982F17.
    - 1746 `w1d`/`w2d` 42C53108/42C5310B.
    - 1838 `w1c`/`w1d`/`w2c`/`w2d` 42F7A963–42F7A968.
    - 2099 `c` 434EA699.

    These were scanned raw for `XboxHardwareInfo+0xE` accesses. The 1640, 1746 and 2099 results were cross-checked against their symbol databases.
  - XAM 17559 (`17559_xam.xex.i64`).
- **HV generations.** DD1 and DD2 1838 HVs.
- **1BL.** Phat 1BL, DD1 1BL

Hex-Rays treats `word_6` as a constant in the 17559 HV database and drops most of these tests, so the HV findings come from the disassembly.

## Open questions

- Who sets `0x100`.
- What the 17559 HV's `0x40` skip in `sub_22F8` protects.
- Whether the kernel uses the KV privilege and policy values that `0x20` gates.
