.cpu arm7tdmi
.section "patch_igm_arm7", "ax"
.syntax unified
.arm

// The memory backup rehearsal of the in-game menu, a patch of its own: the exit combo
// calls it through patch_exitcombo_arm7_igm_address when there is room for it in the arm7
// patch heap (it comes after the exit combo, which must never lose its place to it).
// Position independent: it is copied to the patch heap.
//
// Stages:
//   1 probe the firmware   2 clear and store the blocks   3 commit and wait for the check
//   4 the crc of the whole against the firmware's   5 fetch every block back and compare
//   6 really overwrite what was backed up with a pattern and put it back from the DSpico
// The rehearsal stops after the stage the player picks with a key held together with the combo
// (up 1, right 2, down 3, left 4, nothing 5, Start 6: the only one that changes the game's memory
// while it runs), to tell where it goes wrong. A held as well: the
// rehearsal only, the game goes on afterwards instead of opening the menu (so that it can be told
// from a game where the rehearsal is not in the patch heap: there the menu opens all the same).
// Every wait has a time limit. What is heard, all in one pitch (800 Hz, a small speaker is loudest
// there, and the pitch is not what tells the cases apart): one very long tone = it passed;
// N short tones = stage N failed (an answer was wrong); N long tones = stage N failed (the card
// did not answer in time).

.equ IGM_TEST_BASE,   0x02080000 // what is backed up: main memory, only read
.equ IGM_TEST_BLOCKS, 96         // blocks of 512 bytes, 48 KiB

.macro bswap rd, rs, tmp
    eor \tmp, \rs, \rs, ror #16
    bic \tmp, \tmp, #0xFF0000
    mov \rd, \rs, ror #8
    eor \rd, \rd, \tmp, lsr #8
.endm

// the stage k is done: stop here when the player asked for a stage up to k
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

// r0 = number of ticks: very short tones, to hear how far the rehearsal got.
igmTick:
    stmfd sp!, {r4, lr}
    mov r4, r0
1:
    ldr r0, igmTickLen
    ldr r1, igmToneMid
    bl igmTone
    ldr r0, igmTickGap
    bl igmGap
    subs r4, r4, #1
    bne 1b
    ldmfd sp!, {r4, pc}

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

// Returns r0 = 1 when the rehearsal passed (up to stage IGM_STAGES), 0 when not.
// Uses r4-r11 freely (pause saved them): r8 = the stage, r9 = flags (bit 0 a difference,
// bit 31 a time out), r7 = the firmware's crc.
.global patch_igm_arm7_entry
.type patch_igm_arm7_entry, %function
patch_igm_arm7_entry:
igmTest:
    stmfd sp!, {lr}
    mov r9, #0
    mov r0, #1
    bl igmTick // one tick: the rehearsal has been entered

    // the stage the player picked: a direction key held with the combo (active low)
    ldr r0, igmRegKeys
    ldr r0, [r0]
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
    adrl r2, igmLimit
    str r1, [r2]
    mov r1, #0
    tst r0, #0x01
    moveq r1, #1 // A: the rehearsal only
    adrl r2, igmNoMenu
    str r1, [r2]

    // 1: the card id poll answers "IG" in its upper half when the firmware has the commands
    mov r8, #1
    ldr r0, igmCmdPoll
    mov r1, #0
    ldr r2, igmSetRead4
    adrl r3, igmWord
    mov r4, #1
    mov r5, #0
    bl igmXfer
    stmfd sp!, {r0}
    mov r0, #2
    bl igmTick // two ticks: the first card command has come back
    ldmfd sp!, {r0}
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
1:
    str r1, [r11], #4
    subs r2, r2, #1
    bne 1b
    ldr r11, igmTestBase
    mov r10, #0
2:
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
    bne 2b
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
    ldr r0, igmVeryLong
    ldr r1, igmToneMid
    bl igmTone
    ldr r0, igmNoMenu
    eor r0, r0, #1 // 1 = open the menu, 0 = the game goes on (A held)
    ldmfd sp!, {pc}

// r8 = the stage that failed, r9 bit 31 = the card did not answer in time. N short tones.
igmFailStage:
    tst r9, #0x80000000
    bne 2f // a card that did not answer gets no more commands
    cmp r8, #1
    beq 2f // (nothing was stored yet)
    ldr r0, igmCmdClear
    mov r1, #0
    bl igmRequest
2:
    ldr r1, igmShort
    tst r9, #0x80000000
    ldrne r1, igmLong
    mov r0, r8
    bl igmBeepN
    mov r0, #0
    ldmfd sp!, {pc}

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

.balign 4
igmRegCard:      .word 0x040001A0
igmRegKeys:      .word 0x04000130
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
igmTickLen:      .word 200000     // about 0.03 s
igmTickGap:      .word 400000     // about 0.05 s
igmWord:         .word 0
igmPattern:      .word 0xA5A5A5A5
igmLimit:        .word 5
igmNoMenu:       .word 0

.pool
.end
