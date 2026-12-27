// The refill rules without any game code, so that they can be tested (RefillPlanTest.cpp).
#pragma once
#include "CoreMinimal.h"

struct FRefillSlot
{
	const void* Item = nullptr;   // the item class, nullptr = empty slot
	int32 Num = 0;
	bool bStackable = true;       // false: carries its own state (e.g. a used tool), nothing can be put on top
};

struct FRefillNeed
{
	const void* Item = nullptr;
	int32 Stack = 0;       // full stack of this item
	int32 Depot = 0;       // in the depot now
	int32 DepotLimit = 0;  // the most the depot can hold of it
	int32 Extra = 0;       // carried outside the slots, e.g. equipped
};

enum class ERefillLimit : uint8 { None, Depot, Space };

struct FRefillStep
{
	const void* Item = nullptr;
	int32 Take = 0;
	int32 Missing = 0;     // still missing after Take
	ERefillLimit Limit = ERefillLimit::None;   // why
};

// Never taken out, so that one click does not empty the depot for you and everyone else on the server.
// Measured on what the depot can hold, not on what is in it: clicking again takes nothing more.
inline int32 RefillReserve(int32 DepotLimit, int32 Percent)
{
	return (int32)FMath::DivideAndRoundUp((int64)FMath::Max(0, DepotLimit) * FMath::Clamp(Percent, 0, 100), (int64)100);
}

// What to take so that every need reaches one stack. Needs that fit on stacks you already carry come first,
// the rest gets the empty slots in list order.
inline TArray<FRefillStep> PlanRefill(TArray<FRefillSlot> Slots, const TArray<FRefillNeed>& Needs, int32 ReservePercent)
{
	TArray<FRefillStep> OnTop, NewSlots, Nothing;
	TSet<const void*> Seen;
	int32 Empty = Slots.FilterByPredicate([](const FRefillSlot& S) { return !S.Item; }).Num();
	auto Plan = [&](const FRefillNeed& Need, bool bNewSlots)
	{
		int32 Have = Need.Extra, Room = 0;
		for (const FRefillSlot& S : Slots)
		{
			if (S.Item != Need.Item) continue;
			Have += S.Num;
			if (S.bStackable) Room += FMath::Max(0, Need.Stack - S.Num);
		}
		const int32 Want = FMath::Max(0, Need.Stack - Have);
		const int32 Available = FMath::Max(0, Need.Depot - RefillReserve(Need.DepotLimit, ReservePercent));
		const int32 Get = FMath::Min(Want, Available);
		if ((Get > Room) != bNewSlots) return;

		const bool bUsesSlot = Get > Room && Empty > 0;
		if (bUsesSlot) --Empty;   // Get is at most one stack, so one slot is enough
		FRefillStep Step;
		Step.Item = Need.Item;
		Step.Take = bUsesSlot ? Get : FMath::Min(Get, Room);
		Step.Missing = Want - Step.Take;
		Step.Limit = !Step.Missing ? ERefillLimit::None : Step.Take < Get ? ERefillLimit::Space : ERefillLimit::Depot;
		(Step.Take == 0 ? Nothing : bNewSlots ? NewSlots : OnTop).Add(Step);
	};
	TArray<FRefillNeed> Unique;
	for (const FRefillNeed& Need : Needs)
	{
		bool bTwice = false;
		if (Need.Item && Need.Stack > 0) Seen.Add(Need.Item, &bTwice);
		if (Need.Item && Need.Stack > 0 && !bTwice) Unique.Add(Need);
	}
	for (const FRefillNeed& Need : Unique) Plan(Need, false);
	for (const FRefillNeed& Need : Unique) Plan(Need, true);
	OnTop.Append(NewSlots);
	OnTop.Append(Nothing);
	return OnTop;
}
