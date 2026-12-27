#include "Misc/AutomationTest.h"
#include "RefillPlan.h"

#if WITH_DEV_AUTOMATION_TESTS
IMPLEMENT_SIMPLE_AUTOMATION_TEST(FRefillPlanTest, "FicsitInventur.Refill", EAutomationTestFlags::EditorContext | EAutomationTestFlags::EngineFilter)

bool FRefillPlanTest::RunTest(const FString&)
{
	static const int32 Ids[3] = {};
	const void* Plate = &Ids[0];
	const void* Rod = &Ids[1];
	const void* Other = &Ids[2];
	const FRefillSlot Free;
	// Need: stack 200, depot can hold 1000, so 250 stay in it at 25 %
	auto Need = [](const void* Item, int32 Depot, int32 Extra = 0) { return FRefillNeed{ Item, 200, Depot, 1000, Extra }; };
	auto One = [&](const TCHAR* What, const TArray<FRefillSlot>& Slots, const FRefillNeed& N, int32 Take, int32 Missing, ERefillLimit Limit, int32 Percent = 25)
	{
		const TArray<FRefillStep> P = PlanRefill(Slots, { N }, Percent);
		if (!TestEqual(What, P.Num(), 1)) return;
		TestEqual(FString(What) + TEXT(": take"), P[0].Take, Take);
		TestEqual(FString(What) + TEXT(": missing"), P[0].Missing, Missing);
		TestTrue(FString(What) + TEXT(": reason"), P[0].Limit == Limit);
	};

	One(TEXT("nothing carried: one stack"), { Free }, Need(Plate, 1000), 200, 0, ERefillLimit::None);
	One(TEXT("only the difference"), { { Plate, 150 } }, Need(Plate, 1000), 50, 0, ERefillLimit::None);
	One(TEXT("several partial stacks count together"), { { Plate, 60 }, { Plate, 70 }, { Plate, 30 } }, Need(Plate, 1000), 40, 0, ERefillLimit::None);
	One(TEXT("exactly enough"), { { Plate, 200 }, Free }, Need(Plate, 1000), 0, 0, ERefillLimit::None);
	One(TEXT("more than enough"), { { Plate, 200 }, { Plate, 200 }, Free }, Need(Plate, 1000), 0, 0, ERefillLimit::None);
	One(TEXT("equipped ones count"), { Free }, FRefillNeed{ Plate, 1, 5, 5, 1 }, 0, 0, ERefillLimit::None);
	One(TEXT("stack size 1"), { Free }, FRefillNeed{ Plate, 1, 5, 5, 0 }, 1, 0, ERefillLimit::None);

	One(TEXT("the reserve stays in the depot"), { Free }, Need(Plate, 300), 50, 150, ERefillLimit::Depot);
	One(TEXT("at the reserve: nothing"), { Free }, Need(Plate, 250), 0, 200, ERefillLimit::Depot);
	One(TEXT("below the reserve: nothing, never negative"), { Free }, Need(Plate, 10), 0, 200, ERefillLimit::Depot);
	One(TEXT("empty depot"), { Free }, Need(Plate, 0), 0, 200, ERefillLimit::Depot);
	One(TEXT("reserve 0 may take the rest"), { Free }, Need(Plate, 30), 30, 170, ERefillLimit::Depot, 0);
	One(TEXT("reserve 100 takes nothing"), { Free }, Need(Plate, 1000), 0, 200, ERefillLimit::Depot, 100);

	One(TEXT("inventory full"), { { Other, 1 } }, Need(Plate, 1000), 0, 200, ERefillLimit::Space);
	One(TEXT("full, but room on the own stack"), { { Plate, 190 }, { Other, 1 } }, Need(Plate, 1000), 10, 0, ERefillLimit::None);
	One(TEXT("nothing stacks on an item with its own state"), { { Plate, 1, false } }, Need(Plate, 1000), 0, 199, ERefillLimit::Space);
	One(TEXT("an item with its own state counts, the rest gets a new slot"), { { Plate, 1, false }, Free }, Need(Plate, 1000), 199, 0, ERefillLimit::None);

	// The inventory fills up on the way: the stack on hand first, then the last slot, then "no room"; the others go on
	{
		const TArray<FRefillStep> P = PlanRefill({ { Rod, 100 }, Free }, { Need(Plate, 1000), Need(Other, 1000), Need(Rod, 1000) }, 25);
		if (TestEqual(TEXT("three steps"), P.Num(), 3))
		{
			TestTrue(TEXT("on hand first"), P[0].Item == Rod && P[0].Take == 100);
			TestTrue(TEXT("then the free slot"), P[1].Item == Plate && P[1].Take == 200);
			TestTrue(TEXT("then no room"), P[2].Item == Other && P[2].Take == 0 && P[2].Limit == ERefillLimit::Space);
		}
	}
	// An empty depot entry uses no slot
	{
		const TArray<FRefillStep> P = PlanRefill({ Free }, { Need(Plate, 0), Need(Rod, 1000) }, 25);
		TestTrue(TEXT("the slot goes to the item that is there"), P.Num() == 2 && P[0].Item == Rod && P[0].Take == 200);
	}
	TestEqual(TEXT("the same item twice in the list counts once"), PlanRefill({ Free, Free }, { Need(Plate, 1000), Need(Plate, 1000) }, 25).Num(), 1);
	TestEqual(TEXT("empty list"), PlanRefill({ Free }, {}, 25).Num(), 0);
	TestEqual(TEXT("the reserve is rounded up"), RefillReserve(1, 25), 1);

	// Clicking until nothing moves, with random inventories: nothing is lost or made up, the reserve and one stack hold
	FRandomStream Random(7);
	for (int32 Round = 0; Round < 2000; ++Round)
	{
		const void* Items[] = { Plate, Rod, Other };
		TArray<FRefillSlot> Slots;
		for (int32 i = Random.RandRange(1, 6); i > 0; --i)
		{
			const int32 Pick = Random.RandRange(0, 3);
			Slots.Add(Pick == 3 ? FRefillSlot() : FRefillSlot{ Items[Pick], Random.RandRange(1, 200), Random.RandRange(0, 4) > 0 });
		}
		TMap<const void*, int32> Depot;
		for (const void* Item : Items) Depot.Add(Item, Random.RandRange(0, 1000));
		auto Carried = [&](const void* Item) { int32 N = 0; for (const FRefillSlot& S : Slots) if (S.Item == Item) N += S.Num; return N; };
		TMap<const void*, int32> Before, DepotBefore = Depot;
		for (const void* Item : Items) Before.Add(Item, Carried(Item));

		for (int32 Click = 0; Click < 3; ++Click)
		{
			const TArray<FRefillStep> P = PlanRefill(Slots, { Need(Plate, Depot[Plate]), Need(Rod, Depot[Rod]) }, 25);
			for (const FRefillStep& Step : P)
			{
				if (Click > 0 && Step.Take) AddError(TEXT("a second click took something again"));
				int32 Left = Step.Take;   // as the game does it: on top first, then an empty slot
				for (FRefillSlot& S : Slots) if (S.Item == Step.Item && S.bStackable) { const int32 N = FMath::Min(Left, 200 - S.Num); S.Num += N; Left -= N; }
				for (FRefillSlot& S : Slots) if (Left && !S.Item) { S = { Step.Item, Left }; Left = 0; }
				if (Left) AddError(TEXT("planned more than fits"));
				Depot[Step.Item] -= Step.Take;
			}
		}
		for (const void* Item : Items)
		{
			if (Carried(Item) + Depot[Item] != Before[Item] + DepotBefore[Item]) AddError(TEXT("items lost or made up"));
			if (Carried(Item) > FMath::Max(200, Before[Item])) AddError(TEXT("more than one stack"));
			if (Depot[Item] < FMath::Min(250, DepotBefore[Item])) AddError(TEXT("the reserve was touched"));
		}
		if (Depot[Other] != DepotBefore[Other]) AddError(TEXT("took an item that is not on the list"));
	}
	return true;
}
#endif
