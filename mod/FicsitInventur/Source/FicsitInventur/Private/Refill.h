// Refill from the Dimensional Depot: the list, the reserve and the one refill that may be running.
#pragma once
#include "CoreMinimal.h"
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
	double MessageTime() const { return LastMessageTime; }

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
};
