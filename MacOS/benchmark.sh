#!/bin/zsh
set -eu

project_dir=${0:A:h}
mkdir -p "$project_dir/bin"
resources="$project_dir/bin/Build.noindex/BetterFI.app/Contents/Resources"

# 一条龙离线调度检查不启动游戏，不访问本机已保存的方案。
if [[ -z "${1:-}" || "${1:-}" == "--one-dragon" ]]; then
    xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
        "$project_dir"/App/{BetterFIPaths,MapDispatchGroup,MapRouteError,OneDragonFlow}.swift \
        "$project_dir/Tests/OneDragonChecks.swift" -o "$project_dir/bin/OneDragonChecks"
    "$project_dir/bin/OneDragonChecks"
    if [[ "${1:-}" == "--one-dragon" ]]; then exit 0; fi
fi

# 使用临时目录模拟废纸篓，不接触用户路线和配置组。
if [[ -z "${1:-}" || "${1:-}" == "--map-deletion" ]]; then
    xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
        "$project_dir"/App/{BetterFIPaths,MapDispatchGroup,MapRouteDeletion,MapRouteLibrary,MapRoute,MapRoutePoint,MapRouteValue,MapRouteScene,MapRouteError}.swift \
        "$project_dir/Tests/MapRouteDeletionChecks.swift" -o "$project_dir/bin/MapRouteDeletionChecks"
    "$project_dir/bin/MapRouteDeletionChecks"
    if [[ "${1:-}" == "--map-deletion" ]]; then exit 0; fi
fi

# 校验本地仓库缓存及请求次数，不下载官方文件。
if [[ -z "${1:-}" || "${1:-}" == "--map-repository" ]]; then
    xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
        "$project_dir"/App/{MapRouteRepository,MapRoute,MapRoutePoint,MapRouteValue,MapRouteScene,MapRouteError}.swift \
        "$project_dir/Tests/MapRouteRepositoryChecks.swift" -o "$project_dir/bin/MapRouteRepositoryChecks"
    "$project_dir/bin/MapRouteRepositoryChecks"
    if [[ "${1:-}" == "--map-repository" ]]; then exit 0; fi
fi

# 只生成测试画面，无需预先构建应用或连接游戏。
if [[ "${1:-}" == "--map-input" ]]; then
    xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
        "$project_dir"/App/{MapRecognitionWorker,MapMaskCadence,MapMaskProjection,MapRouteError,MapRouteScene}.swift \
        "$project_dir/Tests/MapRecognitionInputChecks.swift" -o "$project_dir/bin/MapRecognitionInputChecks"
    "$project_dir/bin/MapRecognitionInputChecks"
    exit 0
fi

# 独立偏好域和资源目录，复现系统 OCR 异常并用记录器代替游戏输入。
if [[ -z "${1:-}" || "${1:-}" == "--controller-replies" ]]; then
    reply_tests=$(mktemp -d "$project_dir/bin/.reply-checks.XXXXXXXX")
    trap 'rm -rf -- "$reply_tests"' EXIT
    for file in Recognition AutoStory F.png; do
        ln -s "$resources/$file" "$reply_tests/$file"
    done
    xcrun swiftc -j 4 -swift-version 6 -parse-as-library -target arm64-apple-macosx14.0 \
        "$project_dir"/App/{AutoStoryVision,AutoStoryService,AutoStorySettings,AutoStoryProcess,AutoHangoutRoute,PlayCoverGame,MapCaptureContent,StorySynopsis,StoryTextRecognition}.swift \
        "$project_dir"/App/{PickPrompt,PickPromptRecognizer,PickFramePixels,PickOCREngine,ControllerPickVision,ItemNameRecognizer}.swift \
        "$project_dir"/App/{BetterFIPaths,AutoStoryAudio,AutoStoryAudioOutput,AutoStoryPCM,AutoStoryProcessTap,AutoStoryWaveRecording,AutoStoryTrigger,StoryAdvanceTiming}.swift \
        "$project_dir"/App/{StorySynopsisController,StorySynopsisRecognizer,StorySynopsisOverlay}.swift \
        "$project_dir/Tests/ControllerReplyChecks.swift" -o "$reply_tests/ControllerReplyChecks"
    "$reply_tests/ControllerReplyChecks"
    if [[ "${1:-}" == "--controller-replies" ]]; then exit 0; fi
fi

# 复用应用内的名称识别模型和名单，独立检查手柄提示，不向游戏发送输入。
xcrun swiftc -parse-as-library -swift-version 6 -O -target arm64-apple-macosx14.0 \
    "$project_dir"/App/{PickPrompt,ControllerPickVision,ControllerPickTracker,PickNameFilter,PickNameRules,PickPromptRecognizer,ItemNameRecognizer,StoryTextRecognition,PickFramePixels,PickOCREngine}.swift \
    "$project_dir/Tests/ControllerPickVisionChecks.swift" -o "$project_dir/bin/ControllerPickVisionChecks"
"$project_dir/bin/ControllerPickVisionChecks" "$resources"
if [[ "${1:-}" == "--controller-pick" ]]; then exit 0; fi

xcrun swiftc -parse-as-library -swift-version 6 -O -target arm64-apple-macosx14.0 \
    "$project_dir/App/PickOCREngine.swift" "$project_dir/App/PickPrompt.swift" "$project_dir/App/PickPromptRecognizer.swift" "$project_dir/App/PickFrameRunner.swift" \
    "$project_dir/App/ControllerPickVision.swift" \
    "$project_dir/App/PickFrameStream.swift" "$project_dir/App/PickFramePixels.swift" "$project_dir/App/PlayCoverGame.swift" \
    "$project_dir/App/PickNameFilter.swift" "$project_dir/App/PickNameRules.swift" "$project_dir/App/ItemNameRecognizer.swift" "$project_dir/App/StoryTextRecognition.swift" \
    "$project_dir/App/MusicNoteDetector.swift" "$project_dir/App/MusicPlayMarker.swift" \
    "$project_dir/App/MusicAlbumEntry.swift" "$project_dir/App/MusicAlbumSettings.swift" \
    "$project_dir/App/MapTextReader.swift" "$project_dir/App/MapTeleportInterface.swift" \
    "$project_dir/App/AutoEatTrigger.swift" "$project_dir/Tests/AutoEatChecks.swift" \
    "$project_dir/Tests/RecognitionBenchmark.swift" -o "$project_dir/bin/RecognitionBenchmark"
"$project_dir/bin/RecognitionBenchmark" "$resources"

xcrun swiftc -parse-as-library -swift-version 6 -O -target arm64-apple-macosx14.0 \
    "$project_dir/App/MapRoute.swift" "$project_dir/App/MapRouteValue.swift" "$project_dir/App/MapRoutePoint.swift" \
    "$project_dir/App/MapRouteScene.swift" "$project_dir/App/MapRouteError.swift" \
    "$project_dir/App/MapScreenBounds.swift" "$project_dir/App/MapPlayerPosition.swift" \
    "$project_dir/App/MapCaptureContent.swift" "$project_dir/App/MapCombatCommands.swift" \
    "$project_dir/App/MapMaskAPI.swift" "$project_dir/App/MapMaskProjection.swift" "$project_dir/App/MapTeleportCatalog.swift" \
    "$project_dir/Tests/MapRouteChecks.swift" -o "$project_dir/bin/MapRouteChecks"
"$project_dir/bin/MapRouteChecks" \
    "$project_dir/../BetterGenshinImpact/GameTask/AutoBoss/Assets/Pathing/爆炎树前往.json" \
    "$resources/BetterFI.MapScript"
