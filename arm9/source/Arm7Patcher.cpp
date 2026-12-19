#include "common.h"
#include <string.h>
#include <libtwl/mem/memNtrWram.h>
#include "ModuleParamsLocator.h"
#include "SdkVersion.h"
#include "sharedMemory.h"
#include "gameCode.h"
#include "ipcCommands.h"
#include "cache.h"
#include "errorDisplay/ErrorDisplay.h"
#include "patches/PatchCollection.h"
#include "patches/PatchContext.h"
#include "patches/platform/LoaderPlatform.h"
#include "patches/arm7/sdk2to4/CardiTaskThreadPatch.h"
#include "patches/arm7/sdk5/BannerSavePatch.h"
#include "patches/arm7/sdk5/CardiDoTaskFromArm9Patch.h"
#include "patches/arm7/OsGetInitArenaLoPatch.h"
#include "patches/arm7/DisableArm7WramClearPatch.h"
#include "patches/arm7/sdk5/Sdk5DsiSdCardRedirectPatch.h"
#include "patches/arm7/PokemonDownloaderArm7Patch.h"
#include "patches/arm7/cheats/CheatEnginePatch.h"
#include "patches/arm7/ReadUserInfoLanguagePatch.h"
#include "patches/arm7/ExitComboArm7Patch.h"
#include "patches/arm7/DsiBiosPitchTablePatch.h"
#include "patches/DsiBiosLz77SwiPatch.h"
#include "Arm7Patcher.h"
#include "patches/arm9/MenuArm9PatchCode.h"
#include "patches/arm9/ExitComboPatch.h"

static u32 correctAddress(u32 address, bool runInDSiMode)
{
    // A DSi rom that falls back to DS mode needs the 0x023... form as well,
    // the game reads its arena in 4MB mode.
    if (gIsDsiMode && !runInDSiMode)
    {
        return address & ~0xC00000; // 0x023...
    }
    else
    {
        return address | 0x800000; // make sure it ends up in the right place while in 16MB mode
    }
}

static u32 sPatchSpaceSize = 0x840;
u32 gMenuBlockAddress = 0;
// why there is no block (1 the exit combo of the arm9 is not in, 2 the menu stub is not in, 3 the menu code is too
// big, 4 the block does not fit below the shared memory) in the low byte, the start of the arena of the arm7
// folded into the 4 MiB and counted in 4 KiB in the rest: the arm7 tells it by tones when there is no block
u32 gMenuBlockDiag = 0;

u32 Arm7Patcher::GetMenuBlock()
{
    return gMenuBlockAddress;
}

u32 Arm7Patcher::GetPatchSpaceSize()
{
    return sPatchSpaceSize;
}

void* Arm7Patcher::ApplyPatches(const LoaderPlatform* loaderPlatform, u32 cheatsLength, u32 languageOverride,
    void*& cheatsPtr, char*& bannerSavePathPtr, bool exitComboArm9Installed, bool& exitComboArm7Installed,
    bool runInDSiMode, bool keepDsiBios) const
{
    cheatsPtr = nullptr;
    exitComboArm7Installed = false;
    auto romHeader = (const nds_header_ntr_t*)TWL_SHARED_MEMORY->ntrSharedMem.romHeader;
    auto twlRomHeader = (const nds_header_twl_t*)TWL_SHARED_MEMORY->twlRomHeader;
    ModuleParamsLocator moduleParamsLocator;
    auto moduleParams = moduleParamsLocator.FindModuleParams(romHeader);
    SdkVersion sdkVersion = moduleParams ? moduleParams->sdkVersion : 0u;
    if (!moduleParams && romHeader->gameCode == GAMECODE("AS2E"))
    {
        // Spider-Man 2 (USA) is probably the only game without module params
        sdkVersion = 0x02004F50;
    }
    std::unique_ptr<IAutoloadAdjuster> arm7Autoload; // TODO unused
    std::unique_ptr<IAutoloadAdjuster> arm7iAutoload;
    if (runInDSiMode)
    {
        auto arm7iModuleParams = (const module_params_twl_t*)(twlRomHeader->arm7LoadAddress + twlRomHeader->arm7iModuleParamsAddress);
        arm7iAutoload = std::make_unique<AutoloadAdjuster<autoload_list_entry_sdk5_t>>(
            (autoload_list_entry_sdk5_t*)arm7iModuleParams->autoloadListStart,
            (autoload_list_entry_sdk5_t*)arm7iModuleParams->autoloadListEnd,
            arm7iModuleParams->autoloadStart);
    }
    PatchCollection patchCollection;
    LOG_DEBUG("Arm7 region: 0x%x - 0x%x\n", romHeader->arm7LoadAddress, romHeader->arm7LoadAddress + romHeader->arm7Size);
    PatchContext patchContext
    {
        (void*)romHeader->arm7LoadAddress,
        romHeader->arm7Size,
        std::move(arm7Autoload),
        (romHeader->SupportsDsiMode()) ? (void*)twlRomHeader->arm7iLoadAddress : nullptr,
        (romHeader->SupportsDsiMode()) ? twlRomHeader->arm7iSize : 0,
        std::move(arm7iAutoload),
        sdkVersion,
        romHeader->gameCode,
        romHeader->softwareVersion,
        loaderPlatform
    };
    void* patchSpaceStart = nullptr;
    if (sdkVersion != 0)
    {
        mem_setNtrWramMapping(MEM_NTR_WRAM_ARM9, MEM_NTR_WRAM_ARM9);
        auto arm7ArenaPatch = new OsGetInitArenaLoPatch();
        patchCollection.AddPatch(arm7ArenaPatch);

        if (!arm7ArenaPatch->FindPatchTarget(patchContext))
        {
            ErrorDisplay().PrintError("Failed to apply arm7 patches.");
        }

        // 0x40 over upstream's 0x800, so the exit combo still fits after cheats and a game language.
        // The menu's memory backup rehearsal needs more (patch_igm_arm7, behind the exit combo), but
        // only where the larger space fits in the arm7 wram: when the patch space goes to main
        // memory it keeps the size the games were tested with, as it moves the arena of the arm7 up
        // by that much. (A build with the larger space and the exit combo of before the rehearsal
        // ran the same games as the smaller one.) The exit combo and the rehearsal give up when
        // they do not fit.
        const u32 arm7PatchSpaceSizeBase = 0x840;
        const u32 arm7PatchSpaceSizeMenu = 0xF00;
        void* privateWramHeapStart = arm7ArenaPatch->GetArm7PrivateWramArenaLo();
        u32 mainMemoryArenaLo = (u32)arm7ArenaPatch->GetMainMemoryArenaLo();
        u32 arm7PatchSpaceSize = arm7PatchSpaceSizeBase;
        if (0x0380F780 - (u32)privateWramHeapStart - 0x2100 >= arm7PatchSpaceSizeMenu)
        {
            arm7PatchSpaceSize = arm7PatchSpaceSizeMenu;
        }
        if (0x0380F780 - (u32)privateWramHeapStart - 0x2100 >= arm7PatchSpaceSize)
        {
            patchSpaceStart = privateWramHeapStart;
            arm7ArenaPatch->SetArm7PrivateWramArenaLo((u8*)patchSpaceStart + arm7PatchSpaceSize);
        }
        else
        {
            LOG_DEBUG("Arm 7 patches placed in main memory\n");
            patchSpaceStart = (void*)correctAddress(mainMemoryArenaLo, runInDSiMode);
            mainMemoryArenaLo += arm7PatchSpaceSize;
        }

        sPatchSpaceSize = arm7PatchSpaceSize;
        patchContext.GetPatchHeap().AddFreeSpace(patchSpaceStart, arm7PatchSpaceSize);

        if (cheatsLength > 0)
        {
            void* cheats = (void*)correctAddress(mainMemoryArenaLo, runInDSiMode);
            LOG_DEBUG("Cheats placed at 0x%p\n", cheats);
            cheatsPtr = cheats;
            patchCollection.AddPatch(new CheatEnginePatch(cheats));
            mainMemoryArenaLo += cheatsLength;
        }

        if (languageOverride != IPC_LANGUAGE_OVERRIDE_NONE)
        {
            patchCollection.AddPatch(new ReadUserInfoLanguagePatch(languageOverride));
        }

        // The menu of the arm9 gets a block of main memory kept back from the arena of the arm7, as the
        // cheats do, so it does not have to fit the gaps the arm9 patches live in. It only matters
        // with the exit combo, which opens it.
        gMenuBlockAddress = 0;
        gMenuBlockDiag = (((mainMemoryArenaLo + 31) & 0x3FFFFFu) >> 12 << 8) |
            (!exitComboArm9Installed ? 1 : !gMenuStubPresent ? 2 : SECTION_SIZE(patch_menu_arm9) > MENU_CODE_MAX ? 3 : 4);
        if (exitComboArm9Installed && gMenuStubPresent && SECTION_SIZE(patch_menu_arm9) <= MENU_CODE_MAX)
        {
            const u32 menuBlockStart = (mainMemoryArenaLo + 31) & ~31u;
            // The block has to stay below the shared memory at the top of main memory. The arena of the arm7 is
            // often given by a mirror of main memory (0x027xxxxx is 0x023xxxxx), so the address is folded into
            // the 4 MiB first. (In DSi mode main memory is 16 MiB: no check.)
            const u32 blockEnd = (menuBlockStart & 0x3FFFFFu) + MENU_BLOCK_SIZE;
            if (runInDSiMode || blockEnd <= 0x3FF000u)
            {
                gMenuBlockAddress = correctAddress(menuBlockStart, runInDSiMode);
                gMenuBlockDiag = 0;
                mainMemoryArenaLo = menuBlockStart + MENU_BLOCK_SIZE;
            }
            else
            {
                LOG_DEBUG("No room for the menu block\n");
            }
        }


        // The in-game exit needs its arm7 half as well, once the arm9 half is in
        // and the arm7 dispatcher was found. It only takes patch heap, so the
        // save buffer and banner path below stay where they are without it.
        ExitComboArm7Patch* exitComboArm7Patch = nullptr;
        if (exitComboArm9Installed)
        {
            exitComboArm7Patch = new ExitComboArm7Patch();
            exitComboArm7Patch->FindPatchTarget(patchContext);
            if (!exitComboArm7Patch->HasTarget())
            {
                exitComboArm7Patch = nullptr;
            }
        }

        if (romHeader->unitCode == 0) // seems only present on NITRO, not on HYBRID or LIMITED
        {
            patchCollection.AddPatch(new DisableArm7WramClearPatch());
        }

        if (sdkVersion.IsTwlSdk())
        {
            if (runInDSiMode && (twlRomHeader->HasNandAccess() || twlRomHeader->HasSdAccess()))
            {
                patchCollection.AddPatch(new Sdk5DsiSdCardRedirectPatch());
            }

            if (twlRomHeader->IsDsiWare())
            {
                if (twlRomHeader->twlFlags2 & NDS_HEADER_TWL_FLAGS_2_HAS_BANNER_SAVE)
                {
                    char* bannerSavePath = (char*)correctAddress(mainMemoryArenaLo, runInDSiMode);
                    LOG_DEBUG("Banner save path placed at 0x%p\n", bannerSavePath);
                    bannerSavePathPtr = bannerSavePath;
                    patchCollection.AddPatch(new BannerSavePatch(bannerSavePath));
                    mainMemoryArenaLo += 64;
                }
            }
            else
            {
                void* saveTmpBuffer = (void*)correctAddress(mainMemoryArenaLo, runInDSiMode);
                mainMemoryArenaLo += 512;
                patchCollection.AddPatch(new CardiDoTaskFromArm9Patch(saveTmpBuffer));
            }
        }
        else
        {
            void* saveTmpBuffer = (void*)correctAddress(mainMemoryArenaLo, runInDSiMode);
            mainMemoryArenaLo += 512;
            patchCollection.AddPatch(new CardiTaskThreadPatch(saveTmpBuffer));
        }

        bool isPokemonDownloader = *(vu32*)0x02FFF00C == GAMECODE("ADAJ") &&
            romHeader->arm9LoadAddress == 0x02004000 &&
            romHeader->arm9EntryAddress == 0x02004800;
        if (isPokemonDownloader)
        {
            patchCollection.AddPatch(new PokemonDownloaderArm7Patch());
        }

        if (keepDsiBios)
        {
            // The bios of the DSi differs from the one of the DS in two calls
            // the sdk makes. Ahead of the exit combo on purpose: the game keeps
            // the dsi bios even if the combo's arm7 half does not fit after all.
            patchCollection.AddPatch(new DsiBiosLz77SwiPatch(true));
            patchCollection.AddPatch(new DsiBiosPitchTablePatch());
        }

        // Added last on purpose: this is an optional feature that must never take
        // patch heap a mandatory patch needs. Because ApplyPatch runs in insertion
        // order, every mandatory patch above allocates first and the exit combo
        // only claims what is left (and gives up when nothing fits). The arm9
        // half already left out DSi mode, DSiWare and the Pokemon downloader.
        if (exitComboArm7Patch != nullptr)
        {
            patchCollection.AddPatch(exitComboArm7Patch);
        }

        arm7ArenaPatch->SetMainMemoryArenaLo((void*)mainMemoryArenaLo);

        // The arm7 patcher uses the fact that the ntr wram is mirrored over the entire 03 region.
        // Since the reserved patch space is smaller than the ntr wram, it will never overlap.
        // As a result, the patcher can use arm7 addresses for placing patches.
        // The arm7 will copy the patch data to the actual arm7 location afterwards.

        // If in DSi mode and the rom is a DSi rom, temporarily disable twl wram to let ntr wram cover the entire 03 region.
        u32 mbk6 = 0;
        u32 mbk7 = 0;
        u32 mbk8 = 0;
        if (runInDSiMode)
        {
            mbk6 = REG_MBK6;
            mbk7 = REG_MBK7;
            mbk8 = REG_MBK8;
            REG_MBK6 = 0;
            REG_MBK7 = 0;
            REG_MBK8 = 0;
        }

        if (!patchCollection.TryPerformPatches(patchContext))
        {
            ErrorDisplay().PrintError("Failed to apply arm7 patches.");
        }
        dc_flushAll();
        dc_drainWriteBuffer();
        ic_invalidateAll();

        // the arm7 half may not have fit after all
        exitComboArm7Installed = exitComboArm7Patch != nullptr && exitComboArm7Patch->IsInstalled();

        if (gMenuBlockAddress != 0)
        {
            if (exitComboArm7Installed)
            {
                memcpy((void*)gMenuBlockAddress, SECTION_START(patch_menu_arm9), SECTION_SIZE(patch_menu_arm9));
                dc_flushAll();
                dc_drainWriteBuffer();
                ic_invalidateAll();
            }
            else
            {
                gMenuBlockAddress = 0;
            }
        }

        // If in DSi mode and the rom is a DSi rom, restore twl wram.
        if (runInDSiMode)
        {
            REG_MBK6 = mbk6;
            REG_MBK7 = mbk7;
            REG_MBK8 = mbk8;
        }

        mem_setNtrWramMapping(MEM_NTR_WRAM_ARM7, MEM_NTR_WRAM_ARM7);
    }
    else
    {
        LOG_DEBUG("Module params not found!\n");
    }
    return (u32)patchSpaceStart < 0x03000000 ? nullptr : patchSpaceStart;
}
