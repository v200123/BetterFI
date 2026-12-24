#!/bin/zsh
# 仅解析临时策略和可选的本地文件，所有输入映射都在内存中核对。
set -eu
base=${0:A:h}
check_dir=$(mktemp -d "${TMPDIR:-/tmp}/BetterFI-AutoFight.XXXXXXXX")
trap 'rm -rf -- "$check_dir"' EXIT
mkdir -p "$check_dir/SkillCooldown" "$check_dir/CombatStrategies/首层"
printf '砂糖 e\n' > "$check_dir/CombatStrategies/首层/测试队伍.txt"
cp "$base/../BetterGenshinImpact/GameTask/AutoFight/Assets/combat_avatar.json" "$check_dir/SkillCooldown/"
# 模拟画面与输入端，仅复用实际的策略调度和手柄映射。不会截屏或向游戏发键。
if [[ "${1:-}" == "--execution" ]]; then
    xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
        "$base"/App/{AutoFightTask,AutoFightFinishOptions,CombatAvatarAction,CombatDamageReader,CombatDetectionOverlay,CombatLootTask,CombatSearchPattern}.swift \
        "$base"/App/{ControllerCombat,MapRouteController,PlayCoverGame,MapCombatCommands,MapRouteOptions,MapRouteValue,MapRoutePoint,MapRouteError,MapRouteScene}.swift \
        "$base"/App/{MapTeleportInterface,CombatCommands,CombatInput,CombatStrategyLibrary,CombatRecording,ConditionalCombatStrategy,BetterFIPaths,MapTextReader}.swift \
        "$base/Tests/AutoFightExecutionChecks.swift" -o "$check_dir/Execution"
    "$check_dir/Execution"
    shift
fi

xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    "$base"/App/{PlayCoverGame,BetterFIPaths,CombatCommands,CombatInput,CombatRecording,CombatStrategyLibrary,ConditionalCombatStrategy,ControllerCombat}.swift \
    "$base"/App/{MapRouteController,MapRouteError,MapCombatCommands,MapRouteOptions,MapRoutePoint,MapRouteValue}.swift \
    "$base/Tests/AutoFightChecks.swift" -o "$check_dir/AutoFightChecks"
"$check_dir/AutoFightChecks" "$check_dir" "$@"
