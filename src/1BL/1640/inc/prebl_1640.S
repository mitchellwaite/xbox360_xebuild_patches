# Patches for the 1640 NAND boot blob, the "pre-BL" at flash 0x80 (header
# magic 0x0231, build 0x0668 = 1640) that the DD1 boots through. Offsets are
# blob file offsets: offset 0 is flash 0x80. The blob copies itself to SRAM
# 0x1C000 and runs from there.
#
# Stock, the blob loads only a stage with S2's magic. It enters the stage in
# real mode at SRAM 0x10000 + entry, with r2 = 0x10000, r3 = the next stage's
# flash offset and r26 = the stage's flash address. The DD1 S2 does the rest
# of the setup itself (S2 0x3B0-0x4B8). A DD2 SB has no such code and
# expects what the retail 1BL leaves (Xenon 1BL 0x3030-0x30A8 and
# 0x32C4-0x340C):
#   - running at VA 0x02000000 + entry with MSR[IR] set, VA 0x02000000
#     mapped to SRAM 0x10000 (TLB 0x208 / 0x200_000101B3 / 0x205), SLB
#     entry 0 set, the rest of the TLB invalidated
#   - L2CR bits 16-19 = 8 and LPCR bit 53 set
#   - r27-r30 = stage[0x20:0x40], r31 = the next stage's flash offset,
#     r0-r26 and ctr zero, lr = the entry VA. The SB tests r26 at 0x3EC:
#     nonzero means a re-entry, and it then uses r26 as its base.
#   - stage[0x20:0x140] and SRAM from the stage's end to 0x20000 zeroed
#
# These patches:
#   0x26C: accept the SB magic (magic & 0x0FFF = 0x342) as well as S2's
#     (0x332). The other header checks already pass for the 1838 SB (size
#     0x3FD0, entry 0x3B0).
#   0x3CC: for an SB, hand over the way the 1BL does. An S2 still takes the
#     blob's own jump (0x1C0), so the DD1 chain boots as before.
#
# The end of the handover runs from the blob's flash copy, so that it can
# zero SRAM to 0x20000, this SRAM copy of the blob included.
#
# New POST code: 0x1F = handing over to an SB. The SB's first is 0x20.
#
# The blob grows. patch_bl.py writes the new length at +0xC, which the
# blob's copy loop reads (0x124), and the length stays a multiple of 0x10:
# the blob wants the S2 offset 16-aligned, and dd1build puts S2 right after
# the blob. dd1build's fixup_pre_bl still rewrites the RC4 key at +0x10 and
# the SHA-1 at +0x20 for whatever stage it loads.

.include "macros.S"

.set SPR_L2CR,		1017
.set SPR_LPCR,		318
.set SPR_TLB_INDEX,	947		# 0x3B3
.set SPR_TLB_VPN,	948		# 0x3B4
.set SPR_TLB_RPN,	949		# 0x3B5

#============================================================================
# Header check: accept SB (0x5342) as well as S2 (0x5332)
#============================================================================
MAKEPATCH 0x0000026C
0:
	BLMAKEBRANCH MagicCheck
9:

#============================================================================
# Jump to the stage: hand an SB over the way the retail 1BL does
#============================================================================
MAKEPATCH 0x000003CC
0:
	BLMAKEBRANCHL Handoff
9:

#============================================================================
# New code, past the end of the stock blob (0xFC0)
#============================================================================
MAKEPATCH 0x00000FC0
.set MagicCheck, PatchAddr
.set Handoff, (PatchAddr + (1f - 0f))
.set HandoffTail, (PatchAddr + (2f - 0f))
0:
	# MagicCheck, from 0x26C. r11 = the stage magic. This replaces
	# rlwinm / cmpwi 0x332 / bne 0x2AC.
	rlwinm %r11, %r11, 0, 20, 15		# magic & 0x0FFF
	cmpwi %cr6, %r11, 0x332			# S2
	beq %cr6, magicOk
	cmpwi %cr6, %r11, 0x342			# SB
	beq %cr6, magicOk
	MAKEBRANCH 0x2AC			# bad header, panic 0x96
magicOk:
	MAKEBRANCH 0x278

	# Handoff, called from 0x3CC in place of the jump at 0x1C0:
	#   r3 = the next stage's flash offset, r4 = r31 = stage base (0x10000)
	#   r5 = stage base + entry, r24 = entry, r25 = stage flash offset
	#   r26 = stage flash address, r29 = stage size, r30 = POST register
1:
	lhz %r11, 0(%r4)
	rlwinm %r11, %r11, 0, 20, 15
	cmpwi %cr6, %r11, 0x342
	beq %cr6, handoffSB
	MAKEBRANCH 0x1C0			# S2: the blob's own jump

handoffSB:
	# The blob ORed 0x2000 into the stage's header flags (0x3AC). No 1BL
	# touches them, and the SB copies its flags into the SC's header, so put
	# back the word from the flash header (the header isn't encrypted).
	lhz %r11, 6(%r26)
	sth %r11, 6(%r4)

	li %r11, 0x1F				# POST 0x1F
	sldi %r11, %r11, 56
	std %r11, 0(%r30)

	# Go on in the blob's flash copy (flash 0x80 + offset)
	subf %r11, %r25, %r26			# flash base
	addi %r11, %r11, (0x80 + HandoffTail)
	mtctr %r11
	bctr

	# HandoffTail, run from flash in real mode
2:
	mr %r6, %r4				# stage base
	mr %r7, %r29				# stage size
	mr %r8, %r24				# entry
	mr %r31, %r3				# r31 = the next stage's flash offset

	# r27-r30 = stage[0x20:0x40] (1BL 0x32E4)
	ld %r27, 0x20(%r6)
	ld %r28, 0x28(%r6)
	ld %r29, 0x30(%r6)
	ld %r30, 0x38(%r6)

	# Zero stage[0x20:0x140] (1BL 0x32F4)
	li %r0, 0
	addi %r4, %r6, 0x20
	li %r5, 0x12
	mtctr %r5
zeroHeader:
	std %r0, 0(%r4)
	std %r0, 8(%r4)
	addi %r4, %r4, 0x10
	bdnz zeroHeader

	# Zero SRAM from the stage's end to 0x20000 (1BL 0x3330). The blob
	# limits the stage to 0xC000 bytes, so the 1BL's 0x10000 check (0x98)
	# can't fail here.
	addi %r5, %r7, 0xF
	clrrwi %r5, %r5, 4
	add %r4, %r6, %r5
	lis %r9, 1
	subf %r5, %r5, %r9
	srwi %r5, %r5, 4
	mtctr %r5
zeroSram:
	std %r0, 0(%r4)
	std %r0, 8(%r4)
	addi %r4, %r4, 0x10
	bdnz zeroSram

	# The 1BL's CPU setup, word for word as the DD1 S2 has it (S2
	# 0x3E4-0x484; 1BL 0x3030-0x30A8 and 0x3370-0x3398)
	mfspr %r3, SPR_L2CR			# L2CR bits 16-19 = 8
	li %r4, 8
	insrdi %r3, %r4, 4, 16
	isync
	mtspr SPR_L2CR, %r3
	isync
	mfspr %r3, SPR_LPCR			# LPCR bit 53
	li %r4, 1
	insrdi %r3, %r4, 1, 53
	isync
	mtspr SPR_LPCR, %r3
	isync
	slbia
	isync
	li %r3, 0x100				# SLB entry 0
	lis %r4, 0x800
	slbmte %r3, %r4
	isync
	li %r3, 0xC00				# invalidate the TLB
	li %r4, 0x100
	mtctr %r4
	nop
	nop
	nop
	nop
	nop
	nop
tlbInvalidate:
	.long 0x7C001A24			# tlbiel r3 (xenon-as has no tlbiel)
	addi %r3, %r3, 0x1000
	bdnz tlbInvalidate
	li %r3, 0x208				# VA 0x02000000 -> SRAM 0x10000
	li %r4, 0x200
	sldi %r4, %r4, 32
	oris %r4, %r4, 1
	ori %r4, %r4, 0x1B3
	li %r5, 0x205
	mtspr SPR_TLB_INDEX, %r3
	mtspr SPR_TLB_RPN, %r4
	isync
	mtspr SPR_TLB_VPN, %r5
	isync

	# Enter the stage at VA 0x02000000 + entry with MSR[IR] set. The 1BL
	# gets there with blr, already in virtual mode (0x340C).
	lis %r3, 0x200
	add %r3, %r3, %r8
	mtlr %r3
	mtsrr0 %r3
	mfmsr %r3
	ori %r3, %r3, 0x20			# MSR[IR]
	mtsrr1 %r3

	# r0-r26 and ctr zero (1BL 0x339C-0x3408)
	li %r0, 0
	li %r1, 0
	li %r2, 0
	li %r3, 0
	li %r4, 0
	li %r5, 0
	li %r6, 0
	li %r7, 0
	li %r8, 0
	li %r9, 0
	li %r10, 0
	li %r11, 0
	li %r12, 0
	li %r13, 0
	li %r14, 0
	li %r15, 0
	li %r16, 0
	li %r17, 0
	li %r18, 0
	li %r19, 0
	li %r20, 0
	li %r21, 0
	li %r22, 0
	li %r23, 0
	li %r24, 0
	li %r25, 0
	li %r26, 0
	mtctr %r0
	rfid

	# Keep the blob a multiple of 0x10 long
	.fill ((. - 0b + 15) & ~15) - (. - 0b), 1, 0
9:

#============================================================================
	.long 0xFFFFFFFF
	.end
#============================================================================
