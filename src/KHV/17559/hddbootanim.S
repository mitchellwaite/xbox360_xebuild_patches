.include "macros.S"

# Patches the kernel to initialize the hard drive, then try to load the boot animation from the hard drive reboot
# If it fails, the boot animation is loaded from flash as a backup
# Based on the code from https://github.com/GoobyCorp/Xbox-360-Crypto/blob/master/Patches/remap_bootanim_17559.S

.set HvxPostOutput, 0x80061000
.set AniStartBootAnimation, 0x80061730
.set SataDiskInitialize, 0x8015DB18
.set SataCdRomInitialize, 0x8015D678
.set XexLoadImage, 0x8007D7C0

# new bootanim path
KMAKEPATCH 0x80166C00
0:
    .string "\\Device\\Harddisk0\\Partition1\\bootanim.xex\0"
    .align 2
9:

# Initialize SATA before bootanim
KMAKEPATCH 0x80061298
0:
	# output POST code 0x73
	li %r3, 0x73
	KMAKEBRANCHL HvxPostOutput
	# init HDD before bootanim
	KMAKEBRANCHL SataDiskInitialize
	# init DVD after bootanim
	KMAKEBRANCHL SataCdRomInitialize
	# output POST code 0x72
	li %r3, 0x72
	KMAKEBRANCHL HvxPostOutput
	# start the boot animation
	li %r3, 0
	KMAKEBRANCHL AniStartBootAnimation
9:

# Always play the boot animation.
# KMAKEPATCH 0x80061748
# 0:
# 	nop
# 9:

# Redirect to the hard drive
KMAKEPATCH 0x80061754
0:
	lis %r11, -0x7FEA  # r11 = 0x80160000
	addi %r3, %r11, 0x6C00  # r3 = r11 + 0x6C00
	
	addi %r6, %r1, 0x50  # unmodified
	li %r5, 0  # minimum version
	li %r4, 9  # flags
9:

# If it fails, redirect to our stub that tries flash as a fallback
KMAKEPATCH 0x80061770
0:
	KMAKEBRANCHLT 0x80060F28
9:

KMAKEPATCH 0x80060F28
0:
	# Load the stock path to bootanim.xex into r3, 
	lis %r11, 0x8004
	addi %r3, %r11, 0x4B0

	addi %r6, %r1, 0x50  # unmodified
	li %r5, 0  # minimum version
	li %r4, 9  # flags

	KMAKEBRANCHL XexLoadImage
	cmpwi %r3, 0

	# branch to the original fail path if the fallback failed
	KMAKEBRANCHLT 0x800617F8

	# branch to the success path if it didn't
	KMAKEBRANCH 0x80061774
9:
