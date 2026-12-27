// The upload rules without any game code, so that they can be tested (UploadPlanTest.cpp).
#pragma once
#include "RefillPlan.h"

struct FUploadMove
{
	int32 From = 0;
	int32 To = 0;
	bool bBack = false;   // true: from the upload slots back to the inventory
};

// The next moves: stacks into free upload slots while the depot still has room for them, and what no longer fits back out.
// Room: item -> how many more the depot takes; items that are not in it cannot be uploaded.
// Left: item -> how many are still to go, so that what you pick up later stays with you. Lowered by what is moved.
inline TArray<FUploadMove> PlanUpload(const TArray<FRefillSlot>& Inventory, const TArray<FRefillSlot>& Upload,
	TMap<const void*, int32> Room, TMap<const void*, int32>& Left)
{
	TArray<FUploadMove> Moves;
	TArray<int32> Free;
	for (int32 i = 0; i < Inventory.Num(); ++i) if (!Inventory[i].Item) Free.Add(i);
	for (int32 i = 0; i < Upload.Num(); ++i)
	{
		int32* R = Upload[i].Item ? Room.Find(Upload[i].Item) : nullptr;
		if (!R) continue;
		// The depot is full: this one would block the slot for ever. Only what this upload has put there
		if (*R <= 0 && Left.Contains(Upload[i].Item) && !Free.IsEmpty())
		{
			Moves.Add({ i, Free[0], true });
			Free.RemoveAt(0);
		}
		*R -= Upload[i].Num;
	}
	int32 Next = 0;
	for (int32 i = 0; i < Upload.Num(); ++i)
	{
		if (Upload[i].Item) continue;
		for (; Next < Inventory.Num(); ++Next)
		{
			const FRefillSlot& S = Inventory[Next];
			int32* R = S.Item && S.bStackable ? Room.Find(S.Item) : nullptr;
			int32* L = R ? Left.Find(S.Item) : nullptr;
			if (!L || *L <= 0 || *R <= 0) continue;
			*R -= S.Num;
			*L = FMath::Max(0, *L - S.Num);
			Moves.Add({ Next++, i, false });
			break;
		}
	}
	return Moves;
}
