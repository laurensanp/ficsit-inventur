// What the panel relies on in the game's own assets: a game update that moves it fails here, not in the game.
#include "Misc/AutomationTest.h"
#include "Blueprint/WidgetTree.h"
#include "Components/HorizontalBox.h"
#include "FGRemoteCallObject.h"
#include "Patching/WidgetBlueprintHookManager.h"
#include "Refill.h"
#include "RefillWidget.h"
#include "Resources/FGItemDescriptor.h"

#if WITH_DEV_AUTOMATION_TESTS
IMPLEMENT_SIMPLE_AUTOMATION_TEST(FRefillWidgetTest, "FicsitInventur.Panel", EAutomationTestFlags::EditorContext | EAutomationTestFlags::EngineFilter)

bool FRefillWidgetTest::RunTest(const FString&)
{
	const UWidgetBlueprintHookData* Hook = URefillWidget::MakeHook();
	const UPanelWidget* Row = Hook->ResolveParentWidgetOnArchetype();
	if (TestNotNull(TEXT("the row of windows is there"), Row))
	{
		TestTrue(TEXT("it is a horizontal box"), Row->IsA<UHorizontalBox>());
		TestEqual(TEXT("the place is right after the inventory"), Row->GetChildAt(Hook->ParentSlotIndex - 1)->GetName(), FString(TEXT("mInventoryWindow")));
	}

	UClass* Calls = LoadClass<UFGRemoteCallObject>(nullptr, TEXT("/Game/FactoryGame/Character/Player/BP_RemoteCallObject.BP_RemoteCallObject_C"));
	const UFunction* Move = Calls ? Calls->FindFunctionByName(TEXT("Server_MoveItemFromCentralStorage")) : nullptr;
	if (TestNotNull(TEXT("the depot call is there"), Move))
	{
		TestTrue(TEXT("it runs on the server"), Move->HasAllFunctionFlags(FUNC_NetServer | FUNC_NetReliable));
		TestEqual(TEXT("inventory and amount"), (int32)Move->NumParms, 2);
	}

	const UFunction* MoveStack = Calls ? Calls->FindFunctionByName(TEXT("Server_MoveItem")) : nullptr;
	TestTrue(TEXT("the move call is there and unchanged"), MoveStack && FRefill::IsMoveCall(MoveStack));

	auto Item = [](const TCHAR* Path) { return LoadClass<UFGItemDescriptor>(nullptr, Path); };
	TestTrue(TEXT("the Factory Cart stays with you"), FRefill::IsEquipment(Item(TEXT("/Game/FactoryGame/Resource/Equipment/GolfCart/Desc_GolfCart.Desc_GolfCart_C"))));
	TestTrue(TEXT("the Portable Miner stays with you"), FRefill::IsEquipment(Item(TEXT("/Game/FactoryGame/Resource/Equipment/PortableMiner/BP_ItemDescriptorPortableMiner.BP_ItemDescriptorPortableMiner_C"))));
	TestTrue(TEXT("the Medicinal Inhaler stays with you"), FRefill::IsEquipment(Item(TEXT("/Game/FactoryGame/Resource/Equipment/Medkit/Desc_Medkit.Desc_Medkit_C"))));
	const FItemClass Plate = Item(TEXT("/Game/FactoryGame/Resource/Parts/IronPlate/Desc_IronPlate.Desc_IronPlate_C"));
	TestTrue(TEXT("a part is uploaded"), Plate && !FRefill::IsEquipment(Plate));

	URefillWidget* Panel = NewObject<URefillWidget>(GetTransientPackage());
	Panel->Initialize();
	const TSharedRef<SWidget> Slate = Panel->TakeWidget();
	Slate->SlatePrepass(1.0f);
	TestEqual(TEXT("the panel has its width"), Slate->GetDesiredSize().X, 216.0f);
	TestTrue(TEXT("and content"), Slate->GetDesiredSize().Y > 80.0f);
	return true;
}
#endif
