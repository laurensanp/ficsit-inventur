// The refill panel next to the player inventory. Built in code: the mod ships no assets.
#pragma once
#include "CoreMinimal.h"
#include "Blueprint/UserWidget.h"
#include "Components/Button.h"
#include "RefillWidget.generated.h"

class AFGCharacterPlayer;
class UScrollBox;
class UTextBlock;
class UVerticalBox;
class UWrapBox;

UCLASS()
class URefillButton : public UButton
{
	GENERATED_BODY()
public:
	URefillButton();
	void Setup(const FLinearColor& Color, TFunction<void()> InAction);
	void SetColor(const FLinearColor& Color);

private:
	UFUNCTION()
	void Pressed() { if (Action) Action(); }
	TFunction<void()> Action;
};

UCLASS()
class URefillWidget : public UUserWidget
{
	GENERATED_BODY()
public:
	// Adds the panel to the game's inventory window, once per game start
	static bool Install();
	static class UWidgetBlueprintHookData* MakeHook();

protected:
	virtual TSharedRef<SWidget> RebuildWidget() override;
	virtual void NativeTick(const FGeometry& Geometry, float DeltaTime) override;

private:
	void Build();
	UTextBlock* Text(const FString& Value, int32 Size, const FLinearColor& Color);
	URefillButton* TextButton(UVerticalBox* Box, const FString& Label, const FString& Tip, const FLinearColor& Color, const FLinearColor& TextColor, TFunction<void()> Action);
	void FillItems();
	void Refresh();
	AFGCharacterPlayer* Pioneer() const;

	UPROPERTY(Transient) TObjectPtr<URefillButton> RefillButton;
	UPROPERTY(Transient) TObjectPtr<URefillButton> UploadButton;
	UPROPERTY(Transient) TObjectPtr<URefillButton> ListButton;
	UPROPERTY(Transient) TObjectPtr<URefillButton> KeepButton;
	UPROPERTY(Transient) TObjectPtr<UTextBlock> ResultText;
	UPROPERTY(Transient) TObjectPtr<UScrollBox> ItemScroll;
	UPROPERTY(Transient) TObjectPtr<UWrapBox> ItemBox;
};
