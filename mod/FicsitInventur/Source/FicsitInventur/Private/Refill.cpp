#include "Refill.h"
#include "Dom/JsonObject.h"
#include "Equipment/FGEquipment.h"
#include "FGCentralStorageSubsystem.h"
#include "FGCharacterPlayer.h"
#include "FGInventoryComponent.h"
#include "FGInventoryComponentEquipment.h"
#include "FGPlayerController.h"
#include "FGRemoteCallObject.h"
#include "HAL/FileManager.h"
#include "HAL/PlatformMisc.h"
#include "ItemAmount.h"
#include "Misc/FileHelper.h"
#include "Misc/Paths.h"
#include "Resources/FGItemDescriptor.h"
#include "Serialization/JsonReader.h"
#include "Serialization/JsonSerializer.h"
#include "Serialization/JsonWriter.h"
#include "UObject/StructOnScope.h"

DEFINE_LOG_CATEGORY_STATIC(LogFicsitRefill, Log, All);

static constexpr double AnswerTimeout = 5.0;   // seconds; then report what has arrived

static FString File()
{
	return FPaths::Combine(FPlatformMisc::GetEnvironmentVariable(TEXT("LOCALAPPDATA")), TEXT("ficsit-inventur"), TEXT("refill.json"));
}

static FString NameOf(FItemClass Item) { return UFGItemDescriptor::GetItemName(Item).ToString(); }

// The game's own call behind dragging an item out of the depot. It runs on the server: that adds to the inventory first and then
// removes exactly what fitted from the depot, so nothing is lost or doubled, whoever else uses the depot at that moment.
struct FDepotCall
{
	UFGRemoteCallObject* Object = nullptr;
	UFunction* Function = nullptr;
	FObjectProperty* Inventory = nullptr;
	FStructProperty* Amount = nullptr;

	explicit FDepotCall(const AFGCharacterPlayer* Pioneer)
	{
		AFGPlayerController* Controller = Cast<AFGPlayerController>(Pioneer->GetController());
		UClass* Class = LoadClass<UFGRemoteCallObject>(nullptr, TEXT("/Game/FactoryGame/Character/Player/BP_RemoteCallObject.BP_RemoteCallObject_C"));
		Object = Controller && Class ? Controller->GetRemoteCallObjectOfClass(Class) : nullptr;
		Function = Object ? Object->FindFunction(TEXT("Server_MoveItemFromCentralStorage")) : nullptr;
		if (!Function) return;
		int32 Others = 0;
		for (TFieldIterator<FProperty> It(Function); It && It->HasAnyPropertyFlags(CPF_Parm); ++It)
		{
			FObjectProperty* AsObject = CastField<FObjectProperty>(*It);
			FStructProperty* AsStruct = CastField<FStructProperty>(*It);
			if (AsObject && AsObject->PropertyClass == UFGInventoryComponent::StaticClass() && !Inventory) Inventory = AsObject;
			else if (AsStruct && AsStruct->Struct == FItemAmount::StaticStruct() && !Amount) Amount = AsStruct;
			else ++Others;
		}
		if (Others) Inventory = nullptr;   // a game update changed the call: better none than a wrong one
	}

	bool IsValid() const { return Function && Function->HasAnyFunctionFlags(FUNC_NetServer) && Inventory && Amount; }

	void Move(UFGInventoryComponent* To, FItemClass Item, int32 Num) const
	{
		FStructOnScope Params(Function);
		Inventory->SetObjectPropertyValue_InContainer(Params.GetStructMemory(), To);
		*Amount->ContainerPtrToValuePtr<FItemAmount>(Params.GetStructMemory()) = FItemAmount(Item, Num);
		Object->ProcessEvent(Function, Params.GetStructMemory());
	}
};

FRefill& FRefill::Get()
{
	static FRefill Instance;
	return Instance;
}

FRefill::FRefill()
{
	FString Text;
	if (!FPaths::FileExists(File())) return;
	TSharedPtr<FJsonObject> Json;
	if (!FFileHelper::LoadFileToString(Text, *File()) || !FJsonSerializer::Deserialize(TJsonReaderFactory<>::Create(Text), Json) || !Json)
	{
		bUnreadable = true;
		UE_LOG(LogFicsitRefill, Warning, TEXT("refill.json is not valid JSON, starting with an empty list"));
		return;
	}
	Json->TryGetStringArrayField(TEXT("items"), Items);
	Json->TryGetNumberField(TEXT("keepInDepotPercent"), Reserve);
	Reserve = FMath::Clamp(Reserve, 0, 100);
}

void FRefill::Save()
{
	IFileManager& Files = IFileManager::Get();
	Files.MakeDirectory(*FPaths::GetPath(File()), true);
	if (bUnreadable) { Files.Move(*(File() + TEXT(".broken")), *File(), true); bUnreadable = false; }   // never overwrite a list with a typo

	const TSharedRef<FJsonObject> Json = MakeShared<FJsonObject>();
	Json->SetNumberField(TEXT("keepInDepotPercent"), Reserve);
	TArray<TSharedPtr<FJsonValue>> Values;
	for (const FString& Item : Items) Values.Add(MakeShared<FJsonValueString>(Item));
	Json->SetArrayField(TEXT("items"), Values);
	FString Text;
	FJsonSerializer::Serialize(Json, TJsonWriterFactory<>::Create(&Text));
	const FString Temp = File() + TEXT(".tmp");
	if (!FFileHelper::SaveStringToFile(Text, *Temp, FFileHelper::EEncodingOptions::ForceUTF8WithoutBOM) || !Files.Move(*File(), *Temp, true))
	{
		Say(TEXT("Could not save the list."));
	}
}

bool FRefill::IsOnList(FItemClass Item) const { return Item && Items.Contains(Item->GetPathName()); }

void FRefill::Toggle(FItemClass Item)
{
	if (!Item) return;
	if (!Items.Remove(Item->GetPathName())) Items.Add(Item->GetPathName());
	Save();
}

TArray<FItemClass> FRefill::List() const
{
	TArray<FItemClass> Classes;
	for (const FString& Path : Items)
	{
		if (UClass* Class = FSoftClassPath(Path).TryLoadClass<UFGItemDescriptor>()) Classes.Add(Class);
	}
	return Classes;
}

void FRefill::NextReserve()
{
	Reserve = Reserve >= 75 ? 0 : (Reserve / 25 + 1) * 25;
	Save();
}

TMap<FItemClass, int32> FRefill::CountCarried(const AFGCharacterPlayer* Pioneer)
{
	TMap<FItemClass, int32> Have;
	auto Count = [&Have](const UFGInventoryComponent* Inventory)
	{
		if (!Inventory) return;
		TArray<FInventoryStack> Stacks;
		Inventory->GetInventoryStacks(Stacks);
		for (const FInventoryStack& S : Stacks)
		{
			if (S.HasItems()) Have.FindOrAdd(S.Item.GetItemClass()) += S.NumItems;
		}
	};
	Count(Pioneer->GetInventory());
	for (uint8 Slot = (uint8)EEquipmentSlot::ES_ARMS; Slot < (uint8)EEquipmentSlot::ES_MAX; ++Slot)
	{
		Count(Pioneer->GetEquipmentSlot((EEquipmentSlot)Slot));
	}
	return Have;
}

void FRefill::Say(const FString& Text)
{
	LastMessage = Text;
	LastMessageTime = FPlatformTime::Seconds();
}

void FRefill::Start(AFGCharacterPlayer* Pioneer)
{
	Update();
	if (IsBusy() || !Pioneer || !Pioneer->GetInventory()) return;   // fast clicks: one refill at a time
	if (Items.IsEmpty()) return Say(TEXT("Your list is empty.\nChoose items first."));

	AFGCentralStorageSubsystem* Depot = AFGCentralStorageSubsystem::Get(Pioneer->GetWorld());
	if (!Depot || !Depot->IsCentralStorageBuilt()) return Say(TEXT("No Dimensional Depot built."));
	const FDepotCall Call(Pioneer);
	if (!Call.IsValid())
	{
		UE_LOG(LogFicsitRefill, Error, TEXT("The game's depot call was not found or has changed. Nothing taken."));
		return Say(TEXT("Refill does not work with\nthis game version."));
	}

	UFGInventoryComponent* Inventory = Pioneer->GetInventory();
	const TMap<FItemClass, int32> Carried = CountCarried(Pioneer);
	TArray<FInventoryStack> Stacks;
	Inventory->GetInventoryStacks(Stacks, true);
	TArray<FRefillSlot> Slots;
	TMap<FItemClass, int32> InSlots;
	for (const FInventoryStack& S : Stacks)
	{
		FRefillSlot& Slot = Slots.AddDefaulted_GetRef();
		if (!S.HasItems()) continue;
		Slot = { S.Item.GetItemClass().Get(), S.NumItems, !S.Item.HasState() };
		InSlots.FindOrAdd(S.Item.GetItemClass()) += S.NumItems;
	}
	TArray<FRefillNeed> Needs;
	for (const FItemClass& Item : List())
	{
		Needs.Add({ Item.Get(), UFGItemDescriptor::GetStackSize(Item), Depot->GetNumItemsFromCentralStorage(Item),
			Depot->GetCentralStorageItemLimit(Item), Carried.FindRef(Item) - InSlots.FindRef(Item) });
	}

	PendingPioneer = Pioneer;
	Started = FPlatformTime::Seconds();
	for (const FRefillStep& Step : PlanRefill(Slots, Needs, Reserve))
	{
		const FItemClass Item = (UClass*)Step.Item;
		Pending.Add({ Step, Carried.FindRef(Item) });
	}
	for (const FPending& P : Pending)
	{
		if (P.Step.Take > 0) Call.Move(Inventory, (UClass*)P.Step.Item, P.Step.Take);
	}
	Update();   // single player and nothing to take: done at once
}

void FRefill::Update()
{
	if (!IsBusy()) return;
	const AFGCharacterPlayer* Pioneer = PendingPioneer.Get();
	if (!Pioneer) return Pending.Reset();   // left the game or respawned
	const TMap<FItemClass, int32> Now = CountCarried(Pioneer);
	const bool bArrived = !Pending.ContainsByPredicate([&](const FPending& P) { return Now.FindRef((UClass*)P.Step.Item) < P.Before + P.Step.Take; });
	if (bArrived || FPlatformTime::Seconds() - Started > AnswerTimeout) Finish(Now);
}

void FRefill::Finish(const TMap<FItemClass, int32>& Now)
{
	TArray<FString> Got, Missing;
	for (const FPending& P : Pending)
	{
		const FItemClass Item = (UClass*)P.Step.Item;
		const int32 Added = FMath::Clamp(Now.FindRef(Item) - P.Before, 0, P.Step.Take);   // what really arrived, not what was asked for
		const int32 Short = P.Step.Take - Added + P.Step.Missing;
		if (Added) Got.Add(FString::Printf(TEXT("+%d %s"), Added, *NameOf(Item)));
		if (Short) Missing.Add(FString::Printf(TEXT("%d %s%s"), Short, *NameOf(Item),
			P.Step.Limit == ERefillLimit::Space ? TEXT(" (inventory full)") : P.Step.Limit == ERefillLimit::Depot ? TEXT(" (depot low)") : TEXT("")));
	}
	Pending.Reset();
	FString Text = Got.IsEmpty() ? (Missing.IsEmpty() ? TEXT("You have everything.") : TEXT("Nothing refilled.")) : FString::Join(Got, TEXT("\n"));
	if (!Missing.IsEmpty()) Text += TEXT("\n\nStill missing:\n") + FString::Join(Missing, TEXT("\n"));
	Say(Text);
}
