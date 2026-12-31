#!/bin/sh
# Install extension + app for the current user.
set -e
cd "$(dirname "$0")"
mkdir -p "$HOME/.omp/agent/extensions" "$HOME/.omp/switchboard/registry"
cp extension/switchboard.ts "$HOME/.omp/agent/extensions/switchboard.ts"
mkdir -p "$HOME/Applications"
rm -rf "$HOME/Applications/OmpSwitchboard.app"
cp -R build/OmpSwitchboard.app "$HOME/Applications/OmpSwitchboard.app"
echo "扩展已装到 ~/.omp/agent/extensions/switchboard.ts"
echo "App 已装到 ~/Applications/OmpSwitchboard.app"
echo "启动: open -g ~/Applications/OmpSwitchboard.app"
