# Fuck if I know if this is accurate :)

.include "macros.S"

# Start of the syscall table. This is where the address of the real HvxGetVersions (Syscall0) function is found
.set Syscall_Table, 0x13D8

# Real HV Functions
.set HV_HvxGetVersions,0x20c0
.set HV_memcpy, 0xE5F0
.set HV_XeCryptAesKey, 0xA3B8
.set HV_HvpGetFlashBaseAddress, 0xb2c
.set HV_HvpFlashCopy, 0x788

# Functions within the patches, some of these change depending on what
# features are enabled.

.set HV_FlagFixer, 0xFA00
.set FixFusesAddr, 0xFAD4
.set HV_setmemprot, 0x1580
.set HV_PP_Syscall0, 0xFB00
.set HV_DevkitXexKeyCheck, 0x1620

# Patches HvxStartupProcessors for JTAGs
.set HV_StartProcPatchAddr, 0xFC00

# ============================================================================
#	Branch to HV flag fixer function
# ============================================================================
MAKEPATCH 0x00001C24
0:
   bla HV_FlagFixer
9:


# ============================================================================
# HvFixKeys patch
# ============================================================================
# pbkey xex2key make transform key 81300D49C232F145
MAKEPATCH 0x00000018
0:
   .long 0x81300D49
   .long 0xC232F145
9:

# Disable copying transform key from SoC
MAKEPATCH 0x00002348
0:
   nop
9:

# ============================================================================
# Vfuse patches for the HV
# ============================================================================
MAKEPATCH 0x00002108
0:
   bla FixFusesAddr
9:

MAKEPATCH 0x0000211C
0:
   addi %r11, %r11, 1
   cmplwi cr6, %r11, 0xc
9:

MAKEPATCH 0x00005550
0:
   bla FixFusesAddr
9:

MAKEPATCH 0x00005580
0:
   addi %r11, %r11, 1
   cmplwi cr6, %r11, 0xc
9:

MAKEPATCH 0x000056C0
0:
   bla FixFusesAddr
9:

MAKEPATCH 0x000056F0
0:
   addi %r11, %r11, 1
   cmplwi cr6, %r11, 0xc
9:

MAKEPATCH 0x000057D8
0:
   bla FixFusesAddr
9:

MAKEPATCH 0x00005808
0:
   addi %r11, %r11, 1
   cmplwi cr6, %r11, 0xc
9:

MAKEPATCH 0x00005A40
0:
   bla FixFusesAddr
9:

MAKEPATCH 0x00005A70
0:
   addi %r11, %r11, 1
   cmplwi cr6, %r11, 0xc
9:

MAKEPATCH 0x00005B64
0:
   bla FixFusesAddr
9:

MAKEPATCH 0x00005B90
0:
   addi %r11, %r11, 1
   sldi %r9, %r9, 3
   cmplwi cr6, %r11, 0xc
9:
# ============================================================================
# End vfuse patches
# ============================================================================

# ============================================================================
#	Devkit XEX2 AES key
# ============================================================================
# 00 00 00 F0 00 00 00 04 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
MAKEPATCH 0xF0
0:
   .long 0
   .long 0
   .long 0
   .long 0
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
MAKEPATCH 0x0000124C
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
# 	Disable fuse blowing ???
#  Looks like this is actually HvxLockL2...
# ============================================================================
# 00 00 A5 60 00 00 00 02 38 60 00 01 4E 80 00 20
MAKEPATCH 0x00005CE8
0:
   li %r3, 1
   blr
9:

# ============================================================================
#	HvxLoadImageData - nop's out a sig check?
# ============================================================================
# 00 02 A3 0C 00 00 00 02 60 00 00 00 60 00 00 00
MAKEPATCH 0x00003CBC
0:
   nop
   nop
9:

# ============================================================================
#	HvxResolveImports
#	Bypass STATUS_REVISION_MISMATCH - C0000059
# ============================================================================
# 00 02 AA 80 00 00 00 01 60 00 00 00
MAKEPATCH 0x00004368
0:
   nop
9:

# ============================================================================
#	HvxResolveImports
#	Bypass STATUS_REVISION_MISMATCH - C0000059
# ============================================================================
# 00 02 AA 8C 00 00 00 01 60 00 00 00
MAKEPATCH 0x00004374
0:
   nop
9:

# ============================================================================
#	HV Flag Fixer branched from 0x1C24
# ============================================================================
MAKEPATCH HV_FlagFixer
0:
   mflr %r8
   lhz %r3, 6(0)
   li %r4, 0x21
   andc %r3, %r3, %r4
   ori %r3, %r3, 0x1e
   sth %r3, 6(0)

   # Load the virtual fuses from NAND
   bla HV_HvpGetFlashBaseAddress

.ifdef jtag_vfuses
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
   bla HV_HvpFlashCopy

   li %r3, '!'
   bl PrintChar
   li %r3, '\n'
   bl PrintChar

   # Do what we patched
   li %r3, 0x200

   # Restore the link register
   mtlr %r8

   # Branch back to where we came from
   ba 0x1C28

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
# FreeBoot syscall 0 backdoor
# ============================================================================
MAKEPATCH HV_PP_Syscall0
0:
   lis %r11, 0x7262                  # Freeboot syscall key - 0x72627472 "rbtr" 1st half
   ori %r11, %r11, 0x7472            # 2nd half

   cmplw cr6, %r3, %r11             # Check for the magic key 0x72627472
   beq cr6, checkOpType             # Branch to checkOpType if matches - 0xb578
   ba HV_HvxGetVersions             # If not, branch back to the real HvxGetVersions

checkOpType:
   cmplwi cr6, %r4, 4                # Check for 4 aka hvxExecute
   bgt cr6, doMemCpy                # If it's greter than 4 it must be MemCpy         
   beq cr6, hvxExecuteCode          # If it matches then it's hvxExecute
   li %r3, 1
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

.ifdef jtag_vfuses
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
   ba 0x203C
9:

MAKEPATCH 0x2038
0:
   ba HV_StartProcPatchAddr
9:
.endif


# ============================================================================
#	HvxKeysRsaPrvCrypt - Allow access to all XeKeys properties
# ============================================================================
# 00 00 81 3C 00 00 00 01 48 00 00 30
MAKEPATCH 0x0000707C
0:
   b 0x30
9:

# ============================================================================
#	HvpCompareXGD2MediaID - Always return true
# ============================================================================
# 00 02 4D 58 00 00 00 02 38 60 00 01 4E 80 00 20
MAKEPATCH 0x00008AF8
0:
   li %r3, 1
   blr
9:

# ============================================================================
# Bypasses C0000221 STATUS_IMAGE_CHECSUM_MISMATCH in HvxCreateImageMapping
#
# All this patch does is allow for devkit signed xex files
# as a fallback if the call to XeCryptBnQwBeSigVerify fails (rc = 0).
#
# To allow for unsigned retail xex support on retail kernels, launch.xex hooks
# XexpLoadImage and XexpVerifyImageHeaders and pokes the instruction in the
# HV to change the fallback decryption key
#
# (this is exactly what DashLaunch does on regular kernels)
#
# If the patches are changed, 
#
# ============================================================================

# ============================================================================
# Rather than saving registers r21-r31 on the stack, we'll save r20 as well
# and will use r20 to persist the result of the XeCryptBnQwBeSigVerify call
# ============================================================================
MAKEPATCH 0x30AC
0:
   MAKEBRANCHL 0xE518
9:

# ============================================================================
# We've got to restore r20 - r31 as well
# ============================================================================
MAKEPATCH 0x3648
0:
   MAKEBRANCHL 0xE568
9:

# ============================================================================
# Save the return value of XeCryptBnQwBeSigVerify and then skip the branch
# to the code that sets STATUS_IMAGE_CHECKSUM_MISMATCH - C0000221
# ============================================================================
MAKEPATCH 0x000031C8
0:
   mr %r20, %r3
   b 0x10
9:

# ============================================================================
# Replace the "li r4, 0x54" at 0x35A0 with a branch to a function
# that will check the value in r20 set the devkit XEX key as needed
# ============================================================================
MAKEPATCH 0x000035A0
0:
   MAKEBRANCH HV_DevkitXexKeyCheck
9:

MAKEPATCH HV_DevkitXexKeyCheck
0:
   li %r4, 0x54
   cmpwi cr6, %r20, 0   # Check if the result from XeCryptBnQwBeSigVerify was 0
   bne cr6, done
   li %r4, 0xF0         # If it was zero, set the address of the devkit xex key
                        # This instruction is the DWORD at 0x162C, if the code
                        # is modified, launch.xex must be updated!
done:
   MAKEBRANCH 0x35A4   # the next instruction that would have run
9:

# ============================================================================
# 	HvxCreateImageMapping HV XEX region check 
# ============================================================================
# 00 02 CD D8 00 00 00 01 60 00 00 00
MAKEPATCH 0x00003308
0:
   b 0x10
9:

# 
# Kernel Patches
#

#=============================================================================
# Patch within XexpLoadXexHeaders to skip media type check
#=============================================================================
KMAKEPATCH 0x800638D0
0:
   b 0x10
9:

#=============================================================================
# Patches branch to RtlImageXexHeaderString within XexpLoadFile
#=============================================================================
KMAKEPATCH 0x80063B28
0:
   li %r3, 0
9:

#=============================================================================
# Patch within XexpLoadFile
#=============================================================================
KMAKEPATCH 0x80063B90
0:
   li %r11, 0
9:

#=============================================================================
# Patches XexpVerifyMinimumVersion
#=============================================================================
KMAKEPATCH 0x80064A90
0:
   li %r3, 0
   blr
9:

#=============================================================================
# Patches XeKeysVerifyRSASignature to always return "verified"
#=============================================================================
KMAKEPATCH 0x800BC210
0:
   li %r3, 1
   blr
9:

#=============================================================================
# Patches XeKeysConsoleSignatureVerification
#=============================================================================
KMAKEPATCH 0x800BC0D8
0:
   cmplwi cr6, %r5, 0
   li %r3, 1
   beq cr6, 0x8 # Original patch decompiled as 0x10bf30
   stw %r3, 0(%r5)
   blr
9:

#=============================================================================
# Patches XeCryptBnQwBeSigVerify
#=============================================================================
KMAKEPATCH 0x800C0690
0:
   li %r3, 1
   blr
9:

#=============================================================================
# Patches SataDiskAuthenticateDevice
#
# Regular FreeBoot would have done the following at 0x800DD7C0
#     li %r3, 1
#     blr
#
# However, that breaks compat with FATXPlorer formatted drives with a SS and
# "extra space"... this patch does full auth for retail for such drives but
# still allows generic drives by patching the error path to return TRUE
#============================================================================

#============================================================================
# Patch error handler in SataDiskAuthenticateDevice to return TRUE instead
# of FALSE
#============================================================================
KMAKEPATCH 0x800DD964
0:
   li %r3, 1
9:

#============================================================================
# Rather than calling VdDisplayFatalError to display an E69 (hehehehe),
# jump to the error handler in SataDiskAuthenticateDevice
#============================================================================
KMAKEPATCH 0x800DD808
0:
   KMAKEBRANCH 0x800DD964
9:

#============================================================================
# Patch the call to XeCryptBnDwLePkcs1Verify to always return SUCCESS
# when verifying the security sector
#============================================================================
KMAKEPATCH 0x800DD914
0:
   li %r3, 1
9:


#============================================================================
# Patch FatxProcessBootSector to ignore sector size limit, allowing drives
# up to 2TB to function properly (Thanks @Eaton!)
#============================================================================
KMAKEPATCH 0x80080744
0:
   # Check if sectors per cluster is a power of 2.
   # Now, there will be no cluster size limit, but
   # it's probably best to not make it too big...
   cmplwi cr6, %r11, 0
   KMAKEBEQCR6 0x800806F0
   addi %r3, %r11, -1
   and. %r3, %r3, %r11
   KMAKEBEQ 0x80080788
   KMAKEBRANCH 0x800806F0
9:

#============================================================================
# During Phase1 initialization, after we've loaded xam.xex, branch to free
# space so we can load launch.xex. This is a bit simpler of a function
# compared to what 17559 does... this is closer to what RGLoader does.
#
# We've patched out XeKeysConsoleSignatureVerification, so address 0x800BC0EC
# to address 0x800BC208 is effectively free for our use.
#============================================================================
.set Phase1PatchAddress, 0x80050C34
.set XeKeysFreeSpace, 0x800BC0EC
.set XexLoadImage, 0x80065A18

# Phase1PatchAddress
KMAKEPATCH 0x80050C34
0:
   # Jump to the code after the string for the launch.xex path
   KMAKEBRANCH (XeKeysFreeSpace + 0x1C)
9:

KMAKEPATCH XeKeysFreeSpace
0:
   #
   # \\Device\\Flash\\launch.xex
   #
   .long 0x5C446576    
   .long 0x6963655C    
   .long 0x466C6173    
   .long 0x685C6C61    
   .long 0x756E6368    
   .long 0x2E786578
   .long 0

   # Load launch.xex
   lis %r11, XeKeysFreeSpace@h
   ori %r3, %r11, XeKeysFreeSpace@l
	lis %r5, 0               # Set r5 (MinimumVersion)
	li %r4, 0               # Set r4 (ModuleTypeFlags) - 1st half
	ori %r4, %r4, 8         # Set r4 (ModuleTypeFlags) - 2nd half
	li %r6, 0                # Set r6 (pHandle)
   KMAKEBRANCHL XexLoadImage

   # Optional: If we fail to load launch.xex,
   # branch back to the bit of code that throws an E79
   # (Failure to load xam.xex)
   cmpwi %r3, 0
   bge 0x8
   KMAKEBRANCH (Phase1PatchAddress - 0xC)

   # Do the instruction that the Phase1Initialization patch replaced
   # then branch back to the last instruction of Phase1Initialization
   li %r3, 0
   KMAKEBRANCH (Phase1PatchAddress + 0x4)
9:

.ifdef patch_gpu
#============================================================================
# Patch VdpOneTimeDeviceInitialize to bypass E78
#============================================================================
KMAKEPATCH 0x800DE6A8
0:
    b +0x10
9:

#============================================================================
# Patch VdGetGraphicsAsicID to always return 0x11
#============================================================================
KMAKEPATCH 0x800919EC
0:
   li %r3, 0x11
9:

#============================================================================
# Patch VdInitializeEdram to jump to a function that sets edram timing,
# otherwise graphics will look screwy
#============================================================================
KMAKEPATCH 0x80098688
0:
   KMAKEBRANCH 0x800BC13C
9:

#============================================================================
# We've got some more space inside XeKeysConsoleSignatureVerification, use it
# for the EDRAM timing patch
#============================================================================
.set VdDisplayFatalError, 0x80092030
KMAKEPATCH 0x800BC13C
0:
   # Load the actual ASIC ID from RAM
   lis %r4, -0x7FF1
   lwz %r3, 0x41AC(%r4)

   # Check for Y1 (ASIC ID 0x11)
   cmplwi cr6, %r3, 0x11
   bne cr6, not_a_y1

   # Y1 edram timing = 0x1A
   li %r10, 0x1A
   KMAKEBRANCH 0x8009868C

not_a_y1:
   # We're running something *other* than a Y1.
   # The upper 16 bits will contain the Xenos ID
   srwi %r3, %r3, 16

   # Check for Rhea (Xenos ID 0x5821)
   cmplwi cr6, %r3, 0x5821
   bne cr6, check_gunga

   # It's a rhea GPU, set the edram timing and jump back
   li %r10, 0x1E
   KMAKEBRANCH 0x8009868C

check_gunga:
   # Check for Gunga (Xenos ID 0x5831)
   cmplwi cr6, %r3, 0x5831

   # If it's not a Rhea, and not a Gunga, we're kind of fucked.
   # It's probably a slim which is unsupported so throw an E78
   bne cr6, throw_e78

   # Zeus/Kronos timing
   li %r10, 0x15
   KMAKEBRANCH 0x8009868C

throw_e78:
   lis %r3, 1
   ori %r3, %r3, 0x244E
   KMAKEBRANCHL VdDisplayFatalError
9:

#============================================================================
# Patch the 1888 kernel to store the entire ASIC id in the bytes we've got,
# similar to what later kernels that actually support Rhea/Gunga do.
# This is also in some leftover bytes from XeKeysConsoleSignatureVerification
#============================================================================
KMAKEPATCH 0x800DE60C
0:
   KMAKEBRANCH 0x800BC1C0
9:

KMAKEPATCH 0x800BC1C0
0:
   addi %r9, %r1, 0x52
   lhbrx %r10, 0, %r9
   clrlwi %r10, %r10, 16

   # When later kernels detect a Y1, they'll skip ORing the Xenos ID
   cmplwi cr6, %r10, 0x5811
   beq cr6, its_a_y1

   slwi %r10, %r10, 16
   or %r11, %r10, %r11

its_a_y1:
   stw %r11, 0x41AC(%r28)
   KMAKEBRANCH 0x800DE610
9:

#============================================================================
# Patch VdInitializeEdram... i don't remember what this does exactly LOL
#============================================================================
KMAKEPATCH 0x800986D0
0:
   li %r4, 0x31
9:

KMAKEPATCH 0x80098718
0:
   li %r4, 0x31
9:

.endif

#============================================================================
# usbdsec patch by @InvoxiPlayGames that allows for 3rd party Xinput devices
#============================================================================

# patches UsbdIsDeviceAuthenticated to report all devices as authenticated
KMAKEPATCH 0x800A0A08
0:
   li %r3, 1
   blr
9:

# patches inside WgcAddDevice to allow for more leniency on the interface descriptor
KMAKEPATCH 0x800B862C
0:
   b 0x4
9:

# done with patch section


#============================================================================
.long 0xFFFFFFFF
.end
#============================================================================


