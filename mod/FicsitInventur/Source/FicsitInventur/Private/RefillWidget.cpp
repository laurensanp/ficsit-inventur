#include "RefillWidget.h"
#include "Refill.h"
#include "Blueprint/WidgetTree.h"
#include "Components/Border.h"
#include "Components/ButtonSlot.h"
#include "Components/Image.h"
#include "Components/ScrollBox.h"
#include "Components/SizeBox.h"
#include "Components/TextBlock.h"
#include "Components/VerticalBox.h"
#include "Components/VerticalBoxSlot.h"
#include "Components/WrapBox.h"
#include "Engine/Engine.h"
#include "Engine/Font.h"
#include "Engine/Texture2D.h"
#include "FGCentralStorageSubsystem.h"
#include "FGCharacterPlayer.h"
#include "GameFramework/PlayerController.h"
#include "Patching/WidgetBlueprintHookManager.h"
#include "Resources/FGItemDescriptor.h"
#include "Styling/SlateTypes.h"

// Same colours as the overlay, taken from the game's HUD
static const FLinearColor Orange(FColor(236, 142, 52));
static const FLinearColor Dark(FColor(20, 20, 22, 225));
static const FLinearColor Grey(FColor(58, 58, 62));
static const FLinearColor Light(FColor(225, 225, 225));
static constexpr float Width = 216.0f;
static constexpr double ResultSeconds = 12.0;

URefillButton::URefillButton() { InitIsFocusable(false); }   // the inventory keeps the keyboard

void URefillButton::Setup(const FLinearColor& Color, TFunction<void()> InAction)
{
	Action = MoveTemp(InAction);
	SetColor(Color);
	OnClicked.AddUniqueDynamic(this, &URefillButton::Pressed);
}

void URefillButton::SetColor(const FLinearColor& Color)
{
	auto Brush = [](const FLinearColor& C) { FSlateBrush B; B.DrawAs = ESlateBrushDrawType::Image; B.TintColor = C; return B; };
	FButtonStyle Style;
	Style.SetNormal(Brush(Color)).SetHovered(Brush(FMath::Lerp(Color, FLinearColor::White, 0.2f))).SetPressed(Brush(Color * 0.7f)).SetDisabled(Brush(Color * 0.4f));
	Style.SetNormalPadding(FMargin(0)).SetPressedPadding(FMargin(0));
	SetStyle(Style);
}

UWidgetBlueprintHookData* URefillWidget::MakeHook()
{
	UWidgetBlueprintHookData* Hook = NewObject<UWidgetBlueprintHookData>(GetTransientPackage(), TEXT("FicsitInventurRefillHook"));
	Hook->WidgetClass = TSoftClassPtr<UUserWidget>(FSoftObjectPath(TEXT("/Game/FactoryGame/Character/Player/Widget_PlayerInventory.Widget_PlayerInventory_C")));
	Hook->NewWidgetClass = StaticClass();
	Hook->NewWidgetName = TEXT("FicsitInventurRefill");
	// Into the row that holds the depot, inventory and equipment windows, right after the inventory: beside them, covering nothing
	Hook->ParentWidgetType = EWidgetBlueprintHookParentType::Indirect_Child;
	Hook->ParentWidgetName = TEXT("mInventoryWindow");
	Hook->ParentSlotIndex = 2;
	UWidgetBlueprintHookSlot_Generic* Place = NewObject<UWidgetBlueprintHookSlot_Generic>(Hook);
	Place->Size = FSlateChildSize(ESlateSizeRule::Automatic);
	Place->Padding = FMargin(6, 0);
	Place->HorizontalAlignment = HAlign_Left;
	Place->VerticalAlignment = VAlign_Top;
	Hook->SlotConfiguration = Place;
	return Hook;
}

bool URefillWidget::Install()
{
	UWidgetBlueprintHookManager* Hooks = GEngine ? GEngine->GetEngineSubsystem<UWidgetBlueprintHookManager>() : nullptr;
	if (!Hooks) return false;
	UWidgetBlueprintHookData* Hook = MakeHook();
	if (!Hook->WidgetClass.LoadSynchronous()) return true;   // a game update moved the window; SML would crash on it
	Hook->AddToRoot();
	Hooks->RegisterWidgetBlueprintHook(Hook);
	return true;
}

AFGCharacterPlayer* URefillWidget::Pioneer() const
{
	const APlayerController* Controller = GetWorld() ? GetWorld()->GetFirstPlayerController() : nullptr;
	return Controller ? Cast<AFGCharacterPlayer>(Controller->GetPawn()) : nullptr;
}

TSharedRef<SWidget> URefillWidget::RebuildWidget()
{
	if (WidgetTree && !WidgetTree->RootWidget) Build();
	return Super::RebuildWidget();
}

UTextBlock* URefillWidget::Text(const FString& Value, int32 Size, const FLinearColor& Color)
{
	UTextBlock* Block = WidgetTree->ConstructWidget<UTextBlock>();
	FSlateFontInfo Font = Block->GetFont();
	if (UFont* GameFont = LoadObject<UFont>(nullptr, TEXT("/Game/FactoryGame/Interface/Font/DescriptionText.DescriptionText"))) Font.FontObject = GameFont;
	Font.Size = Size;
	Block->SetFont(Font);
	Block->SetColorAndOpacity(Color);
	Block->SetText(FText::FromString(Value));
	return Block;
}

URefillButton* URefillWidget::TextButton(UVerticalBox* Box, const FString& Label, const FString& Tip, const FLinearColor& Color, const FLinearColor& TextColor, TFunction<void()> Action)
{
	URefillButton* Button = WidgetTree->ConstructWidget<URefillButton>();
	Button->Setup(Color, MoveTemp(Action));
	Button->SetToolTipText(FText::FromString(Tip));
	CastChecked<UButtonSlot>(Button->AddChild(Text(Label, 12, TextColor)))->SetPadding(FMargin(8, 6));
	Box->AddChildToVerticalBox(Button)->SetPadding(FMargin(0, 6, 0, 0));
	return Button;
}

void URefillWidget::Build()
{
	USizeBox* Root = WidgetTree->ConstructWidget<USizeBox>();
	Root->SetWidthOverride(Width);
	WidgetTree->RootWidget = Root;
	UBorder* Panel = WidgetTree->ConstructWidget<UBorder>();
	Panel->SetBrushColor(Dark);
	Panel->SetPadding(FMargin(10));
	Root->AddChild(Panel);
	UVerticalBox* Box = WidgetTree->ConstructWidget<UVerticalBox>();
	Panel->AddChild(Box);

	Box->AddChildToVerticalBox(Text(TEXT("Depot Refill"), 14, Orange));
	RefillButton = TextButton(Box, TEXT("Refill"),
		TEXT("Fills every item on your list up to one stack from the Dimensional Depot.\nTakes only what you are missing and always leaves the reserve in the depot."),
		Orange, FLinearColor::Black, [this] { FRefill::Get().Start(Pioneer()); Refresh(); });
	UploadButton = TextButton(Box, TEXT(""),
		TEXT("Uploads everything in your inventory to the Dimensional Depot, one stack after the other, as far as the depot has room.\nGoes on when you close the inventory. Tools, weapons and other equipment stay, and so does what you pick up meanwhile. Click again to stop."),
		Grey, Light, [this]
		{
			FRefill& Refill = FRefill::Get();
			if (Refill.IsUploading()) Refill.StopUpload(TEXT("Upload stopped."));
			else Refill.StartUpload(Pioneer());
			Refresh();
		});
	ListButton = TextButton(Box, TEXT(""),
		TEXT("Choose the items to refill: click an item to put it on your list or take it off.\nShows what is in the depot, what you carry and what is on your list."),
		Grey, Light, [this]
		{
			const bool bOpen = ItemScroll->GetVisibility() != ESlateVisibility::Collapsed;
			if (!bOpen) FillItems();
			ItemScroll->SetVisibility(bOpen ? ESlateVisibility::Collapsed : ESlateVisibility::Visible);
		});
	KeepButton = TextButton(Box, TEXT(""),
		TEXT("How much always stays in the depot, of the most it can hold of each item.\nClick to change: 0, 25, 50 or 75 %."),
		Grey, Light, [this] { FRefill::Get().NextReserve(); Refresh(); });

	ResultText = Text(TEXT(""), 11, Light);
	ResultText->SetAutoWrapText(true);
	Box->AddChildToVerticalBox(ResultText)->SetPadding(FMargin(0, 8, 0, 0));

	USizeBox* Limit = WidgetTree->ConstructWidget<USizeBox>();
	Limit->SetMaxDesiredHeight(380);
	Box->AddChildToVerticalBox(Limit)->SetPadding(FMargin(0, 8, 0, 0));
	ItemScroll = WidgetTree->ConstructWidget<UScrollBox>();
	ItemScroll->SetVisibility(ESlateVisibility::Collapsed);
	Limit->AddChild(ItemScroll);
	ItemBox = WidgetTree->ConstructWidget<UWrapBox>();
	ItemBox->SetInnerSlotPadding(FVector2D(4, 4));
	ItemScroll->AddChild(ItemBox);
	Refresh();
}

void URefillWidget::FillItems()
{
	ItemBox->ClearChildren();
	const FRefill& Refill = FRefill::Get();
	TMap<FItemClass, int32> InDepot;
	if (AFGCentralStorageSubsystem* Depot = AFGCentralStorageSubsystem::Get(GetWorld()))
	{
		TArray<FItemAmount> All;
		Depot->GetAllItemsFromCentralStorage(All);
		for (const FItemAmount& A : All) if (A.ItemClass) InDepot.Add(A.ItemClass, A.Amount);
	}
	TSet<FItemClass> Shown;
	Shown.Append(Refill.List());
	for (const TPair<FItemClass, int32>& P : InDepot) Shown.Add(P.Key);
	if (const AFGCharacterPlayer* Me = Pioneer()) for (const TPair<FItemClass, int32>& P : FRefill::CountCarried(Me)) Shown.Add(P.Key);

	TArray<FItemClass> Sorted = Shown.Array();
	auto Name = [](FItemClass Item) { return UFGItemDescriptor::GetItemName(Item).ToString(); };
	Sorted.Sort([&](const FItemClass& A, const FItemClass& B)
	{
		const bool bA = Refill.IsOnList(A), bB = Refill.IsOnList(B);
		return bA != bB ? bA : Name(A) < Name(B);   // your list first
	});
	for (const FItemClass& Item : Sorted)
	{
		URefillButton* Button = WidgetTree->ConstructWidget<URefillButton>();
		Button->Setup(Refill.IsOnList(Item) ? Orange : Grey, [this, Item, WeakButton = TWeakObjectPtr<URefillButton>(Button)]
		{
			FRefill::Get().Toggle(Item);
			if (WeakButton.IsValid()) WeakButton->SetColor(FRefill::Get().IsOnList(Item) ? Orange : Grey);
			Refresh();
		});
		Button->SetToolTipText(FText::FromString(FString::Printf(TEXT("%s\n%d in the depot, one stack is %d"), *Name(Item), InDepot.FindRef(Item), UFGItemDescriptor::GetStackSize(Item))));
		UImage* Icon = WidgetTree->ConstructWidget<UImage>();
		Icon->SetBrushFromTexture(UFGItemDescriptor::GetSmallIcon(Item));
		Icon->SetDesiredSizeOverride(FVector2D(36, 36));
		CastChecked<UButtonSlot>(Button->AddChild(Icon))->SetPadding(FMargin(3));
		ItemBox->AddChildToWrapBox(Button);
	}
}

static void SetLabel(UButton* Button, const FString& Value)
{
	if (UTextBlock* Label = Cast<UTextBlock>(Button->GetChildAt(0))) Label->SetText(FText::FromString(Value));
}

void URefillWidget::Refresh()
{
	FRefill& Refill = FRefill::Get();
	UploadButton->SetIsEnabled(!Refill.IsBusy());
	SetLabel(UploadButton, Refill.IsUploading() ? FString::Printf(TEXT("Stop upload (%d left)"), Refill.UploadLeft()) : TEXT("Upload everything"));
	RefillButton->SetIsEnabled(!Refill.IsBusy());
	SetLabel(RefillButton, Refill.IsBusy() ? TEXT("Refilling ...") : TEXT("Refill"));
	SetLabel(ListButton, FString::Printf(TEXT("My items (%d)"), Refill.NumListed()));
	SetLabel(KeepButton, FString::Printf(TEXT("Keep %d %% in depot"), Refill.ReservePercent()));
	const bool bShow = !Refill.Message().IsEmpty() && Refill.MessageAge() < ResultSeconds;
	ResultText->SetVisibility(bShow ? ESlateVisibility::HitTestInvisible : ESlateVisibility::Collapsed);
	if (bShow) ResultText->SetText(FText::FromString(Refill.Message()));
}

void URefillWidget::NativeTick(const FGeometry& Geometry, float DeltaTime)
{
	Super::NativeTick(Geometry, DeltaTime);
	FRefill::Get().Update();
	Refresh();
}
