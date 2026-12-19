#pragma once
#include "sections.h"

DEFINE_SECTION_SYMBOLS(patch_menu_arm9);

/// @brief The size of the block of main memory kept back for the in-game menu of the arm9, and
///        how much of it is code (see MenuArm9PatchCode.s for the layout).
#define MENU_BLOCK_SIZE 0x10000
#define MENU_CODE_MAX   0x2000

extern "C" void patch_menu_arm9_entry(void);
