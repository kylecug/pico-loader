#pragma once
#include "sections.h"
#include "patches/PatchCode.h"

DEFINE_SECTION_SYMBOLS(patch_igm_arm7);

extern "C" void patch_igm_arm7_entry(void);

/// @brief The block of main memory of the in-game menu of the arm9 (0: there is none).
extern u32 patch_igm_arm7_menu_block;
extern u32 patch_igm_arm7_menu_diag;

/// @brief Where the arm9's wait piece keeps the address of that menu, to check it.
extern u32 patch_igm_arm7_menu_literal;

/// @brief The memory backup rehearsal of the in-game menu (see IgmArm7PatchCode.s). A patch of its
///        own, so that the exit combo keeps the size it had when the arm7 patch heap is tight.
class IgmArm7PatchCode : public PatchCode
{
public:
    explicit IgmArm7PatchCode(PatchHeap& patchHeap)
        : PatchCode(SECTION_START(patch_igm_arm7), SECTION_SIZE(patch_igm_arm7), patchHeap)
    {
    }

    const void* GetEntryFunction() const
    {
        return GetAddressAtTarget((void*)patch_igm_arm7_entry);
    }
};
