# ============================================================================
#	Load the system files, their patches, bootanim.xex and launch.xex from the HDD
#
# There's no fallback to flash. The kernel doesn't check xam.xex's version any
# more, so using another version's files from flash would crash. If the folder
# is missing, xam.xex fails to load and the console shows E79.
#
# launch.xex uses \SystemRoot, see its path in khv_17559.S
# The system settings are optional, see settings_hdd.S
# ============================================================================
.set HvxPostOutput, 0x80061000
.set SataDiskInitialize, 0x8015DB18
.set ExpPowerModeInitialize, 0x80061010
.set HalInitializePowerLossRecovery, 0x80069BA8

# the folder on the HDD
.macro ROOT_FOLDER
	.ascii "\\Device\\Harddisk0\\Partition1\\Filesystems\\17559"
.endm

.set RootPatch, 0x80166C40
.set RootPatchSlash, RootPatch+8
.set BootAnimPath, RootPatch+0x10
.set StartHdd, 0x80166CC0

# empty space after the kernel's code
KMAKEPATCH 0x80166C40
0:
	.set strLen,  (2f - 1f)

	# RootPatch: only the folder part of the string
	.word strLen    #//length
	.word strLen+1  #//maxlength
	.long BootAnimPath #//ptr to string

	# RootPatchSlash: the same, with the \ after it
	.word strLen+1  #//length
	.word strLen+2  #//maxlength
	.long BootAnimPath #//ptr to string

1:
	ROOT_FOLDER
2:
	.string "\\bootanim.xex"
	.align 2
9:

# Phase1Initialization: use our string instead of \Device\Flash
KMAKEPATCH 0x800612D0
0:
	lis  %r11, RootPatch@h
	ori  %r4, %r11, RootPatch@l
9:

# Phase1Initialization: start the HDD before anything reads the settings.
# HalInitializePowerLossRecovery reads the first one. ExpPowerModeInitialize has
# to come before the HDD starts, as it pauses every driver that's running.
KMAKEPATCH 0x800611EC
0:
	KMAKEBRANCHL ExpPowerModeInitialize
	KMAKEBRANCH StartHdd
9:

KMAKEPATCH StartHdd
0:
	li %r3, 0x73
	KMAKEBRANCHL HvxPostOutput
	KMAKEBRANCHL SataDiskInitialize
	KMAKEBRANCHL HalInitializePowerLossRecovery
	KMAKEBRANCH 0x800611F4
9:

# Phase1Initialization: don't start the HDD again, here for USB charging and
# below after the boot animation
KMAKEPATCH 0x80061248
0:
	nop
9:

KMAKEPATCH 0x800612B0
0:
	nop
9:

# AniStartBootAnimation: use our path to bootanim.xex
KMAKEPATCH 0x8006174C
0:
	lis %r11, BootAnimPath@ha
9:

KMAKEPATCH 0x80061758
0:
	addi %r3, %r11, BootAnimPath@l
9:

# ============================================================================
#	Load .xexp1 patches from the HDD
#
# The kernel only does this when the patch slot 1 flag is set, see the flag
# fixer in khv_17559.S
# ============================================================================

# XexpFlashPatch1Descriptor: patch files in our folder, not \Device\Flash
KMAKEPATCH 0x80170018
0:
	.word strLen    #//length
	.word strLen+1  #//maxlength
	.long BootAnimPath #//ptr to string
9:

# XexpSelectPatch: change where to look for the patch
KMAKEPATCH 0x8007DA90
0:
	KMAKEBRANCHL 0x80060FA0
9:

# XAM also looks in \Device\Flash for the aac and nomni patches, so check for
# it here to catch them all. aac's path ends with a \, the others don't.
KMAKEPATCH 0x80060FA0
0:
	addi %r4, %r31, 0x10  # unmodified
	lhz %r9, 0(%r4)       # length
	cmplwi cr6, %r9, 0xD
	bltlr cr6
	cmplwi cr6, %r9, 0xE
	bgtlr cr6

	lwz %r8, 4(%r4)
	lhz %r8, 8(%r8)       # after \Device\
	cmplwi cr6, %r8, 0x466C  # "Fl"
	bnelr cr6

	lis %r4, RootPatch@h
	ori %r4, %r4, RootPatch@l
	cmplwi cr6, %r9, 0xD
	beqlr cr6
	addi %r4, %r4, RootPatchSlash-RootPatch
	blr
9:
