// Ficsit-Inventur: every 2 seconds, writes the local pioneer's inventory to a JSON file,
// only when something changed. Read-only: changes nothing in the game, sends nothing to the server.
#include "Modules/ModuleManager.h"
#include "Containers/Ticker.h"
#include "Engine/Engine.h"
#include "Engine/World.h"
#include "GameFramework/PlayerController.h"
#include "GameFramework/PlayerState.h"
#include "HAL/FileManager.h"
#include "HAL/PlatformMisc.h"
#include "Misc/FileHelper.h"
#include "Misc/Paths.h"
#include "FGCharacterPlayer.h"
#include "FGInventoryComponent.h"
#include "FGInventoryComponentEquipment.h"
#include "Equipment/FGEquipment.h"

class FFicsitInventurModule : public IModuleInterface
{
	FTSTicker::FDelegateHandle Ticker;
	FString LastJson;

	static AFGCharacterPlayer* LocalPioneer()
	{
		if (!GEngine) return nullptr;
		for (const FWorldContext& Context : GEngine->GetWorldContexts())
		{
			UWorld* World = Context.World();
			if (!World || !World->IsGameWorld()) continue;
			APlayerController* Controller = World->GetFirstPlayerController();
			// In a vehicle the pawn is the vehicle: the last file then stays as it is
			if (Controller) return Cast<AFGCharacterPlayer>(Controller->GetPawn());
		}
		return nullptr;
	}

	bool Tick(float)
	{
		AFGCharacterPlayer* Pioneer = LocalPioneer();
		if (!Pioneer) return true;

		TMap<FString, int32> Have;
		auto Count = [&Have](UFGInventoryComponent* Inventory)
		{
			if (!Inventory) return;
			TArray<FInventoryStack> Stacks;
			Inventory->GetInventoryStacks(Stacks);
			for (const FInventoryStack& S : Stacks)
			{
				if (S.HasItems()) Have.FindOrAdd(S.Item.GetItemClass()->GetName()) += S.NumItems;
			}
		};
		Count(Pioneer->GetInventory());
		for (uint8 Slot = (uint8)EEquipmentSlot::ES_ARMS; Slot < (uint8)EEquipmentSlot::ES_MAX; ++Slot)
		{
			Count(Pioneer->GetEquipmentSlot((EEquipmentSlot)Slot));
		}
		Have.KeySort(TLess<FString>());

		const APlayerState* State = Pioneer->GetPlayerState();
		FString Json = FString::Printf(TEXT("{\n  \"player\": \"%s\",\n  \"items\": {"),
			*(State ? State->GetPlayerName() : FString()).ReplaceCharWithEscapedChar());
		int32 i = 0;
		for (const TPair<FString, int32>& Entry : Have)
		{
			Json += FString::Printf(TEXT("%s\n    \"%s\": %d"), i++ ? TEXT(",") : TEXT(""), *Entry.Key, Entry.Value);
		}
		Json += TEXT("\n  }\n}\n");
		if (Json == LastJson) return true;

		const FString Folder = FPaths::Combine(FPlatformMisc::GetEnvironmentVariable(TEXT("LOCALAPPDATA")), TEXT("ficsit-inventur"));
		const FString Target = FPaths::Combine(Folder, TEXT("inventory.json"));
		const FString Temp = Target + TEXT(".tmp");
		IFileManager::Get().MakeDirectory(*Folder, true);
		// Temp file first, then rename: the overlay never reads half a file
		if (FFileHelper::SaveStringToFile(Json, *Temp, FFileHelper::EEncodingOptions::ForceUTF8WithoutBOM)
			&& IFileManager::Get().Move(*Target, *Temp, true))
		{
			LastJson = Json;
		}
		return true;
	}

public:
	virtual void StartupModule() override
	{
		Ticker = FTSTicker::GetCoreTicker().AddTicker(FTickerDelegate::CreateRaw(this, &FFicsitInventurModule::Tick), 2.0f);
	}

	virtual void ShutdownModule() override
	{
		FTSTicker::GetCoreTicker().RemoveTicker(Ticker);
	}
};

IMPLEMENT_MODULE(FFicsitInventurModule, FicsitInventur)
