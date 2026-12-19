.cpu arm946e-s
.section "patch_menu_arm9", "ax"
.syntax unified
.arm
.balign 32

// The in-game menu of the arm9. It is copied to a block of main memory that is kept back from the arm7's arena
// (the same way the cheats are), and the exit combo's wait piece calls it when the arm7 asks for it.
// Position independent: only pc relative references, it runs wherever the block is.
//
// The block (MENU_BLOCK_SIZE = 0x4000):
//   0x0000  this code and its data (at most 0x3000)
//   0x3000  the buffer of 512 bytes: what goes to or comes from the DSpico, a piece at a time
//   0x3400  the display registers and the palette as they were
//   0x3500  the mailbox to the arm7: command, request, result, mark, argument, value (one cache line)
//   0x3520  the path of the guide (UTF-8, 256 bytes), written by the arm7 loader
//   0x4000  top of the stack
//
// What the arm7 asks for (command in the mailbox): 1 darken the screens for two seconds, 2 fill the screen of
// engine B with one colour for two seconds, 4 the reader of text files. All registers are kept.
// Nothing big lives in the block: bank H of the vram, which the reader takes, is kept in the DSpico, 512 bytes
// at a time through the buffer, and the page of the reader comes the same way.

.equ MENU_BUF,    0x3000
.equ MENU_STATE,  0x3400
.equ MENU_MBOX,   0x3500
.equ MENU_PATH,   0x3520
.equ MENU_STACK,  0x4000
.equ VRAM_H_BLOCKS, 51 // 0x6600 bytes of bank H: the tiles (24 KiB) and the map (2 KiB) of the page

// A progress mark in the mailbox (word 3): the arm7 reads it when it gives up waiting and tells by
// tones how far this code got. Keeps every register.
.macro mark n
    stmfd sp!, {r0, r12}
    add r12, r4, #MENU_MBOX
    mov r0, #\n
    str r0, [r12, #12]
    mcr p15, 0, r12, c7, c10, 1
    mov r0, #0
    mcr p15, 0, r0, c7, c10, 4
    ldmfd sp!, {r0, r12}
.endm

.global patch_menu_arm9_entry
.type patch_menu_arm9_entry, %function
patch_menu_arm9_entry:
menuEntry:
    // the very first thing, before the registers are kept: mark 0x10 for the arm7 (r0 and r12 are
    // put back at once)
    stmfd sp!, {r0, r12}
    adr r12, menuEntry
    add r12, r12, #MENU_MBOX
    mov r0, #0x10
    str r0, [r12, #12]
    mcr p15, 0, r12, c7, c10, 1
    mov r0, #0
    mcr p15, 0, r0, c7, c10, 4
    ldmfd sp!, {r0, r12}
    stmfd sp!, {r0-r12, lr}
    adr r4, menuEntry // r4 = the block
    mov r5, r1 // r5 = the exit request block (the arm7 reads comboMagic there)
    mov r10, sp
    add sp, r4, #MENU_STACK
    mark 1 // entered, the stack is the block's
    add r6, r4, #MENU_MBOX
    mcr p15, 0, r6, c7, c6, 1 // the arm7 wrote it behind the cache
    ldr r0, [r6]
    mark 2 // the command is read
    cmp r0, #1
    beq layerDim
    cmp r0, #2
    beq layerColor
    cmp r0, #4
    beq layerGuide
menuDone:
    mark 6 // done
    ldr r0, magicDone
    str r0, [r5, #0x0C] // exit_request_block_t::comboMagic
    mcr p15, 0, r5, c7, c10, 1 // clean its line
    mov r0, #0
    mcr p15, 0, r0, c7, c10, 4 // drain the write buffer
    mov sp, r10
    ldmfd sp!, {r0-r12, lr}
    bx lr

// r0 frames to wait. A frame is counted each time the line counter goes down (the wrap to line 0), which
// does not depend on how often it is looked at. Keeps everything but r0.
waitFrames:
    stmfd sp!, {r1-r3, r12, lr}
    ldr r1, regVcount
    ldr r3, spinLimit
    ldrh r2, [r1] // the line before
1:
    ldrh r12, [r1]
    cmp r12, r2
    mov r2, r12
    bhs 2f // not wrapped
    subs r0, r0, #1 // wrapped: one frame
    beq 3f
2:
    subs r3, r3, #1
    bne 1b // gave up looking: the wait is over anyway
3:
    ldmfd sp!, {r1-r3, r12, pc}

// ---------------------------------------------------------------- 1: darken
layerDim:
    ldr r6, regBrightA
    ldr r7, regBrightB
    ldrh r8, [r6]
    ldrh r9, [r7]
    mark 3
    ldr r0, dimValue
    strh r0, [r6]
    strh r0, [r7]
    mark 4 // the screens are dark
    mov r0, #120
    bl waitFrames
    mark 5 // the wait is over
    strh r8, [r6]
    strh r9, [r7]
    b menuDone

// ---------------------------------------------------------------- 2: one colour
layerColor:
    ldr r6, regDispcntB
    ldr r7, regPalB
    ldr r11, regPowcnt
    ldr r8, [r6]
    ldrh r9, [r7]
    ldrh r3, [r11]
    mark 3
    orr r0, r3, #0x200 // engine B on
    orr r0, r0, #1
    bic r0, r0, #0x8000 // on the upper screen
    strh r0, [r11]
    ldr r0, displayOnly
    str r0, [r6]
    ldr r0, colorGreen
    strh r0, [r7]
    mark 4 // the colour is on
    mov r0, #120
    bl waitFrames
    mark 5 // the wait is over
    strh r9, [r7]
    str r8, [r6]
    strh r3, [r11]
    b menuDone

// ---------------------------------------------------------------- 4: the reader of text files
// The DSpico draws the page (a text file of the sd card, as the guide of SuperFW shows it), the arm7 brings it
// 512 bytes at a time, this code puts it in vram bank H as the tiles of a background of engine B. Up / down move a
// line, left / right a screen, L / R a tenth of the text, B closes. What the arm7 is asked (word 1 of the mailbox,
// the argument in word 4): 0x100 open the file of the path in the block, 0x101 a move (the move of the firmware),
// 0x102 block n of the page into the buffer, 0x103 the end, 0x104 keep block n of bank H (the buffer) in the DSpico,
// 0x105 give block n of bank H back (into the buffer).
// r4 block, r5 exit block, r7 key register, r8 keys held before, r9 frames held, r10 the stack of the game (kept)
layerGuide:
    mark 3
    // The file first: when it cannot be opened nothing of the game is touched (no vram mode, no display).
    mov r0, #0x100
    mov r1, #0
    bl mboxRequest
    cmp r0, #1
    bne guideNoFile // no such file, not UTF-8, or the DSpico did not answer
    mark 4 // the file is open
    bl guideSave
    bl guideBackup // bank H into the DSpico: the display is not touched before that went well
    cmp r0, #1
    bne guideFail
    mark 5
    bl guideSet
    mark 6 // the display is set
    bl guideShow
    mark 7 // the first page is shown
    ldr r7, regKeys
    ldrh r8, [r7]
    mvn r8, r8
    bic r8, r8, #0xFC00
    mov r9, #0
guideLoop:
    mov r0, #1
    bl waitFrames
    ldrh r0, [r7]
    mvn r0, r0
    bic r0, r0, #0xFC00 // what is held now
    bic r1, r0, r8 // newly pressed
    cmp r0, r8
    movne r9, #0
    addeq r9, r9, #1
    mov r8, r0
    tst r1, #0x02 // B
    bne guideLeave
    // a held direction key goes on after a while: every third frame after 15
    mov r2, #0
    cmp r9, #15
    blt 1f
    cmp r9, #0x10000
    bge 1f
    sub r3, r9, #15
2:
    cmp r3, #3
    subge r3, r3, #3
    bge 2b
    cmp r3, #0
    andeq r2, r0, #0xF0
1:
    orr r1, r1, r2 // pressed, or repeating
    mov r6, #0
    tst r1, #0x40 // up: a line back
    movne r6, #2
    tst r1, #0x80 // down: a line on
    movne r6, #1
    tst r1, #0x20 // left: a screen back
    movne r6, #4
    tst r1, #0x10 // right: a screen on
    movne r6, #3
    tst r1, #0x200 // L
    movne r6, #9
    tst r1, #0x100 // R
    movne r6, #10
    cmp r6, #0
    beq guideLoop
    mov r0, #0x100
    add r0, r0, #1 // 0x101: a move
    mov r1, r6
    bl mboxRequest
    cmp r0, #1
    bne guideLoop
    bl guideShow
    b guideLoop
guideLeave:
    // wait until the key that closed it is let go, or the game sees it as its own
    mov r9, #180
1:
    mov r0, #1
    bl waitFrames
    ldr r7, regKeys
    ldrh r0, [r7]
    mvn r0, r0
    movs r0, r0, lsl #22 // the ten keys
    beq 2f
    subs r9, r9, #1
    bne 1b
2:
    bl guideRestoreH // bank H comes back from the DSpico
    bl guideRestoreDisplay
    mov r0, #0x100
    add r0, r0, #3 // 0x103: the end
    mov r1, #0
    bl mboxRequest
    b menuDone
guideNoFile:
    mov r0, #0x100
    add r0, r0, #3 // 0x103: the end
    mov r1, #0
    bl mboxRequest
    b menuDone
guideFail:
    // the backup did not work: bank H was only read, the game gets its vram bank mode back
    add r12, r4, #MENU_STATE
    ldr r0, regVramcntH
    ldrb r1, [r12, #0xC]
    strb r1, [r0]
    mov r0, #0x100
    add r0, r0, #3
    mov r1, #0
    bl mboxRequest
    b menuDone

// A request to the arm7 and its answer. r0 = the request (the word the arm7 acts on), r1 = the argument.
// Returns r0 = the result (1 = done, 0xEE = no answer in time). Keeps the rest.
mboxRequest:
    stmfd sp!, {r2, r3, r12, lr}
    add r12, r4, #MENU_MBOX
    mov r2, #0
    str r2, [r12, #8] // no result yet
    str r1, [r12, #16] // the argument
    str r0, [r12, #4] // the request, last: the arm7 looks at it
    mcr p15, 0, r12, c7, c10, 1
    mov r2, #0
    mcr p15, 0, r2, c7, c10, 4
    ldr r3, resultLimit
1:
    mcr p15, 0, r12, c7, c6, 1 // the arm7 writes the result behind the cache
    ldr r0, [r12, #8]
    cmp r0, #0
    bne 2f
    subs r3, r3, #1
    bne 1b
    mov r0, #0xEE
2:
    ldmfd sp!, {r2, r3, r12, pc}

// The buffer into memory (before the arm7 reads it) / out of the cache (after the arm7 wrote it). Keep all.
cleanBuf:
    stmfd sp!, {r0-r2}
    add r0, r4, #MENU_BUF
    mov r1, #16
1:
    mcr p15, 0, r0, c7, c10, 1
    add r0, r0, #32
    subs r1, r1, #1
    bne 1b
    mov r2, #0
    mcr p15, 0, r2, c7, c10, 4
    ldmfd sp!, {r0-r2}
    bx lr
invalBuf:
    stmfd sp!, {r0-r1}
    add r0, r4, #MENU_BUF
    mov r1, #16
1:
    mcr p15, 0, r0, c7, c6, 1
    add r0, r0, #32
    subs r1, r1, #1
    bne 1b
    ldmfd sp!, {r0-r1}
    bx lr

// What the display has now, to be put back: the power control, the display control of engine B, the background the
// reader takes (the highest one that is not on), its control, the brightness, the blending, the mode of bank H,
// the palette.
guideSave:
    stmfd sp!, {r0-r3, r12, lr}
    add r12, r4, #MENU_STATE
    ldr r0, regPowcnt
    ldrh r1, [r0]
    strh r1, [r12, #0x14]
    ldr r0, regDispcntB
    ldr r1, [r0]
    str r1, [r12, #0]
    mov r2, #3
1:
    mov r3, #1
    mov r3, r3, lsl r2
    mov r3, r3, lsl #8
    tst r1, r3
    beq 2f
    subs r2, r2, #1
    bpl 1b
    mov r2, #3
2:
    str r2, [r12, #0x10]
    ldr r0, regBgcntB
    add r0, r0, r2, lsl #1
    ldrh r3, [r0]
    strh r3, [r12, #4]
    ldr r0, regBrightB
    ldrh r3, [r0]
    strh r3, [r12, #8]
    ldr r0, regBldcntB
    ldrh r3, [r0]
    strh r3, [r12, #0xA]
    ldr r0, regVramcntH
    ldrb r3, [r0]
    strb r3, [r12, #0xC]
    ldr r0, regPalB
    add r1, r12, #0x20
    mov r2, #16
3:
    ldr r3, [r0], #4
    str r3, [r1], #4
    subs r2, r2, #1
    bne 3b
    ldmfd sp!, {r0-r3, r12, pc}

// Bank H as lcdc memory, and its first VRAM_H_BLOCKS blocks of 512 bytes to the DSpico. r0 = 1 when all went well.
guideBackup:
    stmfd sp!, {r6-r9, lr}
    ldr r0, regVramcntH
    mov r1, #0x80
    strb r1, [r0]
    mov r6, #0
1:
    ldr r7, vramHLcdc
    add r7, r7, r6, lsl #9
    add r8, r4, #MENU_BUF
    mov r9, #128
2:
    ldr r2, [r7], #4
    str r2, [r8], #4
    subs r9, r9, #1
    bne 2b
    bl cleanBuf
    mov r0, #0x100
    add r0, r0, #4 // 0x104: keep block r6
    mov r1, r6
    bl mboxRequest
    cmp r0, #1
    bne 9f
    add r6, r6, #1
    cmp r6, #VRAM_H_BLOCKS
    blt 1b
    mov r0, #1
    ldmfd sp!, {r6-r9, pc}
9:
    mov r0, #0
    ldmfd sp!, {r6-r9, pc}

// And back, a block at a time (bank H is lcdc memory then).
guideRestoreH:
    stmfd sp!, {r6-r9, lr}
    ldr r0, regVramcntH
    mov r1, #0x80
    strb r1, [r0]
    mov r6, #0
1:
    mov r0, #0x100
    add r0, r0, #5 // 0x105: block r6 back
    mov r1, r6
    bl mboxRequest
    cmp r0, #1
    bne 3f
    bl invalBuf
    ldr r7, vramHLcdc
    add r7, r7, r6, lsl #9
    add r8, r4, #MENU_BUF
    mov r9, #128
2:
    ldr r2, [r8], #4
    str r2, [r7], #4
    subs r9, r9, #1
    bne 2b
3:
    add r6, r6, #1
    cmp r6, #VRAM_H_BLOCKS
    blt 1b
    ldmfd sp!, {r6-r9, pc}

// The display for the reader: engine B on, on the upper screen, bank H as the background memory of engine B, the map
// is the tiles in order (32 x 24 entries of a 32 x 32 map at 0x6000 of the bank, the way the page is in order),
// the colours are 0 = the background and 15 = the text.
guideSet:
    stmfd sp!, {r0-r3, r12, lr}
    add r12, r4, #MENU_STATE
    ldr r0, regPowcnt
    ldrh r1, [r0]
    orr r1, r1, #0x200
    orr r1, r1, #1
    bic r1, r1, #0x8000
    strh r1, [r0]
    ldr r0, regVramcntH
    mov r1, #0x81
    strb r1, [r0]
    mov r1, #0
    ldr r0, regBrightB
    strh r1, [r0]
    ldr r0, regBldcntB
    strh r1, [r0]
    ldr r0, regPalB
    ldr r1, palBg
    strh r1, [r0]
    ldr r1, palFg
    strh r1, [r0, #30]
    ldr r0, tilesBase
    add r0, r0, #0x6000
    mov r1, #0x10000 // the entries 0 and 1 (two entries a word)
    ldr r3, mapEntries
    mov r2, #(32 * 32 / 2)
1:
    str r1, [r0], #4
    add r1, r1, r3 // two entries on
    subs r2, r2, #1
    bne 1b
    ldr r2, [r12, #0x10] // the background engine B uses
    ldr r0, regBg0hofs
    add r0, r0, r2, lsl #2
    mov r1, #0
    strh r1, [r0]
    strh r1, [r0, #2]
    ldr r0, regBgcntB
    add r0, r0, r2, lsl #1
    mov r1, #0xC00 // the tiles from the start of the bank, the map at 0x6000
    strh r1, [r0]
    ldr r0, regDispcntB
    ldr r1, displayOnly
    mov r3, #0x100
    orr r1, r1, r3, lsl r2
    str r1, [r0]
    ldmfd sp!, {r0-r3, r12, pc}

// The display as it was (bank H is given back before this).
guideRestoreDisplay:
    stmfd sp!, {r0-r3, r12, lr}
    add r12, r4, #MENU_STATE
    ldr r0, regDispcntB
    ldr r1, [r12, #0]
    str r1, [r0]
    ldr r2, [r12, #0x10]
    ldr r0, regBgcntB
    add r0, r0, r2, lsl #1
    ldrh r1, [r12, #4]
    strh r1, [r0]
    ldr r0, regBrightB
    ldrh r1, [r12, #8]
    strh r1, [r0]
    ldr r0, regBldcntB
    ldrh r1, [r12, #0xA]
    strh r1, [r0]
    ldr r0, regPalB
    add r1, r12, #0x20
    mov r2, #16
1:
    ldr r3, [r1], #4
    str r3, [r0], #4
    subs r2, r2, #1
    bne 1b
    ldr r0, regVramcntH
    ldrb r1, [r12, #0xC]
    strb r1, [r0]
    ldr r0, regPowcnt
    ldrh r1, [r12, #0x14]
    strh r1, [r0]
    ldmfd sp!, {r0-r3, r12, pc}

// Asks for the page, a block at a time, and puts it in the tiles of the background.
guideShow:
    stmfd sp!, {r6-r9, lr}
    mov r6, #0
1:
    mov r0, #0x100
    add r0, r0, #2 // 0x102: block r6 of the page
    mov r1, r6
    bl mboxRequest
    cmp r0, #1
    bne 9f
    bl invalBuf // what the arm7 brought is in memory, not in the cache
    ldr r7, tilesBase
    add r7, r7, r6, lsl #9
    add r8, r4, #MENU_BUF
    mov r9, #128
2:
    ldr r2, [r8], #4
    str r2, [r7], #4
    subs r9, r9, #1
    bne 2b
    add r6, r6, #1
    cmp r6, #48
    blt 1b
9:
    ldmfd sp!, {r6-r9, pc}

.balign 4
magicDone:    .word 0x4B524153 // EXIT_REQUEST_PARK_MAGIC + 3
regVcount:    .word 0x04000006
regKeys:      .word 0x04000130
regBrightA:   .word 0x0400006C
regBrightB:   .word 0x0400106C
regDispcntB:  .word 0x04001000
regBgcntB:    .word 0x04001008
regBg0hofs:   .word 0x04001010
regBldcntB:   .word 0x04001050
regPowcnt:    .word 0x04000304
regVramcntH:  .word 0x04000248
regPalB:      .word 0x05000400
vramHLcdc:    .word 0x06898000
tilesBase:    .word 0x06200000
displayOnly:  .word 0x00010000
dimValue:     .word 0x800C // fade to black, 12 of 16
colorGreen:   .word 0x03E0
palBg:        .word 0x2800
palFg:        .word 0x7FFF
spinLimit:    .word 2000000
resultLimit:  .word 20000000
mapEntries:   .word 0x00020002 // two entries on (the tile numbers go up by one a halfword)

.pool
.end
