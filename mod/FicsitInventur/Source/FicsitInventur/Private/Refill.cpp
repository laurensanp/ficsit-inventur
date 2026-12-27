#include "Refill.h"
#include "UploadPlan.h"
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
#include "Resources/FGEquipmentDescriptor.h"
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

// On a server the list of built depots only holds those near you, but what is stored is known everywhere
static bool HasDepot(const AFGCentralStorageSubsystem* Depot)
{
	if (!Depot) return false;
	TArray<FItemAmount> Stored;
	Depot->GetAllItemsFromCentralStorage(Stored);
	return !Stored.IsEmpty() || Depot->IsCentralStorageBuilt();
}

bool FRefill::IsEquipment(FItemClass Item) { return Item && Item->IsChildOf<UFGEquipmentDescriptor>(); }

// The game's own server calls live in a blueprint, so they are looked up by name
static UFGRemoteCallObject* RemoteCalls(const AFGCharacterPlayer* Pioneer)
{
	AFGPlayerController* Controller = Cast<AFGPlayerController>(Pioneer->GetController());
	UClass* Class = LoadClass<UFGRemoteCallObject>(nullptr, TEXT("/Game/FactoryGame/Character/Player/BP_RemoteCallObject.BP_RemoteCallObject_C"));
	return Controller && Class ? Controller->GetRemoteCallObjectOfClass(Class) : nullptr;
}

// Moves a stack from one slot to another on the server, the same call as dragging it with the mouse
struct FMoveCall
{
	struct FParams { UFGInventoryComponent* From; UFGInventoryComponent* To; int32 FromSlot; int32 ToSlot; };
	UFGRemoteCallObject* Object = nullptr;
	UFunction* Function = nullptr;

	explicit FMoveCall(const AFGCharacterPlayer* Pioneer)
	{
		Object = RemoteCalls(Pioneer);
		Function = Object ? Object->FindFunction(TEXT("Server_MoveItem")) : nullptr;
		if (Function && !FRefill::IsMoveCall(Function)) Function = nullptr;   // a game update changed the call: better none than a wrong one
	}

	void Move(UFGInventoryComponent* From, int32 FromSlot, UFGInventoryComponent* To, int32 ToSlot) const
	{
		FParams Params{ From, To, FromSlot, ToSlot };
		Object->ProcessEvent(Function, &Params);
	}
};

bool FRefill::IsMoveCall(const UFunction* Function)
{
	FString Names;
	for (TFieldIterator<FProperty> It(Function); It && It->HasAnyPropertyFlags(CPF_Parm); ++It) Names += It->GetCPPType() + TEXT(" ") + It->GetName() + TEXT(";");
	return Function->HasAnyFunctionFlags(FUNC_NetServer) && Function->ParmsSize == sizeof(FMoveCall::FParams)
		&& Names == TEXT("UFGInventoryComponent* SourceComponent;UFGInventoryComponent* destinationComponent;int32 sourceIdx;int32 destinationIdx;");
}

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
		Object = RemoteCalls(Pioneer);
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
	LastMessageTime = 0;
}

double FRefill::MessageAge()
{
	if (LastMessageTime == 0) LastMessageTime = FPlatformTime::Seconds();
	return FPlatformTime::Seconds() - LastMessageTime;
}

static TArray<FRefillSlot> SlotsOf(const UFGInventoryComponent* Inventory)
{
	TArray<FInventoryStack> Stacks;
	Inventory->GetInventoryStacks(Stacks, true);
	TArray<FRefillSlot> Slots;
	for (const FInventoryStack& S : Stacks) Slots.Add(S.HasItems() ? FRefillSlot{ S.Item.GetItemClass().Get(), S.NumItems, !S.Item.HasState() } : FRefillSlot());
	return Slots;
}

void FRefill::Start(AFGCharacterPlayer* Pioneer)
{
	Update();
	if (IsBusy() || !Pioneer || !Pioneer->GetInventory()) return;   // fast clicks: one refill at a time
	if (IsUploading()) StopUpload(TEXT("Upload stopped."));   // or it would carry the refilled items straight back
	if (Items.IsEmpty()) return Say(TEXT("Your list is empty.\nChoose items first."));

	AFGCentralStorageSubsystem* Depot = AFGCentralStorageSubsystem::Get(Pioneer->GetWorld());
	if (!HasDepot(Depot)) return Say(TEXT("No Dimensional Depot found."));
	const FDepotCall Call(Pioneer);
	if (!Call.IsValid())
	{
		UE_LOG(LogFicsitRefill, Error, TEXT("The game's depot call was not found or has changed. Nothing taken."));
		return Say(TEXT("Refill does not work with\nthis game version."));
	}

	UFGInventoryComponent* Inventory = Pioneer->GetInventory();
	const TMap<FItemClass, int32> Carried = CountCarried(Pioneer);
	const TArray<FRefillSlot> Slots = SlotsOf(Inventory);
	TMap<const void*, int32> InSlots;
	for (const FRefillSlot& S : Slots) if (S.Item) InSlots.FindOrAdd(S.Item) += S.Num;
	TArray<FRefillNeed> Needs;
	for (const FItemClass& Item : List())
	{
		Needs.Add({ Item.Get(), UFGItemDescriptor::GetStackSize(Item), Depot->GetNumItemsFromCentralStorage(Item),
			Depot->GetCentralStorageItemLimit(Item), Carried.FindRef(Item) - InSlots.FindRef(Item.Get()) });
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

void FRefill::StartUpload(AFGCharacterPlayer* Pioneer)
{
	Update();
	if (IsUploading() || IsBusy() || !Pioneer || !Pioneer->GetInventory()) return;
	AFGCentralStorageSubsystem* Depot = AFGCentralStorageSubsystem::Get(Pioneer->GetWorld());
	if (!HasDepot(Depot)) return Say(TEXT("No Dimensional Depot found."));
	if (!Pioneer->GetUploadInventory() || Pioneer->GetUploadInventory()->GetSizeLinear() == 0) return Say(TEXT("No upload slots unlocked yet."));
	if (!FMoveCall(Pioneer).Function)
	{
		UE_LOG(LogFicsitRefill, Error, TEXT("The game's move call was not found or has changed. Nothing uploaded."));
		return Say(TEXT("Upload does not work with\nthis game version."));
	}
	ToUpload.Reset();
	for (const FRefillSlot& S : SlotsOf(Pioneer->GetInventory())) if (S.Item && S.bStackable && !IsEquipment((UClass*)S.Item)) ToUpload.FindOrAdd(S.Item) += S.Num;
	Sent.Reset();
	NumLeft = NumUploaded = 0;
	Uploader = Pioneer;
	LastMessage.Reset();
	UploadTicker = FTSTicker::GetCoreTicker().AddTicker(FTickerDelegate::CreateRaw(this, &FRefill::TickUpload), 0.25f);
	TickUpload(0);
}

void FRefill::StopUpload(const FString& Why)
{
	FTSTicker::GetCoreTicker().RemoveTicker(UploadTicker);
	UploadTicker.Reset();
	Say(Why);
}

bool FRefill::TickUpload(float)
{
	AFGCharacterPlayer* Pioneer = Uploader.Get();
	AFGCentralStorageSubsystem* Depot = Pioneer ? AFGCentralStorageSubsystem::Get(Pioneer->GetWorld()) : nullptr;
	if (!Depot || !Pioneer->GetInventory() || !Pioneer->GetUploadInventory())
	{
		StopUpload(TEXT("Upload stopped."));   // left the game or respawned
		return false;
	}
	const FMoveCall Call(Pioneer);
	if (!Call.Function) return true;   // in a vehicle or dead: goes on afterwards

	const TArray<FRefillSlot> Inventory = SlotsOf(Pioneer->GetInventory()), Upload = SlotsOf(Pioneer->GetUploadInventory());
	// Wait for the server's answer to the last moves, or the same stack would be sent twice
	const bool bWaiting = Sent.ContainsByPredicate([&](const TPair<const void*, int32>& S) { return Inventory.IsValidIndex(S.Value) && Inventory[S.Value].Item == S.Key; });
	if (bWaiting && FPlatformTime::Seconds() - SentTime < AnswerTimeout) return true;

	TMap<const void*, int32> Room;
	auto Look = [&](const UFGInventoryComponent* From)
	{
		TArray<FInventoryStack> Stacks;
		From->GetInventoryStacks(Stacks);
		for (const FInventoryStack& S : Stacks)
		{
			const FItemClass Item = S.Item.GetItemClass();
			if (!S.HasItems() || Room.Contains(Item.Get())) continue;
			const int32 Space = Depot->GetCentralStorageItemLimit(Item) - Depot->GetNumItemsFromCentralStorage(Item);
			if (Space <= 0 || Depot->CanUploadInventoryItemToCentralStorage(S.Item)) Room.Add(Item.Get(), Space);
		}
	};
	Look(Pioneer->GetInventory());
	Look(Pioneer->GetUploadInventory());

	const TArray<FUploadMove> Moves = PlanUpload(Inventory, Upload, Room, ToUpload);
	Sent.Reset();
	SentTime = FPlatformTime::Seconds();
	for (const FUploadMove& M : Moves)
	{
		if (M.bBack)
		{
			Sent.Add({ nullptr, M.To });   // waits until the slot is no longer empty
			NumUploaded -= Upload[M.From].Num;
			Call.Move(Pioneer->GetUploadInventory(), M.From, Pioneer->GetInventory(), M.To);
		}
		else
		{
			Sent.Add({ Inventory[M.From].Item, M.From });
			NumUploaded += Inventory[M.From].Num;
			Call.Move(Pioneer->GetInventory(), M.From, Pioneer->GetUploadInventory(), M.To);
		}
	}

	// Still to go: what waits in the inventory and fits, and what is in the upload slots
	int32 InUpload = 0;
	TMap<const void*, int32> Waiting;
	for (const FRefillSlot& S : Upload) if (S.Item && ToUpload.Contains(S.Item) && Room.FindRef(S.Item) > 0) InUpload += S.Num;
	for (const FRefillSlot& S : Inventory) if (S.Item && S.bStackable && ToUpload.FindRef(S.Item) > 0) Waiting.FindOrAdd(S.Item) += S.Num;
	NumLeft = InUpload;
	for (const FUploadMove& M : Moves) if (!M.bBack) NumLeft += Inventory[M.From].Num;
	for (const TPair<const void*, int32>& W : Waiting) NumLeft += FMath::Clamp(FMath::Min(W.Value, ToUpload[W.Key]), 0, FMath::Max(0, Room.FindRef(W.Key)));
	if (!Moves.IsEmpty() || InUpload > 0) return true;

	TArray<FString> Full;
	for (const TPair<const void*, int32>& Entry : ToUpload)
	{
		const int32* Space = Room.Find(Entry.Key);
		if (Space && *Space <= 0) Full.Add(NameOf((UClass*)Entry.Key));
	}
	FString Text = NumUploaded > 0 ? FString::Printf(TEXT("Uploaded %d items."), NumUploaded) : FString(TEXT("Nothing uploaded."));
	if (!Full.IsEmpty())
	{
		const int32 More = Full.Num() - 8;
		if (More > 0) Full.SetNum(8);
		Text += TEXT("\n\nDepot full:\n") + FString::Join(Full, TEXT("\n"));
		if (More > 0) Text += FString::Printf(TEXT("\nand %d more"), More);
	}
	StopUpload(Text);
	return false;
}
