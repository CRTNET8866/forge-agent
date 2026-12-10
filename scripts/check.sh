#!/usr/bin/env bash
# 本地跑一遍 CI 做的事：依赖 → 静态分析 → 单测
# 用法：bash scripts/check.sh
set -euo pipefail
cd "$(dirname "$0")/../app"
flutter pub get
flutter analyze --no-fatal-infos --no-fatal-warnings
flutter test
echo "OK: analyze + test 通过"
