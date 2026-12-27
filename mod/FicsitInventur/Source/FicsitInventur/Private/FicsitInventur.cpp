// Ficsit-Inventur: every 2 seconds, writes the local pioneer's inventory and bought schematics to a JSON file,
// only when something changed. That part is read-only. The refill button in the inventory is in Refill*.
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
#include "FGSchematic.h"
#include "FGSchematicManager.h"
#include "Refill.h"
#include "RefillWidget.h"

class FFicsitInventurModule : public IModuleInterface
{
	FTSTicker::FDelegateHandle Ticker;
	FString LastJson;
	bool bRefillInstalled = false;

	static APlayerController* LocalController()
	{
		if (!GEngine) return nullptr;
		for (const FWorldContext& Context : GEngine->GetWorldContexts())
		{
			UWorld* World = Context.World();
			if (!World || !World->IsGameWorld()) continue;
			if (APlayerController* Controller = World->GetFirstPlayerController()) return Controller;
		}
		return nullptr;
	}

	bool Tick(float)
	{
		APlayerController* Controller = LocalController();
		if (!bRefillInstalled && Controller) bRefillInstalled = URefillWidget::Install();

		// In a vehicle the pawn is the vehicle: the last file then stays as it is
		AFGCharacterPlayer* Pioneer = Controller ? Cast<AFGCharacterPlayer>(Controller->GetPawn()) : nullptr;
		if (!Pioneer) return true;

		TMap<FString, int32> Have;
		for (const TPair<FItemClass, int32>& Entry : FRefill::CountCarried(Pioneer)) Have.Add(Entry.Key->GetName(), Entry.Value);
		Have.KeySort(TLess<FString>());

		// Progress: every bought schematic (milestones, MAM, alternates, starting recipes).
		// Purchased schematics are replicated to clients; the overlay looks up what they unlock.
		TArray<FString> Bought;
		if (AFGSchematicManager* Schematics = AFGSchematicManager::Get(Pioneer->GetWorld()))
		{
			TArray<TSubclassOf<UFGSchematic>> Classes;
			Schematics->GetPurchasedSchematicsOfTypes({ ESchematicType::EST_Custom, ESchematicType::EST_Tutorial, ESchematicType::EST_Milestone,
				ESchematicType::EST_Alternate, ESchematicType::EST_Story, ESchematicType::EST_MAM, ESchematicType::EST_HardDrive }, Classes);
			for (const TSubclassOf<UFGSchematic>& S : Classes) if (S) Bought.Add(TEXT("\"") + S->GetName() + TEXT("\""));
		}
		Bought.Sort();

		const APlayerState* State = Pioneer->GetPlayerState();
		FString Json = FString::Printf(TEXT("{\n  \"player\": \"%s\",\n  \"slots\": %d,\n  \"schematics\": [%s],\n  \"items\": {"),
			*(State ? State->GetPlayerName() : FString()).ReplaceCharWithEscapedChar(),
			Pioneer->GetInventory() ? Pioneer->GetInventory()->GetSizeLinear() : 0, *FString::Join(Bought, TEXT(", ")));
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
