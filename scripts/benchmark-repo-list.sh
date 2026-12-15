#!/usr/bin/env bash
# PERF-02 共用稳定工具链和卡片源码。实验进程不链接登录、同步或数据库服务。
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib/debug-build-environment.sh
starcat_select_stable_xcode
umask 077
output="$PWD/build/repo-list-lab${LAB_SUFFIX:-}"
mkdir -p "$output"

# 保留同一份卡片值类型，裁掉只在正式应用里使用的网络、数据库转换扩展。
sed '/^extension Repo {/,$d' Starcat/Shared/Models/RepoCardViewData.swift > "$output/CardModel.swift"
if [[ ! -f "$output/Assets.car" ]]; then
  mkdir -p "$output/Fixtures.xcassets"
  cp -R Starcat/Resources/Assets.xcassets/BusinessIcons/BusinessForkCount.imageset "$output/Fixtures.xcassets/"
  xcrun actool --platform macosx --minimum-deployment-target 15.0 --compile "$output" "$output/Fixtures.xcassets"
fi
components=Starcat/Shared/Components
# 对照组继续使用迁移前的 SwiftUI 视口实现，P 直接编译正式表格宿主。
{
  printf 'import AppKit\nimport SwiftUI\n\n'
  git show "7cb17d4a:$components/RepoCardListViewport.swift" \
    | sed -n '/^\/\/\/ 行以稳定 ID 注册几何位置/,$p' \
    | sed 's/RepoCardViewport/BaselineRepoCardViewport/g'
} > "$output/BaselineRepoCardViewport.swift"
sources=(
  "$output/"{CardModel,BaselineRepoCardViewport}.swift Starcat/Core/Settings/{InterfaceScale,StarcatTypography}.swift
  "$components"/{UnifiedRepoRow,RepoRowComponents,RepoRowSurface,BusinessIcon}.swift
  "$components"/{RepoCardTable,RepoCardListViewport,AutomaticListPagination,ListRowRevealModifier,ListInteractionEnvironment}.swift
  "$components"/DetailStats/StatSemanticColor.swift scripts/benchmarks/RepoList/*.swift
)
compiler=(xcrun --sdk macosx swiftc -swift-version 6 -target "$(uname -m)-apple-macos15.0" -sdk "$(xcrun --sdk macosx --show-sdk-path)")
if [[ "${LAB_CHECK:-0}" = 1 ]]; then
  "${compiler[@]}" -typecheck "${sources[@]}"
else
  "${compiler[@]}" -O -g -whole-module-optimization -module-cache-path "$output/modules" \
    -emit-module-path "$output/StarcatListLab.swiftmodule" -emit-executable "${sources[@]}" -o "$output/StarcatListLab"
  cp Starcat/Resources/Assets.xcassets/BusinessIcons/BusinessForkCount.imageset/fork-count.svg "$output/"
  shasum -a 256 "$output/StarcatListLab"
fi
