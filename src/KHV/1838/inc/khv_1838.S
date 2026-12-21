# Fuck if I know if this is accurate :)

.include "macros.S"

# Start of the syscall table. This is where the address of the real HvxGetVersions (Syscall0) function is found
.set Syscall_Table, 0x1434

# Real HV Functions
.set HV_HvxGetVersions, 0x29A0
.set HV_memcpy, 0xEFF0
.set HV_XeCryptAesKey, 0xB938
.set HV_HvpGetFlashBaseAddress, 0x2870
.set HV_HvpFlashCopy, 0x28F0
.set HV_HvxPostOutput, 0x26C4

# Functions within the patches, some of these change depending on what
# features are enabled.
.set HV_FlagFixer, 0xFA00
.set FixFusesAddr, 0xFAD4
.set HV_PP_Syscall0, 0xFB00

.set HV_setmemprot, 0x15D4

#============================================================================
#   Patches for Hypervisor 1838.0
#============================================================================

#============================================================================
#  HDD filesystem redirection
#============================================================================
.ifdef hdd
.include "sysroot_hdd.S"
.endif

#============================================================================
# Enable Shadowboot patch out the signature check
#============================================================================
MAKEPATCH 0x273C
0:
   nop
9: 

MAKEPATCH 0x2740
0:
   nop
9: 

MAKEPATCH 0x2754
0:
   nop
9: 

MAKEPATCH 0x2764
0:
   nop
9: 

MAKEPATCH 0x27A4
0:
   nop
9: 

MAKEPATCH 0x2D70
0:
   li %r3, 1
9: 

#============================================================================
# Patch XeCryptBnQwBeSigVerify to return "true" instead of "false" when a
# signature check fails
#============================================================================
MAKEPATCH 0xB76C
0:
  li %r3, 1
9:

# ============================================================================
# Disable fuse blowing in the HV
# ============================================================================
MAKEPATCH 0x00006328
0:
   li %r3, 1
   blr
9:

# ============================================================================
#	HvxResolveImports
#	Bypass STATUS_REVISION_MISMATCH - C0000059
# ============================================================================
# 00 02 AA 80 00 00 00 01 60 00 00 00
MAKEPATCH 0x000049E0
0:
   nop
9:

# ============================================================================
#	HvxResolveImports
#	Bypass STATUS_REVISION_MISMATCH - C0000059
# ============================================================================
# 00 02 AA 8C 00 00 00 01 60 00 00 00
MAKEPATCH 0x000049EC
0:
   nop
9:

# VFuse patches for 17489/21256.18
#============================================================================
#   Setup Fuse Row Pointer to point at Virtual Fuses
#   Change Increment and Range Check of Fuse Row Pointer
#============================================================================
MAKEPATCH 0x29DC
0:
    bla     FixFusesAddr
9:

MAKEPATCH 0x29F0
0:
    addi    %r11, %r11, 0x0001
    cmplwi  %cr6, %r11, 0x000c
9:

MAKEPATCH 0x00005B00
0:
   bla FixFusesAddr
9:

MAKEPATCH 0x00005B30
0:
   addi %r11, %r11, 1
   cmplwi cr6, %r11, 0xc
9:

MAKEPATCH 0x00005C70
0:
   bla FixFusesAddr
9:

MAKEPATCH 0x00005CA0
0:
   addi %r11, %r11, 1
   cmplwi cr6, %r11, 0xc
9:

MAKEPATCH 0x00005D14
0:
   bla FixFusesAddr
9:

MAKEPATCH 0x00005D44
0:
   addi %r11, %r11, 1
   cmplwi cr6, %r11, 0xc
9:

MAKEPATCH 0x00006008
0:
   bla FixFusesAddr
9:

MAKEPATCH 0x00006038
0:
   addi %r11, %r11, 1
   cmplwi cr6, %r11, 0xc
9:

MAKEPATCH 0x0000614C
0:
   bla FixFusesAddr
9:

MAKEPATCH 0x00006178
0:
   addi %r11, %r11, 1
   sldi %r9, %r9, 3
   cmplwi cr6, %r11, 0xc
9:

# ============================================================================
#	Branch to HV flag fixer function
# ============================================================================
MAKEPATCH 0x00001CF0
0:
   bla HV_FlagFixer
9:

# ============================================================================
#	HV Flag Fixer branched from 0x1CF0
# ============================================================================
MAKEPATCH HV_FlagFixer
0:
   mflr %r8
   lhz %r3, 6(0)
   li %r4, 0x21
   andc %r3, %r3, %r4
   sth %r3, 6(0)

   # Load the virtual fuses from NAND

   bla HV_HvpGetFlashBaseAddress

.ifdef consoletype_jtag
   # JTAGs use virtual fuses too!
   # They're always at address 0x95000, don't need to
   # do any patch slot size/count calculations 
   oris %r4, %r3, 9
   ori %r4, %r4, 0x5000
   nop
   nop
.else
   # 0x64 (patch slot address) 0x70 (patch slot size)
   # let us calculate the location of the vfuses
   lwz %r4, 0x64(%r3)
   lwz %r5, 0x70(%r3)

   # XeBuild puts the virtual fuses at the beginning of
   # the second patch slot, comment this out if you use the 1st
   add %r3, %r3, %r4
   add %r4, %r3, %r5
.endif

   lis %r3, 1
   # 0x60 bytes, 0xC 64bit vals to copy
   subi %r3, %r3, 0x60
   li %r5, 0xc
   MAKEBRANCHL HV_HvpFlashCopy

   li %r3, '!'
   bl PrintChar
   li %r3, '\n'
   bl PrintChar

   # Do what we patched
   li %r3, 0x200

   # Restore the link register
   mtlr %r8

   # Branch back to where we came from
   bla 0x1CF4

PrintChar:
   lis %r4, -0x8000
   ori %r4, %r4, 0x200
   sldi %r4, %r4, 0x20
   oris %r4, %r4, 0xea00
   slwi %r3, %r3, 0x18
   stw %r3, 0x1014(%r4)
   sync
   isync

charwait:
   lwz %r3, 0x1018(%r4)
   rlwinm. %r3, %r3, 0, 6, 6
   beq charwait
   blr
9:

# ============================================================================
# FixFusesAddr
# ============================================================================
MAKEPATCH FixFusesAddr
0:
   lis %r3, 1
   addi %r3, %r3, -0x60
   blr
9:

# ============================================================================
# Syscall 0 Backdoor (FreeBoot, RGL, etc.)
#
# This is a version of the standard syscall 0 backdoor that removes the
# memory protection toggles, since they're no longer needed.
#
#;// HvxExecute  Params( 0x72627472, 4, (QWORD)srcAddr, (QWORD)destAddr, (QWORD) lenInBytes)  will jump to destAddr after memcpy
#;// MemCpy      Params( 0x72627472, 5, (QWORD)srcAddr, (QWORD)destAddr, (QWORD) lenInBytes)
# ============================================================================
MAKEPATCH HV_PP_Syscall0
0:
   lis %r11, 0x7262                  # Freeboot syscall key - 0x72627472 "rbtr" 1st half
   ori %r11, %r11, 0x7472            # 2nd half

   cmplw cr6, %r3, %r11             # Check for the magic key 0x72627472
   beq cr6, checkOpType             # Branch to checkOpType if matches - 0xb578
   ba HV_HvxGetVersions             # If not, branch back to the real HvxGetVersions

checkOpType:
   cmplwi cr6, %r4, 4               # Check for 4 aka hvxExecute
   bgt cr6, doMemCpy                # If it's greter than 4 it must be MemCpy         
   beq cr6, hvxExecuteCode          # If it matches then it's hvxExecute
   li %r3, 1                        # Otherwise, just return 1. The memory protection patches do nothing.
   blr

hvxExecuteCode:
   # Thanks to grimdoomer for sharing the source for this patch!
   # Another bonus from the PP softmod, hopefully i don't break xbg again ;)

   # The original patch for the "hvxExecuteCode" bit of the syscall 0
   # backdoor had a bug in it such that we'd never restore the stack
   # and link register, so running an HV blob would never return properly.
   # Booting XeLL, this doesn't matter, so nobody really noticed.

   # This patch doesn't stow anything on the stack or touch the link register,
   # so HV blobs that return won't have any issues doing so.
   # imo it's cleaner doing this than fixing the accidental blr in the original

   # Save the shell code address for later.
   mr		%r3, %r5

   # Copy data.
   mtctr	%r7

   # Copy dest = r5, src = r6, cnt = r7
lcopyloop:
   lwz		%r4, 0(%r6)
   stw		%r4, 0(%r5)
   dcbst	%r0, %r5
   icbi	%r0, %r5

   addi	%r5, %r5, 4
   addi	%r6, %r6, 4
   bdnz	lcopyloop

   # Sync to other processors (not really needed).
   sync	0
   isync

   # Jump to shell code.
   mtctr	%r3
   bctr

doMemCpy:
   cmplwi cr6, %r4, 5
   bne cr6, returnTwo   # Branch to returnTwo
   mr %r3, %r6
   mr %r4, %r5
   mr %r5, %r7
   ba HV_memcpy         # Branch to the HV MemCpy function

returnTwo:
   li %r3, 2
   blr
9:

# ============================================================================
# Set the address of the syscall 0 backdoor in the syscall table
# ============================================================================
MAKEPATCH Syscall_Table
0:
   .long HV_PP_Syscall0
9:

# ============================================================================
# These patches modify the common instruction/data storage interrupt handler
# routines to make all image memory RWX and all heap memory executable. This
# is an improved version of the old patch which now honors page protections
# on heap memory allowing this patch to be enabled at all times even when the
# back compat emulator is running.
#
# Thanks to grimdoomer for providing these!
# ============================================================================
MAKEPATCH 0x00001288
0:
   andi.    %r4, %r4, 0xA        # PTE & (V-D-) = clear NoExecute and ReadOnly
9:

MAKEPATCH 0x0000105C
0:
   andi.    %r4, %r4, 0xA        # PTE & (V-D-) = clear NoExecute and ReadOnly
9:

MAKEPATCH 0x00001078
0:
   andi.    %r4, %r4, 0xA        # PTE & (V-D-) = clear NoExecute and ReadOnly
9:

# ============================================================================
#	HvxKeysRsaPrvCrypt - Allow access to all XeKeys properties
# ============================================================================
# 00 00 81 3C 00 00 00 01 48 00 00 30
MAKEPATCH 0x000076B4
0:
   MAKEBRANCH 0x76D8
9:

# ============================================================================
# 	HvxCreateImageMapping HV XEX region check 
# ============================================================================
# 00 02 CD D8 00 00 00 01 60 00 00 00
MAKEPATCH 0x00003B30
0:
   b 0x10
9:

# 1838... for a JTAG????
.ifdef consoletype_jtag

.set HV_StartProcPatchAddr, 0xFC00

# ============================================================================
# For JTAGs only, we need to patch HvxStartupProcessors
#
# The following patch replaces (addis r4, r3, -3) with a branch to our custom
# function, the custom function will then branch back to the instruction
# after what we replaced
# ============================================================================
MAKEPATCH HV_StartProcPatchAddr
0:
   lis %r4, -0x8000
   sldi %r4, %r4, 0x20
   oris %r4, %r4, 0x100
   ori %r4, %r4, 0x3080
   ba 0x2214
9:

MAKEPATCH 0x2210
0:
   ba HV_StartProcPatchAddr
9:

.endif

#
# Kernel Patches
#

#=============================================================================
# Patch within XexpLoadXexHeaders to skip media type check
#=============================================================================
KMAKEPATCH 0x800766A0
0:
   b 0x10
9:

#=============================================================================
# Patches branch to RtlImageXexHeaderString within XexpLoadFile
#=============================================================================
KMAKEPATCH 0x80076918
0:
   li %r3, 0
9:

#=============================================================================
# Patch within XexpLoadFile
#=============================================================================
KMAKEPATCH 0x80076980
0:
   li %r11, 0
9:

#=============================================================================
# Patches XexpVerifyMinimumVersion
#=============================================================================
KMAKEPATCH 0x80077928
0:
   li %r3, 0
   blr
9:

#=============================================================================
# Patches XeKeysVerifyRSASignature to always return "verified"
#=============================================================================
KMAKEPATCH 0x800BD138
0:
   li %r3, 1
   blr
9:

#=============================================================================
# Patches XeKeysConsoleSignatureVerification
#=============================================================================
#KMAKEPATCH 0x800BD018
#0:
#   cmplwi cr6, %r5, 0
#   li %r3, 1
#   beq cr6, 0x8 # Original patch decompiled as 0x10bf30
#   stw %r3, 0(%r5)
#   blr
#9:

#=============================================================================
# Patches XeCryptBnQwBeSigVerify
#=============================================================================
KMAKEPATCH 0x800C1AE0
0:
   li %r3, 1
   blr
9:

#=============================================================================
# usbdsec patch
#
# Fun fact, 1838 does not have a UsbdIsDeviceAuthenticated function
#=============================================================================
.set WgcAddDevice_bne, 0x800D91DC
.set WgcAddDevice_BranchLocation, 0x4
.set WgcBindToUserNop, 0x800D8668

KMAKEPATCH WgcAddDevice_bne
0:
   b WgcAddDevice_BranchLocation
9:

KMAKEPATCH WgcBindToUserNop
0:
   nop
9:
