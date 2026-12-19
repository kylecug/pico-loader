#pragma once
#include "../PatchCode.h"
#include "sections.h"

DEFINE_SECTION_SYMBOLS(patch_exitcombo_hook);
DEFINE_SECTION_SYMBOLS(patch_exitcombo_check);
DEFINE_SECTION_SYMBOLS(patch_exitcombo_wait);
DEFINE_SECTION_SYMBOLS(patch_exitcombo_teardown);
DEFINE_SECTION_SYMBOLS(patch_exitcombo_menustub);

extern "C" void patch_exitcombo_hook_entry(void);
extern "C" void patch_exitcombo_check_entry(void);
extern "C" void patch_exitcombo_wait_entry(void);
extern "C" void patch_exitcombo_teardown_entry(void);
extern "C" void patch_exitcombo_menustub_entry(void);

extern u32 patch_exitcombo_hook_block_address;
extern u32 patch_exitcombo_hook_check_address;
extern u32 patch_exitcombo_hook_table_address;
extern u32 patch_exitcombo_hook_return_address;
extern u32 patch_exitcombo_check_wait_address;
extern u32 patch_exitcombo_wait_teardown_address;
extern u32 patch_exitcombo_wait_menu_address;
extern u32 patch_exitcombo_menustub_block_address;
extern u32 patch_exitcombo_teardown_resetpool_address;
extern u32 patch_exitcombo_teardown_bootloaderbinaries_address;

/// @brief Last piece of the exit: takes the card back, stops the dma and enters
///        the reboot code.
class ExitComboTeardownPatchCode : public PatchCode
{
public:
    ExitComboTeardownPatchCode(PatchHeap& patchHeap, const void* resetPool, const void* bootLoaderBinaries)
        : PatchCode(SECTION_START(patch_exitcombo_teardown), SECTION_SIZE(patch_exitcombo_teardown), patchHeap)
    {
        patch_exitcombo_teardown_resetpool_address = (u32)resetPool;
        patch_exitcombo_teardown_bootloaderbinaries_address = (u32)bootLoaderBinaries;
    }

    const void* GetEntryFunction() const
    {
        return GetAddressAtTarget((void*)patch_exitcombo_teardown_entry);
    }
};

/// @brief Waits for the arm7 to park, or takes the request back when it cancels.
class ExitComboWaitPatchCode : public PatchCode
{
public:
    ExitComboWaitPatchCode(PatchHeap& patchHeap, const ExitComboTeardownPatchCode* teardown)
        : PatchCode(SECTION_START(patch_exitcombo_wait), SECTION_SIZE(patch_exitcombo_wait), patchHeap)
    {
        patch_exitcombo_wait_teardown_address = (u32)teardown->GetEntryFunction();
    }

    const void* GetEntryFunction() const
    {
        return GetAddressAtTarget((void*)patch_exitcombo_wait_entry);
    }

    /// @brief Where the address of the menu goes, in the copy of this piece (once it is known).
    u32* GetMenuLiteral() const
    {
        return (u32*)GetAddressAtTarget((void*)&patch_exitcombo_wait_menu_address);
    }
};

/// @brief Waits for a vblank between card operations, then asks the arm7 to stop.
class ExitComboCheckPatchCode : public PatchCode
{
public:
    ExitComboCheckPatchCode(PatchHeap& patchHeap, const ExitComboWaitPatchCode* wait)
        : PatchCode(SECTION_START(patch_exitcombo_check), SECTION_SIZE(patch_exitcombo_check), patchHeap)
    {
        patch_exitcombo_check_wait_address = (u32)wait->GetEntryFunction();
    }

    const void* GetEntryFunction() const
    {
        return GetAddressAtTarget((void*)patch_exitcombo_check_entry);
    }
};

/// @brief The piece the irq dispatcher jumps to: looks for the combo on a vblank
///        and runs the displaced dispatcher tail.
class ExitComboHookPatchCode : public PatchCode
{
public:
    ExitComboHookPatchCode(PatchHeap& patchHeap, u32 blockAddress, const ExitComboCheckPatchCode* check,
        u32 irqTableAddress, u32 irqReturnAddress)
        : PatchCode(SECTION_START(patch_exitcombo_hook), SECTION_SIZE(patch_exitcombo_hook), patchHeap)
    {
        patch_exitcombo_hook_block_address = blockAddress;
        patch_exitcombo_hook_check_address = (u32)check->GetEntryFunction();
        patch_exitcombo_hook_table_address = irqTableAddress;
        patch_exitcombo_hook_return_address = irqReturnAddress;
    }

    const void* GetEntryFunction() const
    {
        return GetAddressAtTarget((void*)patch_exitcombo_hook_entry);
    }
};

/// @brief An optional piece: opens the memory protection of the arm9 for the block of main memory of the
///        menu, runs the menu and puts the protection back (see ExitComboPatchCode.s).
class ExitComboMenuStubPatchCode : public PatchCode
{
public:
    explicit ExitComboMenuStubPatchCode(PatchHeap& patchHeap)
        : PatchCode(SECTION_START(patch_exitcombo_menustub), SECTION_SIZE(patch_exitcombo_menustub), patchHeap)
    {
    }

    const void* GetEntryFunction() const
    {
        return GetAddressAtTarget((void*)patch_exitcombo_menustub_entry);
    }

    /// @brief Where the address of the block goes, in the copy of this piece (once it is known).
    u32* GetBlockLiteral() const
    {
        return (u32*)GetAddressAtTarget((void*)&patch_exitcombo_menustub_block_address);
    }
};
