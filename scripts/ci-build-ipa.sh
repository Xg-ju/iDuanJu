#!/usr/bin/env bash
# CI: unsigned IPA with the 抖音/人人视频 core linked in, published to a Release.
#   GH_TOKEN=... bash scripts/ci-build-ipa.sh
set -euo pipefail
cd "$(dirname "$0")/.."

command -v xcodegen >/dev/null 2>&1 || brew install xcodegen
sdk="$(xcrun --sdk iphoneos --show-sdk-version)"
echo "iphoneos SDK $sdk"

python3 scripts/link-core-framework.py
if [[ -d Frameworks/MyDouyinCore.xcframework ]]; then
	echo "core slices: $(/usr/libexec/PlistBuddy -c 'Print AvailableLibraries' Frameworks/MyDouyinCore.xcframework/Info.plist 2>/dev/null | wc -l | tr -d ' ')"
fi

OUT="${RUNNER_TEMP:-$(mktemp -d)}/dist"
STV_RUN_TESTS=0 STV_BUILD_SIMULATOR=0 bash scripts/package.sh "$OUT"

ipa="$(ls "$OUT"/*.ipa | head -1)"
asset="$(basename "$ipa")"
ver="$(awk -F'"' '/MARKETING_VERSION/{print $2; exit}' project.yml)"
build="$(awk -F'"' '/CURRENT_PROJECT_VERSION/{print $2; exit}' project.yml)"

# 标签按「版本 + build」固定：同一次构建重复 dispatch 只覆盖同一个 Release，
# 不会像以前那样一个包挂出好几个 Release（b38 三份、b48 两份都是时间戳标签造成的）。
tag="aidenk-${ver}b${build}"
title="AidenK ${ver} 更新"

# Release 说明直接从 CHANGELOG.md 里抓同名小节，保证 GitHub 上的更新内容和仓库里一致。
notes="$(mktemp)"
# 按 build 号匹配小节（版本号每次发布会上移，build 号才是唯一锚点）。
awk -v key="(build ${build})" -v ver="$ver" '
	inside && /^## / { exit }
	/^## / && index($0, key) { inside = 1; print "**AidenK " ver " 更新**"; print ""; next }
	inside { print }
' CHANGELOG.md > "$notes"
if ! grep -q '[^[:space:]]' "$notes"; then
	echo "warning: CHANGELOG.md 里没有 (build ${build}) 小节，使用提交信息代替"
	{
		echo "**${ver} 更新**"
		echo
		git log --no-merges --pretty='- %s' -12 | sed 's/- Merge.*//'
	} > "$notes"
fi

if gh release view "$tag" >/dev/null 2>&1; then
	echo "release $tag exists, replacing asset and notes"
	gh release upload "$tag" "$ipa" --clobber
	gh release edit "$tag" --title "$title" --notes-file "$notes"
else
	gh release create "$tag" "$ipa" --title "$title" --notes-file "$notes"
fi

# 旧的时间戳标签里如果有同名资产，删掉重复的，只留这次发布的。
for stale in $(gh release list --limit 60 --json tagName,assets \
	--jq ".[] | select(.assets[].name == \"$asset\") | .tagName" 2>/dev/null || true); do
	[[ "$stale" == "$tag" ]] && continue
	echo "pruning duplicate release $stale ($asset)"
	gh release delete "$stale" --yes --cleanup-tag || true
done

rm -f "$notes"
echo "released $tag"
