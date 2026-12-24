#!/bin/zsh
set -eu

project_dir=${0:A:h}
repo_dir=${project_dir:h}
source "$project_dir/signing-profile.sh"
# 只保留一个构建位置，避免 Spotlight 将构建副本和已安装应用同时列出。
build_dir="$project_dir/bin/Build.noindex"
bundle="$build_dir/BetterFI.app"
mkdir -p "$build_dir"
staging=$(mktemp -d "$build_dir/.stage.XXXXXXXX")
trap 'rm -rf -- "$staging"' EXIT

dotnet_path=${BETTERGI_DOTNET:-dotnet}
windows_project="$repo_dir/BetterGenshinImpact/BetterGenshinImpact.csproj"
windows_version=$(xmllint --xpath 'string(/Project/PropertyGroup/Version)' "$windows_project")
pick_assets_version=$(xmllint --xpath 'string(/Project/ItemGroup/PackageReference[@Include="BetterGI.Assets.Other"]/@Version)' "$windows_project")
map_assets_version=$(xmllint --xpath 'string(/Project/ItemGroup/PackageReference[@Include="BetterGI.Assets.Map"]/@Version)' "$windows_project")
model_assets_version=$(xmllint --xpath 'string(/Project/ItemGroup/PackageReference[@Include="BetterGI.Assets.Model"]/@Version)' "$windows_project")
if [[ -z "$pick_assets_version" || -z "$map_assets_version" || -z "$model_assets_version" ]]; then
    printf '无法从 Windows 项目读取 BetterGI 资源包版本。\n' >&2
    exit 1
fi
contents="$staging/BetterFI.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"

# 直接打包 Windows 源文件，macOS 与同次构建的原版页面使用同一份 XAML。
ui_source="$repo_dir/BetterGenshinImpact"
ui_resources="$contents/Resources/WindowsUI"
mkdir -p "$ui_resources/"{Fonts,Images}
cp "$ui_source/App.xaml" "$ui_resources/App.xaml"
while IFS= read -r -d '' source; do
    relative="${source#$ui_source/}"
    [[ "$relative" == *QuestVoice* ]] && continue
    mkdir -p "$ui_resources/${relative:h}"
    cp "$source" "$ui_resources/$relative"
done < <(find "$ui_source/View" -type f -name '*.xaml' -print0)
cp "$ui_source/Resources/Fonts/"{MiSans-Regular,Fgi-Regular}.ttf "$ui_resources/Fonts/"
cp "$ui_source/Resources/Images/account-records-watermark.png" "$ui_resources/Images/"
cp -X "$project_dir/Branding/banner.png" "$ui_resources/Images/"
cp "$project_dir/Fluent/"{FluentSystemIcons-Regular.ttf,FluentSystemIcons-Filled.ttf,Symbols.json,LICENSE,FluentSystemIcons.LICENSE} "$ui_resources/Fonts/"
cp "$project_dir/Fluent/"{Dark,Light,MainNavigation}.xaml "$ui_resources/"

# 应用内徽章和 Finder、Dock 使用的系统图标分别打包。
logo="$project_dir/Branding/logo.png"
sips -z 128 128 "$logo" --out "$ui_resources/Images/logo.png" >/dev/null
# 签名要求包内图标没有 Finder 扩展属性或资源分支。
cp -X "$project_dir/Branding/BetterFI.icns" "$contents/Resources/BetterFI.icns"

"$dotnet_path" publish "$project_dir/Recognition/BetterFI.Mac.Recognition.csproj" \
    --configuration Release --runtime osx-arm64 --self-contained true --nologo \
    "-p:BetterGIPickAssetsVersion=$pick_assets_version" "-p:BetterGIMapAssetsVersion=$map_assets_version" \
    "-p:BetterGIModelAssetsVersion=$model_assets_version" \
    --output "$contents/Resources/Recognition"

# 本机 HTTP、WebSocket 与 MCP 共用一个独立进程，所有协议关闭时不启动。
"$dotnet_path" publish "$project_dir/ExternalAccess/BetterFI.Mac.ExternalAccess.csproj" \
    --configuration Release --runtime osx-arm64 --self-contained true --nologo \
    --output "$contents/Resources/ExternalAccess"

for key in F E G L; do
    cp "$repo_dir/BetterGenshinImpact/GameTask/AutoPick/Assets/1920x1080/$key.png" "$contents/Resources/$key.png"
done
cp "$repo_dir/BetterGenshinImpact/GameTask/AutoTrackPath/Assets/tp.json" "$contents/Resources/TeleportPoints.json"
mkdir -p "$contents/Resources/Teleport"
cp "$repo_dir/BetterGenshinImpact/GameTask/QuickTeleport/Assets/1920x1080/"*.png "$contents/Resources/Teleport/"
element_templates="$repo_dir/BetterGenshinImpact/GameTask/Common/Element/Assets/1920x1080"
wood_templates="$repo_dir/BetterGenshinImpact/GameTask/AutoWood/Assets/1920x1080"
cp "$element_templates/"{paimon_menu,in_domain,page_close_white,btn_back_teyvat,wonderland_close,btn_black_confirm,party_btn_choose_view,party_btn_delete}.png "$contents/Resources/Teleport/"
cp "$wood_templates/"{menu_bag,exit_welcome,confirm}.png "$contents/Resources/Teleport/"
fish_templates="$repo_dir/BetterGenshinImpact/GameTask/AutoFishing/Assets/1920x1080"
cp "$fish_templates/"{switch_bait,wait_bite,lift_rod,exit_fishing}.png "$contents/Resources/Teleport/"
cp "$element_templates/btn_white_confirm.png" "$contents/Resources/Teleport/"
skill_assets="$contents/Resources/SkillCooldown"
fight_assets="$ui_source/GameTask/AutoFight/Assets"
mkdir -p "$skill_assets"
cp "$element_templates/"{paimon_menu,in_domain,index_1,index_2,index_3,index_4,current_avatar_threshold}.png "$skill_assets/"
cp "$fight_assets/1920x1080/"{p,1p}.png "$fight_assets/combat_avatar.json" "$skill_assets/"
# 独立战斗的识图模板和随包策略，用户策略继续保存在应用数据目录。
cp "$fight_assets/1920x1080/"{experience_57,experience_58,experience_60}.png "$contents/Resources/Teleport/"
cp "$fight_assets/1920x1080/confirm.png" "$contents/Resources/Teleport/fight_confirm.png"
cp -R "$ui_source/User/AutoFight" "$contents/Resources/CombatStrategies"
zsh "$project_dir/check-auto-fight.sh"
"$contents/Resources/Recognition/BetterFI.Mac.Recognition" --skill-cooldown-self-test "$skill_assets"
# 离线验证采集、挖矿、冷却提示、赶路与联动窗口布局。
xcrun swiftc -parse-as-library -swift-version 6 \
    "$project_dir"/App/{SkillCooldownAvatar,SkillCooldownSlot,MapRouteOptions,MapCombatCommands,MapRouteSkillPlan,MapRouteError,MapVaresaDash}.swift \
    "$project_dir/Tests/MapRouteSkillChecks.swift" -o "$staging/MapRouteSkillChecks"
"$staging/MapRouteSkillChecks" "$skill_assets/combat_avatar.json"
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    "$project_dir"/App/{PlayCoverGame,GameLaunchSettings}.swift "$project_dir/Tests/GameLaunchChecks.swift" \
    -o "$staging/GameLaunchChecks"
"$staging/GameLaunchChecks"
cp "$repo_dir/BetterGenshinImpact/GameTask/AutoPick/Assets/1920x1080/icon_settings.png" "$contents/Resources/icon_settings.png"
story_source="$ui_source/GameTask/AutoSkip/Assets"
story_assets="$contents/Resources/AutoStory"
mkdir -p "$story_assets"
cp "$story_source/1920x1080/"*.png "$story_source/hangout.json" "$story_assets/"
cp "$project_dir/Recognition/Assets/ControllerStory/"*.png "$story_assets/"
cp "$ui_source/GameTask/UseRedeemCode/Assets/1920x1080/esc_return_button.png" "$story_assets/"
cp "$contents/Resources/"{F,E,G}.png "$story_assets/"
cp "$contents/Resources/Teleport/"{paimon_menu,MapScaleButton,MapSettingsButton,btn_black_confirm,btn_white_confirm}.png "$story_assets/"
# 启动门和月卡模板沿用游戏任务资源，派蒙和原石复用 AutoStory 中的同名图片。
mkdir -p "$contents/Resources/GameLoading"
cp "$ui_source/GameTask/GameLoading/Assets/1920x1080/"{choose_enter_game,enter_game,girl_moon,welkin_moon_logo}.png \
    "$contents/Resources/GameLoading/"
for check in GameEntryVisionChecks GameEntryFlowChecks; do
    xcrun swiftc -parse-as-library -swift-version 6 -O -target arm64-apple-macosx14.0 \
        "$project_dir"/App/{StoryTextRecognition,RedeemMenuRecognition,GameEntryVision,GameEntryFlow}.swift \
        "$project_dir/Tests/$check.swift" -o "$staging/$check"
    "$staging/$check" "$contents/Resources"
done
for rule in default_pause pause select; do
    mv "$contents/Resources/Recognition/StoryRules/${rule}_options.json" "$story_assets/"
done
mv "$contents/Resources/Recognition/StoryRules/Synopsis" "$story_assets/Synopsis"
test -s "$contents/Resources/Recognition/StoryVoice/silero_vad.onnx"
"$contents/Resources/Recognition/BetterFI.Mac.Recognition" --story-self-test "$story_assets"
# 用打包后的结局表验证原版优先级。独立测试不启动应用，也不连接游戏。
xcrun swiftc -parse-as-library -swift-version 6 "$project_dir/App/AutoHangoutRoute.swift" \
    "$project_dir/Tests/AutoHangoutChecks.swift" -o "$staging/AutoHangoutChecks"
"$staging/AutoHangoutChecks" "$story_assets/hangout.json"
# 用真实的正经、搞笑资料库验证台词、回复和展示时序，不连接游戏。
xcrun swiftc -parse-as-library -swift-version 6 "$project_dir/App/StorySynopsis.swift" \
    "$project_dir/Tests/StorySynopsisChecks.swift" -o "$staging/StorySynopsisChecks"
"$staging/StorySynopsisChecks" "$story_assets/Synopsis"
# 兑换码的离线检查只使用独立剪贴板和合成画面。附加 --vision 可验证当前系统的 OCR。
xcrun swiftc -parse-as-library -swift-version 6 -O -target arm64-apple-macosx14.0 \
    "$project_dir"/App/{RedeemCodeParser,RedeemCodeFlow,RedeemCodePage,StoryTextRecognition,RedeemMenuRecognition,RedeemPasteboard}.swift \
    "$project_dir"/Tests/{RedeemCode,RedeemMenu,RedeemPasteboard,RedeemVision}Checks.swift -o "$staging/RedeemCodeChecks"
"$staging/RedeemCodeChecks" "$contents/Resources"
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    "$project_dir"/App/{RedeemCodeParser,RedeemCodeInput}.swift "$project_dir/Tests/RedeemCodeInputChecks.swift" \
    -o "$staging/RedeemCodeInputChecks"
"$staging/RedeemCodeInputChecks"
# 七圣召唤离线判定复用原版模板、卡牌费用、角色别名和策略，独立测试不连接游戏。
tcg_source="$ui_source/GameTask/AutoGeniusInvokation/Assets"
tcg_assets="$contents/Resources/Tcg"
mkdir -p "$tcg_assets/Strategies"
cp -R "$tcg_source/1920x1080" "$tcg_assets/"
cp "$tcg_source/"{Recognition,tcg_character_card}.json "$fight_assets/combat_avatar.json" "$tcg_assets/"
cp "$ui_source/User/AutoGeniusInvokation/"*.txt "$tcg_assets/Strategies/"
cp "$project_dir/Recognition/Starter/"*.txt "$tcg_assets/Strategies/"
"$contents/Resources/Recognition/BetterFI.Mac.Recognition" --tcg-self-test "$tcg_assets"
# 七圣任务与主应用共用前台保护和识别管道。独立进程在任务结束时回收本局状态。
mkdir -p "$contents/Resources/TcgTask"
# 先离线校验两种键盘映射和 A/B 交换，不在构建时调用实战任务。
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    "$project_dir"/App/{PlayCoverGame,TcgKeyboard,TcgTaskTiming}.swift "$project_dir/Tests/TcgKeyboardChecks.swift" \
    -o "$staging/TcgKeyboardChecks"
"$staging/TcgKeyboardChecks"
# 单步操作只测试内存映射、旧画面拒绝及独立观察管道，绝不向系统投递按键。
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    "$project_dir"/App/{PlayCoverGame,AutoStoryProcess,TcgKeyboard,TcgFrame,TcgStep}.swift \
    "$project_dir/Tests/TcgStepChecks.swift" -o "$staging/TcgStepChecks"
"$staging/TcgStepChecks" "$contents/Resources"
# 离线验证 AI 求助的超时、重复指令、管道分帧及图片与日志隔离，不请求实际模型。
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    "$project_dir"/App/{TcgRecovery,TcgRecoveryStream}.swift "$project_dir/Tests/TcgRecoveryChecks.swift" \
    -o "$staging/TcgRecoveryChecks"
"$staging/TcgRecoveryChecks"
xcrun swiftc -parse-as-library -swift-version 6 -O -target arm64-apple-macosx14.0 \
    "$project_dir"/App/{PlayCoverGame,AutoStoryProcess,TcgKeyboard,TcgTaskTiming,TcgRecovery,TcgFrame}.swift \
    "$project_dir"/App/{BetterFIPaths,MapCaptureContent,DebugScreenshots,ExternalGameScreenshot}.swift "$project_dir/Tools/TcgTask.swift" \
    -o "$contents/Resources/TcgTask/BetterFI.TcgTask"
# 用内存事件检查按键宏，构建时不向系统或游戏发送输入。
zsh "$project_dir/check-key-macros.sh"
music_assets="$contents/Resources/MusicGame"
mkdir -p "$music_assets"
cp "$ui_source/GameTask/AutoMusicGame/Assets/1920x1080/"*.png "$music_assets/"
cp "$element_templates/btn_white_confirm.png" "$music_assets/"
"$contents/Resources/Recognition/BetterFI.Mac.Recognition" --music-self-test "$music_assets"
eat_assets="$contents/Resources/AutoEat"
mkdir -p "$eat_assets"
cp "$ui_source/GameTask/AutoEat/Assets/1920x1080/"{Recovery,Resurrection}.png "$eat_assets/"
cp "$story_assets/icon_option.png" "$contents/Resources/icon_option.png"
for key in F E G; do
    "$contents/Resources/Recognition/BetterFI.Mac.Recognition" --self-test "$contents/Resources/$key.png"
done
"$contents/Resources/Recognition/BetterFI.Mac.Recognition" --map-self-test "$contents/Resources/Recognition/MapAssets"
"$contents/Resources/Recognition/BetterFI.Mac.Recognition" --combat-self-test "$contents/Resources/Recognition/MapAssets" "$contents/Resources/Teleport"
"$contents/Resources/Recognition/BetterFI.Mac.Recognition" --quick-teleport-self-test "$contents/Resources/Recognition/MapAssets" "$contents/Resources/Teleport"
"$contents/Resources/Recognition/BetterFI.Mac.Recognition" --map-mask-self-test "$contents/Resources/Recognition/MapAssets" "$contents/Resources/Teleport"
for list in black white fuzzy_white; do
    test -s "$contents/Resources/Recognition/PickRules/default_pick_${list}_lists.json"
done

xcrun swiftc -j 4 -parse-as-library -swift-version 6 -O -target arm64-apple-macosx14.0 \
    "$project_dir"/App/*.swift -o "$contents/MacOS/BetterFI"
xcrun swiftc -parse-as-library -swift-version 6 -O -target arm64-apple-macosx14.0 \
    "$project_dir/Tools/MapScriptWorker.swift" -o "$contents/Resources/BetterFI.MapScript"
cp "$project_dir/App/Info.plist" "$contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :BetterFIWindowsVersion string $windows_version" "$contents/Info.plist"

# 与 BetterFI 自身的构建号及 Windows 基线分开标注移植来源。
/usr/libexec/PlistBuddy -c "Add :BetterFIUpstreamVersion string 0.68.0" "$contents/Info.plist"

if [[ "$signing_profile" == tcg ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier io.bettergi.mac.tcg" "$contents/Info.plist"
fi
if [[ -f "$keychain" && -f "$password_file" ]]; then
    security unlock-keychain -p "$(<"$password_file")" "$keychain"
    codesign --force --keychain "$keychain" --sign "$identity" "$contents/Resources/TcgTask/BetterFI.TcgTask"
    codesign --force --keychain "$keychain" --sign "$identity" "$contents/Resources/ExternalAccess/BetterFI.Mac.ExternalAccess"
    codesign --force --keychain "$keychain" --sign "$identity" "$staging/BetterFI.app"
else
    printf '提示：未找到固定签名身份，本次使用临时签名。运行 zsh MacOS/setup-signing.sh 可避免重复授权。\n' >&2
    codesign --force --sign - "$contents/Resources/TcgTask/BetterFI.TcgTask"
    codesign --force --sign - "$contents/Resources/ExternalAccess/BetterFI.Mac.ExternalAccess"
    codesign --force --sign - "$staging/BetterFI.app"
fi
codesign --verify --strict "$staging/BetterFI.app"
if [[ -d "$bundle" ]]; then
    rm -r -- "$bundle"
fi
mv "$staging/BetterFI.app" "$bundle"
printf '%s\n' "$bundle"
