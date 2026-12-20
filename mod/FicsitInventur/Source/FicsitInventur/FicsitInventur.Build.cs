using UnrealBuildTool;

// Abhängigkeiten wie in SMLs Vorlage Mods/Alpakit/Templates/CPPAndBlueprintBlank:
// die FactoryGame-Header brauchen diese Module, auch wenn die Mod selbst sie nicht direkt nutzt.
public class FicsitInventur : ModuleRules
{
	public FicsitInventur(ReadOnlyTargetRules Target) : base(Target)
	{
		PCHUsage = PCHUsageMode.UseExplicitOrSharedPCHs;
		CppStandard = CppStandardVersion.Cpp20;

		PublicDependencyModuleNames.AddRange(new string[] {
			"Core", "CoreUObject", "Engine", "DeveloperSettings", "PhysicsCore", "InputCore",
			"GeometryCollectionEngine", "AnimGraphRuntime", "AssetRegistry", "NavigationSystem",
			"AIModule", "GameplayTasks", "SlateCore", "Slate", "UMG", "RenderCore", "CinematicCamera",
			"Foliage", "NetCore", "GameplayTags", "Json", "JsonUtilities",
			"DummyHeaders",
			"FactoryGame", "SML",
		});
		if (Target.Type == TargetRules.TargetType.Editor)
		{
			PublicDependencyModuleNames.Add("AnimGraph");
		}
	}
}
