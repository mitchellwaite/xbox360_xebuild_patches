# ============================================================================
#	Keep the system settings on the HDD
#
# The kernel stores these in MobileB.dat to MobileE.dat in \Device\FlashFs.
# This uses files with the same names and contents in our folder instead.
#
# Until a file exists on the HDD, its settings are read from flash. The first
# change to one of them creates the file, with the rest copied from flash.
# Changes are never written to flash.
#
# Static.settings and Statistics.settings stay in flash, as they hold the
# console's own data (region, MAC address, etc).
#
# This needs the HDD to start before the first setting is read, see
# sysroot_hdd.S
# ============================================================================
.set NtCreateFile, 0x8006CAA8
.set NtClose, 0x80089EB0

# entry for MobileB.dat in ExpSettingsContainers, each one is 0x10 bytes
.set MobileContainers, 0x80170358

.set OpenSettings, 0x80166D00
.set ReopenSettings, 0x80166DF0
.set SettingsNames, 0x80166E00
.set SettingsPaths, SettingsNames+0x40

# ExpOpenSettingsContainer: use our version
KMAKEPATCH 0x80064CE0
0:
	KMAKEBRANCH OpenSettings
9:

# OpenSettings(container, forWriting, *handle, *offset)
KMAKEPATCH OpenSettings
0:
	mflr %r12
	stw %r12, -8(%r1)
	std %r31, -0x10(%r1)
	std %r30, -0x18(%r1)
	std %r29, -0x20(%r1)
	stwu %r1, -0xA0(%r1)

	mr %r31, %r3
	mr %r30, %r4
	mr %r29, %r5

	li %r11, 0
	stw %r11, 0(%r5)         # handle
	std %r11, 0(%r6)         # offset
	stw %r11, 0x68(%r1)      # root directory
	li %r11, 0x40            # case insensitive
	stw %r11, 0x70(%r1)

	lwz %r11, 0(%r31)        # name of the file in flash
	li %r10, 3               # open, or create if it's missing

	lis %r9, MobileContainers@h
	ori %r9, %r9, MobileContainers@l
	cmplw cr6, %r31, %r9
	blt cr6, openSettingsFile # not a Mobile file

	# our names are in the same order, and also 0x10 bytes each
	lis %r11, SettingsNames@h
	ori %r11, %r11, SettingsNames@l
	subf %r9, %r9, %r31
	add %r11, %r11, %r9
	cmplwi cr6, %r30, 0
	bne cr6, openSettingsFile
	li %r10, 1               # only open it when reading

openSettingsFile:
	stw %r11, 0x6C(%r1)      # name
	li %r11, 0x820           # synchronous, random access (always use the cache)
	stw %r11, 0x54(%r1)
	mr %r3, %r29
	lis %r4, 0x8010          # read
	cmplwi cr6, %r30, 0
	beq cr6, 1f
	lis %r4, 0xC010          # read and write
1:
	addi %r5, %r1, 0x68
	addi %r6, %r1, 0x60
	li %r7, 0
	li %r8, 0
	li %r9, 3                # share reads and writes
	KMAKEBRANCHL NtCreateFile
	cmpwi cr6, %r3, 0
	bge cr6, openSettingsDone

	# read from flash if it isn't on the HDD
	cmplwi cr6, %r30, 0
	bne cr6, openSettingsDone
	lwz %r10, 0x6C(%r1)
	lwz %r11, 0(%r31)
	cmplw cr6, %r10, %r11
	li %r10, 3
	bne cr6, openSettingsFile

openSettingsDone:
	addi %r1, %r1, 0xA0
	lwz %r12, -8(%r1)
	mtlr %r12
	ld %r29, -0x20(%r1)
	ld %r30, -0x18(%r1)
	ld %r31, -0x10(%r1)
	blr
9:

# ExpSetXConfigSetting: when the file isn't cached, it's opened once to read it
# and write it back. Open it for reading first, as it may come from flash.
KMAKEPATCH 0x80065470
0:
	li %r7, 0
9:

# then open it again for writing if the setting is different
KMAKEPATCH 0x800654E0
0:
	li %r28, 0               # unmodified
	KMAKEBEQCR6 0x80065588
	KMAKEBRANCH ReopenSettings
9:

KMAKEPATCH ReopenSettings
0:
	lwz %r3, 0x50(%r1)
	KMAKEBRANCHL NtClose
	addi %r28, %r25, -8      # container
	KMAKEBRANCH 0x80065530
9:

KMAKEPATCH SettingsNames
0:
	.set pathLen, (2f - 1f - 1)
	.set pathSize, (3f - 2f)

	# length, maxlength, ptr to string, unused
	.word pathLen, pathLen+1
	.long SettingsPaths, 0, 0
	.word pathLen, pathLen+1
	.long SettingsPaths+pathSize, 0, 0
	.word pathLen, pathLen+1
	.long SettingsPaths+pathSize*2, 0, 0
	.word pathLen, pathLen+1
	.long SettingsPaths+pathSize*3, 0, 0

	# SettingsPaths
1:
	ROOT_FOLDER
	.string "\\MobileB.dat"
2:
	ROOT_FOLDER
	.string "\\MobileC.dat"
3:
	ROOT_FOLDER
	.string "\\MobileD.dat"
	ROOT_FOLDER
	.string "\\MobileE.dat"
	.align 2
9:
