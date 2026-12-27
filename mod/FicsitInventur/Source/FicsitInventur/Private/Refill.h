// Refill from and upload to the Dimensional Depot: the list, the reserve and the one refill and upload that may be running.
#pragma once
#include "CoreMinimal.h"
#include "Containers/Ticker.h"
#include "RefillPlan.h"
#include "Templates/SubclassOf.h"

class AFGCharacterPlayer;
class UFGItemDescriptor;

using FItemClass = TSubclassOf<UFGItemDescriptor>;

class FRefill
{
public:
	static FRefill& Get();

	// Main inventory plus equipment slots
	static TMap<FItemClass, int32> CountCarried(const AFGCharacterPlayer* Pioneer);

	bool IsOnList(FItemClass Item) const;
	void Toggle(FItemClass Item);
	TArray<FItemClass> List() const;
	int32 NumListed() const { return Items.Num(); }
	int32 ReservePercent() const { return Reserve; }
	void NextReserve();

	void Start(AFGCharacterPlayer* Pioneer);
	void Update();   // call often: notices when the running refill has arrived
	bool IsBusy() const { return Pending.Num() > 0; }
	const FString& Message() const { return LastMessage; }
	static bool IsEquipment(FItemClass Item);   // what you hold, wear or eat: never uploaded
	static bool IsMoveCall(const UFunction* Function);
	double MessageAge();   // counts from when it is first shown: an upload may end while the inventory is closed

	// Everything you carry now except equipment, stack by stack through the upload slots. Goes on with the inventory closed.
	void StartUpload(AFGCharacterPlayer* Pioneer);
	void StopUpload(const FString& Why);
	bool IsUploading() const { return UploadTicker.IsValid(); }
	int32 UploadLeft() const { return NumLeft; }

private:
	struct FPending { FRefillStep Step; int32 Before; };

	FRefill();
	void Save();
	void Say(const FString& Text);
	void Finish(const TMap<FItemClass, int32>& Now);

	TArray<FString> Items;   // class paths, in the order they were added; items of removed mods stay in the file
	int32 Reserve = 25;
	bool bUnreadable = false;
	TArray<FPending> Pending;
	TWeakObjectPtr<AFGCharacterPlayer> PendingPioneer;
	double Started = 0;
	FString LastMessage;
	double LastMessageTime = 0;

	bool TickUpload(float);
	FTSTicker::FDelegateHandle UploadTicker;
	TWeakObjectPtr<AFGCharacterPlayer> Uploader;
	TMap<const void*, int32> ToUpload;
	TArray<TPair<const void*, int32>> Sent;   // inventory slots that were moved and what was in them
	double SentTime = 0;
	int32 NumLeft = 0;
	int32 NumUploaded = 0;
};
