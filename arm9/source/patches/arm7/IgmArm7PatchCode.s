.cpu arm7tdmi
.section "patch_igm_arm7", "ax"
.syntax unified
.arm

// The arm7 side of the in-game menu, a patch of its own: the exit combo calls it through
// patch_exitcombo_arm7_igm_address when there is room for it in the arm7 patch heap (it comes
// after the exit combo, which must never lose its place to it).
// Position independent: it is copied to the patch heap.
//
// It does two things, picked by the keys held with the combo (r1 = the exit request block):
//  - the memory backup rehearsal, in stages (1 probe the firmware, 2 clear and store the blocks,
//    3 commit and wait for the check, 4 the crc of the whole against the firmware's, 5 fetch
//    every block back and compare, 6 really overwrite what was backed up with a pattern and put
//    it back from the DSpico): the stage a direction key picks (up 1, right 2, down 3, left 4,
//    nothing 5, Start 6, only the last changes the game's memory), A held: no menu afterwards.
//    What is heard, one pitch (800 Hz): one very long tone = passed, N short tones = stage N got
//    a wrong answer, N long tones = stage N got no answer in time.
//  - with X, Y or B held: the menu of the arm9 (layers 1, 2 and 3, see MenuArm9PatchCode.s).
//    The arm9 runs it and asks this side for the rehearsal steps through a mailbox in its block.
// Every wait has a time limit.

.equ IGM_TEST_BASE,   0x02080000 // what is backed up: main memory
.equ IGM_TEST_BLOCKS, 96         // blocks of 512 bytes, 48 KiB
.equ MENU_PAGE,       0x2000     // in the block of the arm9 menu: the page of the reader (24 KiB)
.equ MENU_MBOX,       0xE700     // the mailbox in the block: command, request, result, mark, argument, value
.equ MENU_PATH,       0xE720     // the path of the guide (written by the loader of the arm7)

.macro bswap rd, rs, tmp
    eor \tmp, \rs, \rs, ror #16
    bic \tmp, \tmp, #0xFF0000
    mov \rd, \rs, ror #8
    eor \rd, \rd, \tmp, lsr #8
.endm

// the stage k is done: stop here when the stage asked for is up to k
.macro stagedone k
    ldr r0, igmLimit
    cmp r0, #\k
    ble igmSucceed
.endm

// after a transfer: leave through the failure when the card did not answer in time
.macro chk
    tst r9, #0x80000000
    bne igmFailStage
.endm

// One card transfer.
// r0 = first command word, r1 = second command word, r2 = rom control settings,
// r3 = data (to read into, to compare with, or to write from), r4 = number of words,
// r5 = 0 read, 1 compare (r9 gets bit 0 set on a difference), 2 write.
// Returns the last word moved in r0. Keeps r6-r8; r4 is used up. On a time out r9 gets
// bit 31 and the transfer is left as it is.
igmXfer:
    stmfd sp!, {r6-r8, lr}
    ldr r12, igmRegCard // 0x040001A0
    mov r6, #0x80
    strb r6, [r12, #1] // the card interface on, as the save code does (the low byte stays)
    ldr lr, igmTimeout
1:
    ldr r6, [r12, #4]
    tst r6, #0x80000000
    beq 11f
    subs lr, lr, #1
    bne 1b // wait for the previous transfer
    b igmXferTimeout
11:
    bswap r0, r0, r6
    str r0, [r12, #8]
    bswap r1, r1, r6
    str r1, [r12, #12]
    str r2, [r12, #4] // go
    ldr r7, igmRegData // 0x04100010
    cmp r4, #0
    beq 5f
2:
    ldr lr, igmTimeout
21:
    ldr r6, [r12, #4]
    tst r6, #0x00800000
    bne 22f // a word to take or to give
    subs lr, lr, #1
    bne 21b
    b igmXferTimeout
22:
    cmp r5, #2
    beq 4f
    ldr r8, [r7]
    cmp r5, #1
    beq 3f
    str r8, [r3], #4
    b 6f
3:
    ldr r6, [r3], #4
    cmp r6, r8
    orrne r9, r9, #1
    b 6f
4:
    ldr r8, [r3], #4
    str r8, [r7]
6:
    mov r0, r8
    subs r4, r4, #1
    bne 2b
5:
    ldr lr, igmTimeout
51:
    ldr r6, [r12, #4]
    tst r6, #0x80000000
    beq 52f
    subs lr, lr, #1
    bne 51b // until the card has finished
    b igmXferTimeout
52:
    ldmfd sp!, {r6-r8, pc}
igmXferTimeout:
    orr r9, r9, #0x80000000
    ldmfd sp!, {r6-r8, pc}

// crc-32 (zlib's) over r2 bytes at r1, r0 = the crc so far (start with all ones, the
// result is the one's complement of what the firmware reports). Uses r3, r12.
igmCrc:
    ldr r3, igmCrcPoly
1:
    ldrb r12, [r1], #1
    eor r0, r0, r12
    mov r12, #8
2:
    movs r0, r0, lsr #1
    eorcs r0, r0, r3
    subs r12, r12, #1
    bne 2b
    subs r2, r2, #1
    bne 1b
    bx lr

// A tone on the psg channel 8 (the sound is muted while the menu runs).
// r0 = length (loop count), r1 = timer value (the pitch). Uses r2, r3.
igmTone:
    ldr r3, igmRegSound
    ldr r2, igmSoundOn
    strh r2, [r3]
    ldr r3, igmRegCh8
    strh r1, [r3, #8]
    ldr r2, igmCh8Start
    str r2, [r3]
1:
    subs r0, r0, #1
    bne 1b
    mov r2, #0
    str r2, [r3]
    ldr r3, igmRegSound
    mov r2, #0x8000 // muted again, the unit stays on (the pause restores what the game had)
    strh r2, [r3]
    bx lr

// r0 = a loop count to wait.
igmGap:
1:
    subs r0, r0, #1
    bne 1b
    bx lr

// r0 = number of tones, r1 = the length of each (loop count).
igmBeepN:
    stmfd sp!, {r4, r5, lr}
    mov r4, r0
    mov r5, r1
1:
    mov r0, r5
    ldr r1, igmToneMid
    bl igmTone
    ldr r0, igmGapLen
    bl igmGap
    subs r4, r4, #1
    bne 1b
    ldmfd sp!, {r4, r5, pc}

// A command without data: r0, r1 = the command words.
igmRequest:
    stmfd sp!, {lr}
    ldr r2, igmSetRequest
    mov r4, #0
    mov r5, #0
    bl igmXfer
    ldmfd sp!, {pc}

// One word of the info command: r0, r1 = the command words, returns the word in r0.
igmInfo:
    stmfd sp!, {lr}
    ldr r2, igmSetRead4
    adrl r3, igmWord
    mov r4, #1
    mov r5, #0
    bl igmXfer
    ldmfd sp!, {pc}

// The rehearsal up to the stage r0. Returns r0 = 1 when it passed, else 0x10 (a wrong answer) or
// 0x20 (no answer in time) plus the stage. Nothing is played. Keeps r4-r11.
igmCore:
    stmfd sp!, {r4-r11, lr}
    adrl r1, igmLimit
    str r0, [r1]
    mov r9, #0

    // 1: the card id poll answers "IG" in its upper half when the firmware has the commands
    mov r8, #1
    ldr r0, igmCmdPoll
    mov r1, #0
    ldr r2, igmSetRead4
    adrl r3, igmWord
    mov r4, #1
    mov r5, #0
    bl igmXfer
    chk
    mov r0, r0, lsr #16
    ldr r1, igmProbeMagic
    cmp r0, r1
    bne igmFailStage // (no new command goes to a firmware that did not say it knows them)
    stagedone 1

    // 2: clear the area, store the blocks, each with its crc
    mov r8, #2
    ldr r0, igmCmdClear
    mov r1, #0
    bl igmRequest
    chk
    ldr r11, igmTestBase
    mov r10, #0
1:
    mvn r0, #0
    mov r1, r11
    mov r2, #512
    bl igmCrc
    mvn r1, r0 // the crc to send
    orr r0, r10, #0xC0000000 // store, region 0, block r10
    ldr r2, igmSetWrite512
    mov r3, r11
    mov r4, #128
    mov r5, #2
    bl igmXfer
    chk
    add r11, r11, #512
    add r10, r10, #1
    cmp r10, #IGM_TEST_BLOCKS
    bne 1b
    stagedone 2

    // 3: commit, then wait for the DSpico to have checked the blocks
    mov r8, #3
    ldr r0, igmCmdCommit
    ldr r1, igmTestLength
    bl igmRequest
    chk
    ldr r10, igmPollLimit
2:
    mov r0, #0xC8000000 // info, word 0: state, error, commits
    mov r1, #0
    bl igmInfo
    chk
    mov r1, r0, lsr #24
    cmp r1, #3 // committed
    beq 3f
    cmp r1, #4 // error
    beq igmFailStage
    subs r10, r10, #1
    bne 2b
    b igmFailStage
3:
    stagedone 3

    // 4: its crc of the whole area against ours
    mov r8, #4
    mov r0, #0xC8000000
    orr r0, r0, #2
    mov r1, #0
    bl igmInfo
    chk
    mov r7, r0
    mvn r0, #0
    ldr r1, igmTestBase
    ldr r2, igmTestLength
    bl igmCrc
    mvn r0, r0
    cmp r0, r7
    bne igmFailStage
    stagedone 4

    // 5: and every block back from the DSpico, compared with the memory it came from
    mov r8, #5
    mov r9, #0
    ldr r11, igmTestBase
    mov r10, #0
4:
    orr r0, r10, #0xC1000000 // fetch, region 0, block r10
    mov r1, #0
    ldr r2, igmSetRead512
    mov r3, r11
    mov r4, #128
    mov r5, #1
    bl igmXfer
    chk
    add r11, r11, #512
    add r10, r10, #1
    cmp r10, #IGM_TEST_BLOCKS
    bne 4b
    cmp r9, #0
    bne igmFailStage
    stagedone 5

    // 6: overwrite what was backed up with a pattern, then put it back from the DSpico and
    // check it with the crc the firmware has (r7 from stage 4)
    mov r8, #6
    ldr r11, igmTestBase
    ldr r1, igmPattern
    mov r2, #(IGM_TEST_BLOCKS * 512 / 4)
5:
    str r1, [r11], #4
    subs r2, r2, #1
    bne 5b
    ldr r11, igmTestBase
    mov r10, #0
6:
    orr r0, r10, #0xC1000000 // fetch, region 0, block r10
    mov r1, #0
    ldr r2, igmSetRead512
    mov r3, r11
    mov r4, #128
    mov r5, #0 // into the memory
    bl igmXfer
    chk
    add r11, r11, #512
    add r10, r10, #1
    cmp r10, #IGM_TEST_BLOCKS
    bne 6b
    mvn r0, #0
    ldr r1, igmTestBase
    ldr r2, igmTestLength
    bl igmCrc
    mvn r0, r0
    cmp r0, r7
    bne igmFailStage

igmSucceed:
    cmp r8, #1
    beq 1f // (nothing was stored yet)
    ldr r0, igmCmdClear
    mov r1, #0
    bl igmRequest
1:
    mov r0, #1
    ldmfd sp!, {r4-r11, pc}

// r8 = the stage that failed, r9 bit 31 = the card did not answer in time
igmFailStage:
    tst r9, #0x80000000
    bne 2f // a card that did not answer gets no more commands
    cmp r8, #1
    beq 2f // (nothing was stored yet)
    ldr r0, igmCmdClear
    mov r1, #0
    bl igmRequest
2:
    and r0, r8, #0xF
    tst r9, #0x80000000
    orrne r0, r0, #0x20
    orreq r0, r0, #0x10
    ldmfd sp!, {r4-r11, pc}

// r0 = the layer asked for (1 darken, 2 one colour, 3 the menu), the arm9 does it. For the menu
// this side answers its requests: run the rehearsal up to a step, give back the result.
igmMenuLayer:
    stmfd sp!, {r4-r6, lr}
    mov r4, r0
    ldr r5, igmBlock // the exit request block
    ldr r6, patch_igm_arm7_menu_block // the block of the menu of the arm9, 0 = there is none
    cmp r6, #0
    beq 9f
    add r6, r6, #MENU_MBOX
    mov r2, #0
    str r4, [r6]
    str r2, [r6, #4]
    str r2, [r6, #8]
    str r2, [r6, #12]
    ldr r2, igmMagicReq
    str r2, [r5, #0xC] // comboMagic: the arm9 sees it in its wait loop and runs the menu
    cmp r4, #3
    ldrlt r4, igmWaitShort
    ldrge r4, igmWaitLong
1:
    ldr r2, [r5, #0xC]
    ldr r3, igmMagicDone
    cmp r2, r3
    beq 9f // the arm9 is done
    ldr r2, [r6, #4]
    cmp r2, #0
    bne 5f
    ldr r0, igmPollDelay
    bl igmGap
    subs r4, r4, #1
    bne 1b
    // the arm9 did not answer: tell how far it got. Its progress mark (word 3 of the mailbox) in
    // short tones, one very long tone when there is none, it never ran the menu code.
    ldr r0, [r6, #12]
    cmp r0, #0
    beq 7f
    cmp r0, #0x0F
    moveq r0, #5 // the wait piece got to the jump, the menu code ran nothing
    beq 8f
    cmp r0, #0x10
    moveq r0, #6 // the first instruction of the menu code ran, no further
    beq 8f
    cmp r0, #9
    movhi r0, #9
    ldr r1, igmShort
    bl igmBeepN
    b 9f
7:
    // No mark: the menu code was never run, or it crashed before its first mark. Tell which of
    // these it is (long tones): 1 = all looks right, 2 = the wait piece has no address of the menu stub,
    // 4 = the block does not start with the menu code.
    sub r3, r6, #MENU_MBOX // the block
    ldr r1, patch_igm_arm7_menu_literal
    ldr r2, [r1]
    mov r0, #1
    cmp r2, #0
    moveq r0, #2
    beq 8f
    ldr r1, [r3]
    ldr r2, igmMenuFirst
    cmp r1, r2
    movne r0, #4
8:
    ldr r1, igmVeryLong
    bl igmBeepN
    b 9f
5:
    mov r0, r2
    cmp r2, #0x100
    blo 10f
    ldr r1, [r6, #16] // the argument
    bl igmGuide // the reader of text files
    b 11f
10:
    bl igmCore
11:
    mov r2, #0
    str r2, [r6, #4]
    str r0, [r6, #8] // the result
    b 1b
9:
    ldmfd sp!, {r4-r6, pc}

// The reader of text files (layer 4 of the menu of the arm9): it asks, this side talks to the DSpico.
// r0 = the request (0x100 open the file of the path in the block, 0x101 move, 0x102 bring the page into the block,
// 0x103 close), r1 = the argument (the move). Returns r0 = 1 done, 0x80 + n the DSpico said error n, 0xEE it
// was not asked something it knows, 0xEF no answer in time. Keeps r4-r11.
igmGuide:
    stmfd sp!, {r4-r11, lr}
    mov r9, #0
    ldr r7, patch_igm_arm7_menu_block
    cmp r7, #0
    moveq r0, #0xEE
    beq guideOut
    subs r12, r0, #0x100
    beq guideOpen
    cmp r12, #1
    beq guideMove
    cmp r12, #2
    beq guidePage
    cmp r12, #3
    beq guideClose
    mov r0, #0xEE
    b guideOut

guideOpen:
    add r10, r7, #MENU_PAGE // the page buffer is the room to build the 512 bytes in
    mov r0, r10
    mov r1, #0
    mov r2, #128
1:
    str r1, [r0], #4
    subs r2, r2, #1
    bne 1b
    ldr r1, igmGuideMagic
    str r1, [r10]
    add r1, r7, #MENU_MBOX
    add r1, r1, #0x20 // MENU_PATH is 0x20 behind the mailbox (an arm immediate holds no 0xE720)
    add r2, r10, #8
    mov r3, #250
2:
    ldrb r0, [r1], #1
    strb r0, [r2], #1
    cmp r0, #0
    beq 3f
    subs r3, r3, #1
    bne 2b
3:
    mov r0, #0xC3000000
    mov r1, #0
    ldr r2, igmSetWrite512
    mov r3, r10
    mov r4, #128
    mov r5, #2
    bl igmXfer
    tst r9, #0x80000000
    bne guideTimeout
    b guideWait

guideMove:
    mov r0, #0xC4000000
    orr r0, r0, r1, lsl #16
    add r2, r7, #MENU_MBOX
    ldr r1, [r2, #20] // the value (the percent)
    bl igmRequest
    tst r9, #0x80000000
    bne guideTimeout
    b guideWait

guidePage:
    add r10, r7, #MENU_PAGE
    mov r11, #0
1:
    orr r0, r11, #0xC6000000
    mov r1, #0
    ldr r2, igmSetRead512
    mov r3, r10
    mov r4, #128
    mov r5, #0
    bl igmXfer
    tst r9, #0x80000000
    bne guideTimeout
    add r10, r10, #512
    add r11, r11, #1
    cmp r11, #48
    bne 1b
    mov r0, #1
    b guideOut

guideClose:
    mov r0, #0xC7000000
    mov r1, #0
    bl igmRequest
    mov r0, #1
    b guideOut

// until the DSpico has the page ready (state 2) or says error (state 3)
guideWait:
    ldr r10, igmGuidePolls
1:
    mov r0, #0xC5000000
    mov r1, #0
    bl igmInfo
    tst r9, #0x80000000
    bne guideTimeout
    mov r1, r0, lsr #24
    cmp r1, #2
    moveq r0, #1
    beq guideOut
    cmp r1, #3
    beq guideError
    ldr r0, igmGuideGap
    bl igmGap
    subs r10, r10, #1
    bne 1b
guideTimeout:
    mov r0, #0xEF
    b guideOut
guideError:
    mov r0, r0, lsr #16
    and r0, r0, #0x7F
    orr r0, r0, #0x80
guideOut:
    ldmfd sp!, {r4-r11, pc}

// r1 = the exit request block. Returns r0 = 1 to open the pause, 0 to let the game go on.
.global patch_igm_arm7_entry
.type patch_igm_arm7_entry, %function
patch_igm_arm7_entry:
igmTest:
    stmfd sp!, {r4, r5, lr}
    adrl r2, igmBlock
    str r1, [r2]

    // X, Y or B held with the combo: a layer of the menu of the arm9 (X and Y are on the arm7 only)
    ldr r2, igmRegExtKeys
    ldrh r2, [r2]
    ldr r0, igmRegKeys
    ldr r0, [r0]
    mov r3, #0
    tst r2, #1
    moveq r3, #1 // X
    tst r2, #2
    moveq r3, #2 // Y
    tst r0, #2
    moveq r3, #3 // B
    tst r0, #8
    moveq r3, #4 // Start: the reader of text files
    cmp r3, #0
    beq 1f
    mov r0, r3
    bl igmMenuLayer
    // The menu is closed with B, while the combo may still be held: the combo with B would open it again.
    // Wait until L or R is let go (with a limit), then the game goes on.
    ldr r4, igmWaitShort
3:
    ldr r0, igmRegKeys
    ldr r0, [r0]
    and r0, r0, #0x300
    cmp r0, #0
    bne 4f
    ldr r0, igmPollDelay
    bl igmGap
    subs r4, r4, #1
    bne 3b
4:
    mov r0, #0
    ldmfd sp!, {r4, r5, pc}
1:
    // the rehearsal: the stage a direction key picks (the keys are active low), A: no menu after it
    mov r1, #5
    tst r0, #0x40
    moveq r1, #1 // up
    tst r0, #0x10
    moveq r1, #2 // right
    tst r0, #0x80
    moveq r1, #3 // down
    tst r0, #0x20
    moveq r1, #4 // left
    tst r0, #0x08
    moveq r1, #6 // start
    mov r5, #0
    tst r0, #0x01
    moveq r5, #1 // A
    mov r0, r1
    bl igmCore
    cmp r0, #1
    beq 2f
    mov r4, r0 // not passed: N tones, short for a wrong answer, long for no answer in time
    ldr r1, igmShort
    tst r4, #0x20
    ldrne r1, igmLong
    and r0, r4, #0xF
    bl igmBeepN
    mov r0, #0
    ldmfd sp!, {r4, r5, pc}
2:
    ldr r0, igmVeryLong
    ldr r1, igmToneMid
    bl igmTone
    eor r0, r5, #1 // 1 = open the menu, 0 = the game goes on (A held)
    ldmfd sp!, {r4, r5, pc}

.balign 4
igmRegCard:      .word 0x040001A0
igmRegKeys:      .word 0x04000130
igmRegExtKeys:   .word 0x04000136
igmRegData:      .word 0x04100010
igmCrcPoly:      .word 0xEDB88320
igmProbeMagic:   .word 0x4947
igmCmdPoll:      .word 0xE4000000 // card id poll
igmCmdClear:     .word 0xC2000000 // region 0, clear
igmCmdCommit:    .word 0xC2010000 // region 0, commit (the length is the second word)
igmSetRead4:     .word 0xA7446000
igmSetRequest:   .word 0xA0406000
igmSetRead512:   .word 0xA1444000
igmSetWrite512:  .word 0xE1486000
igmTestBase:     .word IGM_TEST_BASE
igmTestLength:   .word IGM_TEST_BLOCKS * 512
igmPollLimit:    .word 200000
igmTimeout:      .word 1500000    // loops of a wait, about a quarter of a second
igmRegSound:     .word 0x04000500
igmSoundOn:      .word 0x807F     // master on, full volume
igmRegCh8:       .word 0x04000480 // psg channel 8
igmCh8Start:     .word 0xE440007F // start, psg, duty, centre, full volume
igmToneMid:      .word 0xF5C6     // 800 Hz
igmShort:        .word 800000     // about 0.1 s
igmLong:         .word 2800000    // about 0.35 s
igmVeryLong:     .word 4800000    // about 0.6 s
igmGapLen:       .word 1200000    // about 0.15 s
igmMagicReq:     .word 0x4B524152 // EXIT_REQUEST_PARK_MAGIC + 2: the arm9 runs its menu
igmMagicDone:    .word 0x4B524153 // + 3: it is done
igmWaitShort:    .word 3500       // polls of the mailbox, about 8 s (a darkened screen, a colour)
igmWaitLong:     .word 250000     // and about 10 minutes (the menu)
igmPollDelay:    .word 20000
igmGuideMagic:   .word 0x534D4749 // 'IGMS'
igmGuidePolls:   .word 60000
igmGuideGap:     .word 3000
igmPattern:      .word 0xA5A5A5A5
igmMenuFirst:    .word 0xE92D5FFF // stmfd sp!, {r0-r12, lr}: the first instruction of the menu
.global patch_igm_arm7_menu_block
patch_igm_arm7_menu_block:
    .word 0 // the block of main memory of the menu of the arm9, set when the patch is placed
.global patch_igm_arm7_menu_literal
patch_igm_arm7_menu_literal:
    .word 0 // where the wait piece of the arm9 keeps the address of that menu
igmBlock:        .word 0
igmWord:         .word 0
igmLimit:        .word 5

.pool
.end
