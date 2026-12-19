.cpu arm7tdmi
.section "patch_exitcombo_arm7", "ax"
.syntax unified
.arm

// Resident arm7 half of the in-game exit to the launcher.
//
// Reached through ldr pc from the first instruction of the SDK irq dispatcher
// tail, so r0 holds the irq index and the original r1/lr loads did not run yet.
// The bios saved r0-r3, r12 and lr before entering the dispatcher, so those are
// free to use; r4-r11 must be preserved.
//
// A game that samples the microphone runs on the sdk's nested irq handler
// instead, which reaches the handlers straight from the irq table without
// passing the dispatcher tail. Its dispatch point is hooked as well, with the
// handler about to be called already in r0. Both ways in share the detection
// below, and lr tells dispatch which displaced instructions to make up for.
//
// This half owns the whole combo detection, because the arm7 patch heap has
// hundreds of bytes to spare while the arm9 one barely has room for the reboot
// path. It also means a missing arm9 patch cannot hang anything: without it
// nobody ever answers the request and the combo simply does nothing.
.global patch_exitcombo_arm7_prioentry
.type patch_exitcombo_arm7_prioentry, %function
patch_exitcombo_arm7_prioentry:
    ldr r1, patch_exitcombo_arm7_table_address
    ldr r1, [r1] // entry 0 of the irq table, the vblank handler
    cmp r0, r1
    bne prioDispatch
    stmfd sp!, {r0}
    mov r0, #0 // the vblank index, as the dispatcher tail would have it
    mov lr, #1
    b common

.global patch_exitcombo_arm7_entry
.type patch_exitcombo_arm7_entry, %function
patch_exitcombo_arm7_entry:
    mov lr, #0
common:
    cmp r0, #0 // irq index 0 = vblank
    bne dispatch

    // the state words below: hold counter, request age and the save state the
    // wrappers at the end keep; the save cooldown loses a frame every vblank
    adr r12, holdCounter
    ldr r2, [r12, #16] // saveCooldown
    subs r2, r2, #1
    strhs r2, [r12, #16]

    ldr r1, patch_exitcombo_arm7_block_address

    // Has the arm9 taken the request and asked us to get out of the way? This
    // comes first, whatever this side was doing: the arm9 is waiting with its
    // irqs off and only an answer from here lets it go on. A save since the
    // request went out, or one still settling, means not now: cancel, and the
    // request goes out again once the saves are quiet.
    ldr r2, [r1] // exit_request_block_t::requestMagic
    ldr r3, requestMagic
    cmp r2, r3
    bne notTaken
    ldr r2, [r12, #8] // saveBusy
    ldr r3, [r12, #12] // savedSinceRequest
    orr r2, r2, r3
    ldr r3, [r12, #16] // saveCooldown
    orrs r2, r2, r3
    beq pause
    ldr r2, parkMagic
    add r2, r2, #1 // EXIT_REQUEST_CANCEL_MAGIC
    str r2, [r1, #0x0C] // exit_request_block_t::comboMagic
    b dispatch

notTaken:
    // only armed when the loader stored a valid launcher path
    ldr r2, [r1, #4] // exit_request_block_t::pathMagic
    ldr r3, pathMagic
    cmp r2, r3
    bne dispatch

    ldr r2, [r12, #4] // requestFrames, 0 while there is no request
    cmp r2, #0
    beq noRequest

    // The request only goes out between saves, and the arm9 only takes it
    // between card operations. Give up after about five seconds without a gap,
    // and the combo has to be held again.
    add r2, r2, #1
    str r2, [r12, #4]
    cmp r2, #300
    bhs dropRequest

    ldr r2, [r1, #0x0C] // exit_request_block_t::comboMagic
    ldr r3, comboMagic
    cmp r2, r3
    bne notOut
    // out, but a save has started since: take it back until the saves are quiet
    ldr r2, [r12, #12] // savedSinceRequest
    cmp r2, #0
    movne r2, #0
    strne r2, [r1, #0x0C] // exit_request_block_t::comboMagic
    b dispatch

notOut:
    // send it out once no save has run for a while
    ldr r2, [r12, #8] // saveBusy
    ldr r3, [r12, #16] // saveCooldown
    orrs r2, r2, r3
    bne dispatch
    str r2, [r12, #12] // savedSinceRequest
    ldr r2, comboMagic
    str r2, [r1, #0x0C] // exit_request_block_t::comboMagic
    b dispatch

dropRequest:
    mov r2, #0
    str r2, [r12, #4] // requestFrames
    str r2, [r12] // holdCounter
    str r2, [r1, #0x0C] // exit_request_block_t::comboMagic
    b dispatch

noRequest:
    ldr r2, regKeyInput
    ldr r2, [r2] // masked below, so the keycnt half is discarded
    ldr r3, patch_exitcombo_arm7_combo_mask
    ands r2, r2, r3 // keys are active low, 0 = whole combo held
    bne notHeld

    ldr r2, [r12]
    add r2, r2, #1
    str r2, [r12]
    cmp r2, #30 // half a second; signed, so a negative count (see pauseResume) holds off
    blt dispatch

    // ask for the menu and carry on: pausing happens once the arm9 answers, so a
    // game running without an arm9 patch is never left with a dead arm7
    mov r2, #1
    str r2, [r12, #4] // requestFrames, it goes out on a quiet vblank
    b dispatch

notHeld:
    mov r2, #0
    str r2, [r12]
    b dispatch

pause:
    // The in-game menu, for now an empty one: the game stops here, in this irq, and
    // waits for a key. The arm9 is spinning in its own irq (its wait piece), and
    // only leaves when comboMagic changes: CANCEL lets the game go on, PARK takes it
    // to the launcher. Nothing is stopped for good: the dma and the timers go on,
    // the sound is muted and put back, and the wait loop lives in arm7 wram for the
    // same reason as the park loop. What it covers is kept and put back.
    //
    // First a rehearsal of the memory backup the menu will need (patch_igm_arm7, a patch
    // of its own that only goes in when the patch heap has room for it): a piece of main
    // memory goes to the DSpico, comes back and is compared, nothing of the game is
    // changed. Without a DSpico that answers, or when anything differs, the game
    // goes on at once; when it passes there is a short beep before the menu opens.
    stmfd sp!, {r4-r11, lr}
    // Muted by the master volume only: with the master enable bit cleared as well the sound unit
    // stopped for the whole pause, and Mario Kart DS crackled for a while after the game went on.
    adrl r12, savedSound
    ldr r3, regSoundCnt
    ldrh r2, [r3]
    str r2, [r12]
    bic r2, r2, #0x7F
    strh r2, [r3]

    bl pauseBeep // a short tone: the menu is open (it is part of this patch, whatever else is in)

    ldr r0, patch_exitcombo_arm7_igm_address
    cmp r0, #0
    beq 3f // no room for the rehearsal in the patch heap of this game: pause without it
    ldr r1, patch_exitcombo_arm7_block_address // r1 = the exit request block, for the rehearsal
    mov lr, pc
    bx r0
    b 4f
3:
    mov r0, #1
4:
    ldr r1, patch_exitcombo_arm7_block_address
    cmp r0, #0
    beq pauseFinish // not now: nothing was touched, back to the game

    // keep what lies where the loop goes (savedWram follows savedSound)
    adrl r12, savedSound
    ldr r3, parkWaitAddress
    add r12, r12, #4
    mov r2, #(pauseBlockEnd - pauseBlock) / 4
1:
    ldr r0, [r3], #4
    str r0, [r12], #4
    subs r2, r2, #1
    bne 1b

    // copy the loop, then fill the values it reads from its own copy
    adrl r0, pauseBlock
    ldr r3, parkWaitAddress
    mov r2, #(pauseBlockEnd - pauseBlock) / 4
2:
    ldr r12, [r0], #4
    str r12, [r3], #4
    subs r2, r2, #1
    bne 2b

    ldr r3, parkWaitAddress
    ldr r0, patch_exitcombo_arm7_combo_mask
    str r0, [r3, #(pwMask - pauseBlock)]
    orr r0, r0, #6 // B and Select, active low like the rest
    str r0, [r3, #(pwMaskBS - pauseBlock)]
    adrl r0, pauseResume
    str r0, [r3, #(pwResume - pauseBlock)]
    adrl r0, pauseExit
    str r0, [r3, #(pwExit - pauseBlock)]
    bx r3 // r1 = block, the rest of the frame stays on the stack for the way back

// The wait loop, copied to arm7 wram, so nothing pc relative but its own words.
// Waits for the combo, B and Select to be let go, then for one of them: the combo
// again or B go back to the game, Select to the launcher.
.balign 4
pauseBlock:
    ldr r3, pwKeyReg
    ldr r0, pwMask
    ldr r12, pwMaskBS
1:
    ldr r2, [r3]
    and r2, r2, r12
    cmp r2, r12
    bne 1b // while any of them is held
2:
    ldr r2, [r3]
    tst r2, r0
    beq 3f // the whole combo, again
    tst r2, #2
    beq 3f // B
    tst r2, #4
    beq 4f // Select
    b 2b
3:
    ldr pc, pwResume
4:
    ldr pc, pwExit
pwKeyReg:
    .word 0x04000130
pwMask:
    .word 0
pwMaskBS:
    .word 0
pwResume:
    .word 0
pwExit:
    .word 0
pauseBlockEnd:

pauseResume:
    // back in the resident code: put back what the loop covered
    adrl r12, savedSound
    add r12, r12, #4
    ldr r3, parkWaitAddress
    mov r2, #(pauseBlockEnd - pauseBlock) / 4
1:
    ldr r0, [r12], #4
    str r0, [r3], #4
    subs r2, r2, #1
    bne 1b
    ldr r1, patch_exitcombo_arm7_block_address

pauseFinish:
    // the sound, then the registers of the frame pause pushed
    adrl r12, savedSound
    ldr r2, [r12]
    ldr r3, regSoundCnt
    strh r2, [r3]

    // Hold off a new request until the keys were let go (the count only starts at
    // 0 again then), drop the one that was pending, and let the arm9 go on: it takes
    // CANCEL for a request it should give back.
    adrl r12, holdCounter
    ldr r2, holdOff
    str r2, [r12]
    mov r2, #0
    str r2, [r12, #4] // requestFrames
    // The vblanks that came during the pause are still pending, so the next one runs
    // as soon as this irq ends, well before the arm9 has taken the request back.
    // Seeing it there it would pause again: take it back here, the arm9 does too.
    str r2, [r1] // exit_request_block_t::requestMagic
    ldr r2, parkMagic
    add r2, r2, #1 // EXIT_REQUEST_CANCEL_MAGIC
    str r2, [r1, #0x0C] // exit_request_block_t::comboMagic
    ldmfd sp!, {r4-r11, lr}
    mov r0, #0 // the vblank index, for dispatch
    b dispatch

pauseExit:
    b park

// A short tone, 800 Hz for about 0.2 s, on the psg channel 8, then muted again by the master volume.
// Uses r0, r2, r3.
pauseBeep:
    ldr r3, regSoundCnt
    ldr r2, beepMaster
    strh r2, [r3]
    ldr r3, beepChannel
    ldr r2, beepTone
    strh r2, [r3, #8]
    ldr r2, beepStart
    str r2, [r3]
    ldr r0, beepLength
1:
    subs r0, r0, #1
    bne 1b
    mov r2, #0
    str r2, [r3]
    ldr r3, regSoundCnt
    ldrh r2, [r3]
    bic r2, r2, #0x7F
    strh r2, [r3]
    bx lr


park:
    // Quiesce this cpu. Everything left out here is reinitialised by Pico Loader
    // itself on boot: irq enable/flags, the irq vector table, the fifo and the
    // individual sound channels. Stopping dma is the one thing nothing else does
    // in time, and the master sound register is silenced so the handover is quiet.
    mov r2, #0
    ldr r3, regIme
    str r2, [r3]
    ldr r3, regDmaBase
    str r2, [r3, #0x08] // DMA0CNT
    str r2, [r3, #0x14] // DMA1CNT
    str r2, [r3, #0x20] // DMA2CNT
    str r2, [r3, #0x2C] // DMA3CNT
    ldr r3, regSoundCnt
    strh r2, [r3]

    // Wait from arm7 wram, never from main memory. Pico Loader boots games with
    // main memory priority on the arm7 (EXMEMCNT bit 15), and a loop fetching its
    // opcodes from there asks again before the memory is free, so the arm9 would
    // never get another access and could not reload Pico Loader. The stub is in
    // main memory when the game leaves too little arm7 wram for the patch heap.
    // The game is never resumed, so its wram and r4-r12 are free to use.
    adr r0, parkWait
    ldmia r0, {r4-r12}
    ldr r0, parkWaitAddress
    stmia r0, {r4-r12}

    // Tell the arm9 we are out of the way, wait for it to finish reloading Pico
    // Loader, then release it and jump. The reboot code waits on the same three
    // step sync the sdk reset handler speaks, so it is unchanged. The arm9 stub
    // itself waits on PARK instead: it cannot rely on the sync the game left.
    ldr r3, regIpcSync
    mov r2, #1
    strb r2, [r3, #1] // sync out = 1, parked
    ldr r2, parkMagic
    str r2, [r1, #0x0C] // exit_request_block_t::comboMagic
    bx r0

// Runs from its copy in arm7 wram, so nothing pc relative. r3 = REG_IPC_SYNC.
parkWait:
1:
    ldrb r2, [r3]
    cmp r2, #1
    bne 1b // while ipc sync from arm9 is not 1

    mov r2, #0
    strb r2, [r3, #1] // sync out = 0, released

    // We were entered from an irq, so leave irq mode before handing over.
    // System mode specifically: Pico Loader's arm7 crt0 sets up only the stack
    // pointer of whatever mode it is entered in, and libtwl's thread switcher
    // saves and restores the user bank one, so it has to run as a system mode
    // thread. That is also the mode the other ways into the loader arrive in.
    msr cpsr_c, #0xDF // system mode, irqs off
    mov r0, #0x06000000 // vram c, mapped to the arm7 by the arm9 side
    ldr r0, [r0] // pload_header7_t::entryPoint
    bx r0
parkWaitEnd:
.if parkWaitEnd - parkWait != 9 * 4
.error "parkWait is copied as nine words"
.endif

dispatch:
    cmp lr, #0
    bne prioReturn

    // the dispatcher tail displaced by the hook
    ldr r1, patch_exitcombo_arm7_table_address
    ldr r0, [r1, r0, lsl #2]
    ldr lr, patch_exitcombo_arm7_return_address
    bx r0

prioReturn:
    ldmfd sp!, {r0}
prioDispatch:
    // the nested handler's dispatch displaced by the other hook: it keeps the
    // irq enable word and calls the handler. The handler is the irq vector for
    // as long as it runs, so the return point is that plus a fixed distance.
    mov r12, #0x04000000
    ldr r1, [r12, #0x210] // REG_IE
    stmfd sp!, {r1}
    ldr lr, regIrqVector
    ldr lr, [lr]
    ldr r1, patch_exitcombo_arm7_prioreturn_offset
    add lr, lr, r1
    bx r0

// The loader's save code reaches the sd card through these two instead of the
// platform routines, in the games that get the exit. They mark a save as running
// and as having happened since the request went out, and on the way back start
// the cooldown before clearing the running mark, so a vblank in between still
// sees the save. Thumb, because the platform routines return with a thumb pop.
.thumb
.global patch_exitcombo_arm7_sdread
.type patch_exitcombo_arm7_sdread, %function
patch_exitcombo_arm7_sdread:
    ldr r3, patch_exitcombo_arm7_sdread_address
    b saveCall

.global patch_exitcombo_arm7_sdwrite
.type patch_exitcombo_arm7_sdwrite, %function
patch_exitcombo_arm7_sdwrite:
    ldr r3, patch_exitcombo_arm7_sdwrite_address
saveCall:
    push {r4, r5, lr}
    adr r4, saveBusy
    movs r5, #1
    str r5, [r4] // saveBusy
    str r5, [r4, #4] // savedSinceRequest
    bl callR3
    adr r4, saveBusy
    movs r5, #10
    str r5, [r4, #8] // saveCooldown, a sixth of a second
    movs r5, #0
    str r5, [r4] // saveBusy
    pop {r4, r5}
    pop {r3}
    bx r3

callR3:
    bx r3

.balign 4

regKeyInput:
    .word 0x04000130

.global patch_exitcombo_arm7_combo_mask
patch_exitcombo_arm7_combo_mask:
    .word 0x0300 // L | R until the patch sets it

regIme:
    .word 0x04000208

regDmaBase:
    .word 0x040000B0

regSoundCnt:
    .word 0x04000500
beepMaster:
    .word 0x807F // master on, full volume
beepChannel:
    .word 0x04000480 // psg channel 8
beepTone:
    .word 0xF5C6 // 800 Hz
beepStart:
    .word 0xE440007F // start, psg, duty, centre, full volume
beepLength:
    .word 1600000

regIpcSync:
    .word 0x04000180

// The bottom of the game's arm7 stacks, right above its wram arena. Arm7Patcher
// only puts the patch heap in arm7 wram when it ends 0x2100 bytes below this.
parkWaitAddress:
    .word 0x0380F780

regIrqVector:
    .word 0x0380FFFC

requestMagic:
    .word 0x54495845 // EXIT_REQUEST_REQUEST_MAGIC

pathMagic:
    .word 0x58454C50 // EXIT_REQUEST_PATH_MAGIC

comboMagic:
    .word 0x424D4F43 // EXIT_REQUEST_COMBO_MAGIC

parkMagic:
    .word 0x4B524150 // EXIT_REQUEST_PARK_MAGIC

holdCounter:
    .word 0

requestFrames:
    .word 0

saveBusy:
    .word 0

savedSinceRequest:
    .word 0

saveCooldown:
    .word 0

savedSound:
    .word 0

// what the pause loop covers in arm7 wram, one word per word of the loop
savedWram:
    .fill (pauseBlockEnd - pauseBlock) / 4, 4, 0

holdOff:
    .word -1000000

.global patch_exitcombo_arm7_block_address
patch_exitcombo_arm7_block_address:
    .word 0

.global patch_exitcombo_arm7_table_address
patch_exitcombo_arm7_table_address:
    .word 0

.global patch_exitcombo_arm7_return_address
patch_exitcombo_arm7_return_address:
    .word 0

.global patch_exitcombo_arm7_prioreturn_offset
patch_exitcombo_arm7_prioreturn_offset:
    .word 0

.global patch_exitcombo_arm7_sdread_address
patch_exitcombo_arm7_sdread_address:
    .word 0

.global patch_exitcombo_arm7_sdwrite_address
patch_exitcombo_arm7_sdwrite_address:
    .word 0

.global patch_exitcombo_arm7_igm_address
patch_exitcombo_arm7_igm_address:
    .word 0 // the rehearsal in the patch heap, 0 when it did not fit

.pool
.end
