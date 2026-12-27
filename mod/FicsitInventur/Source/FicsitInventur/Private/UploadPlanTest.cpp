#include "Misc/AutomationTest.h"
#include "UploadPlan.h"

#if WITH_DEV_AUTOMATION_TESTS
IMPLEMENT_SIMPLE_AUTOMATION_TEST(FUploadPlanTest, "FicsitInventur.Upload", EAutomationTestFlags::EditorContext | EAutomationTestFlags::EngineFilter)

bool FUploadPlanTest::RunTest(const FString&)
{
	static const int32 Ids[3] = {};
	const void* Plate = &Ids[0];
	const void* Rod = &Ids[1];
	const void* Tool = &Ids[2];
	const FRefillSlot Free;
	using FCount = TMap<const void*, int32>;

	{
		FCount Left{ { Plate, 400 }, { Rod, 50 } };
		const TArray<FUploadMove> M = PlanUpload({ { Plate, 200 }, Free, { Plate, 200 }, { Rod, 50 } }, { Free, Free }, { { Plate, 1000 }, { Rod, 1000 } }, Left);
		TestTrue(TEXT("one stack for each free slot"), M.Num() == 2 && M[0].From == 0 && M[0].To == 0 && M[1].From == 2 && M[1].To == 1);
		TestEqual(TEXT("the rest waits"), Left[Rod], 50);
	}
	{
		FCount Left{ { Plate, 400 }, { Rod, 50 } };
		const TArray<FUploadMove> M = PlanUpload({ { Plate, 200 }, { Plate, 200 }, { Rod, 50 } }, { Free, Free, Free }, { { Plate, 30 }, { Rod, 1000 } }, Left);
		TestTrue(TEXT("only one stack for the last bit of room"), M.Num() == 2 && M[0].From == 0 && M[1].From == 2);
	}
	{
		FCount Left{ { Plate, 200 } };
		TestEqual(TEXT("what is already uploading takes room"), PlanUpload({ { Plate, 200 } }, { { Plate, 100 }, Free }, { { Plate, 100 } }, Left).Num(), 0);
		TestEqual(TEXT("depot full"), PlanUpload({ { Plate, 200 } }, { Free }, { { Plate, 0 } }, Left).Num(), 0);
		TestEqual(TEXT("not allowed in the depot"), PlanUpload({ { Plate, 200 } }, { Free }, {}, Left).Num(), 0);
		TestEqual(TEXT("no upload slot unlocked"), PlanUpload({ { Plate, 200 } }, {}, { { Plate, 1000 } }, Left).Num(), 0);
		TestEqual(TEXT("own state stays"), PlanUpload({ { Plate, 1, false } }, { Free }, { { Plate, 1000 } }, Left).Num(), 0);
		TestEqual(TEXT("picked up later stays"), PlanUpload({ { Rod, 50 } }, { Free }, { { Rod, 1000 } }, Left).Num(), 0);
	}
	{
		FCount Left{ { Plate, 0 } };
		const TArray<FUploadMove> M = PlanUpload({ { Rod, 1 }, Free }, { { Plate, 70 }, { Rod, 5 } }, { { Plate, 0 }, { Rod, 0 } }, Left);
		TestTrue(TEXT("what no longer fits comes back, your own upload stays"), M.Num() == 1 && M[0].bBack && M[0].From == 0 && M[0].To == 1);
		TestEqual(TEXT("no free slot: it waits"), PlanUpload({ { Rod, 1 } }, { { Plate, 70 } }, { { Plate, 0 } }, Left).Num(), 0);
	}

	// Whole uploads with random inventories, one item after the other as the game does it
	FRandomStream Random(11);
	for (int32 Round = 0; Round < 1000; ++Round)
	{
		const void* Items[] = { Plate, Rod, Tool };
		TArray<FRefillSlot> Inventory, Upload;
		for (int32 i = Random.RandRange(1, 12); i > 0; --i)
		{
			const int32 Pick = Random.RandRange(0, 3);
			Inventory.Add(Pick == 3 ? Free : FRefillSlot{ Items[Pick], Random.RandRange(1, 20), Items[Pick] != Tool });
		}
		Upload.SetNum(Random.RandRange(1, 5));
		FCount Room, Depot, Left, Before;
		for (const void* Item : Items)
		{
			Room.Add(Item, Random.RandRange(0, 60));
			Depot.Add(Item, 0);
			for (const FRefillSlot& S : Inventory) if (S.Item == Item) Before.FindOrAdd(Item) += S.Num;
			if (Before.Contains(Item)) Left.Add(Item, Before[Item]);
		}
		int32 Turn = 0;
		for (; Turn < 2000; ++Turn)
		{
			FCount Now;
			for (const void* Item : Items) Now.Add(Item, Room[Item] - Depot[Item]);
			const TArray<FUploadMove> Moves = PlanUpload(Inventory, Upload, Now, Left);
			for (const FUploadMove& M : Moves)
			{
				FRefillSlot& From = M.bBack ? Upload[M.From] : Inventory[M.From];
				FRefillSlot& To = M.bBack ? Inventory[M.To] : Upload[M.To];
				if (To.Item || !From.Item) AddError(TEXT("moved onto something, or moved nothing"));
				Swap(From, To);
			}
			FRefillSlot* Working = Upload.FindByPredicate([&](const FRefillSlot& S) { return S.Item && Depot[S.Item] < Room[S.Item]; });
			if (Working) { ++Depot[Working->Item]; if (--Working->Num == 0) *Working = Free; }
			else if (Moves.IsEmpty()) break;
		}
		if (Turn == 2000) AddError(TEXT("never finished"));
		for (const void* Item : Items)
		{
			int32 Kept = 0;
			for (const FRefillSlot& S : Inventory) if (S.Item == Item) Kept += S.Num;
			for (const FRefillSlot& S : Upload) if (S.Item == Item) Kept += S.Num;
			const int32 Had = Before.FindRef(Item);
			if (Kept + Depot[Item] != Had) AddError(TEXT("items lost or made up"));
			if (Depot[Item] != (Item == Tool ? 0 : FMath::Min(Had, Room[Item]))) AddError(TEXT("did not upload exactly what fits"));
		}
	}
	return true;
}
#endif
