#!/bin/zsh
# 按键宏离线检查。编辑器测试另从现有应用包读取 XAML 和字体资源。
set -eu
cd "${0:A:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/BetterFI-MacroChecks.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
flags=(-parse-as-library -swift-version 6 -target arm64-apple-macosx14.0)
for test in KeyMacroScriptChecks KeyMacroFileChecks KeyMacroStoreChecks KeyMacroExecutorChecks; do
    inputs=(App/{PlayCoverGame,KeyMacroScript}.swift)
    case "$test" in
        KeyMacroFileChecks) inputs+=(App/KeyMacroFile.swift) ;;
        KeyMacroStoreChecks) inputs+=(App/{GameShortcut,KeyMacroFile,KeyMacroStore}.swift) ;;
        KeyMacroExecutorChecks) inputs+=(App/{GameShortcut,KeyMacroFile,KeyMacroStore,KeyMacroExecutor}.swift) ;;
    esac
    xcrun swiftc "$flags[@]" "$inputs[@]" "Tests/$test.swift" -o "$work/$test"
    "$work/$test"
done

# 全部视图参与编译，排除主程序入口。测试不创建主窗口或游戏会话。
if [[ "${1:-}" == --ui ]]; then
    resources="${2:-$HOME/Applications/BetterFI.app}/Contents/Resources/WindowsUI"
    test -f "$resources/View/Pages/MacroSettingsPage.xaml" || { echo "缺少按键宏页面资源" >&2; exit 1; }
    ln -s "${resources:A}" "$work/WindowsUI"
    inputs=(App/*.swift)
    xcrun swiftc -j 4 "$flags[@]" "${(@)inputs:#App/BetterFI.swift}" Tests/KeyMacroEditorChecks.swift -o "$work/KeyMacroEditorChecks"
    "$work/KeyMacroEditorChecks"
fi
