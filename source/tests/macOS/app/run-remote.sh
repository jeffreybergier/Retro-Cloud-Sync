#!/bin/bash

set -euo pipefail

test_host="${TEST_HOST:-x4-vm}"
build_root="${BUILD_ROOT:?BUILD_ROOT is required}"
run_name="RetroCloudSync-app-Tests-$(date +%Y%m%d-%H%M%S)-$$"
remote_relative="Desktop/${run_name}"

ssh "${test_host}" "mkdir -p '${remote_relative}/screenshots'"
scp -O -r "${build_root}/macOS/release/rCloud/rCloud.app" \
  "${test_host}:${remote_relative}/"
scp -O "${build_root}/tests/macOS/app/release/RetroCloudAppGUITests" \
  "${test_host}:${remote_relative}/"

scp -O "${PROJECT_ROOT:?}/source/tests/macOS/app/Fixture.plist" "${test_host}:${remote_relative}/"

echo "--- Running app tests on ${test_host} ---"
if ssh "${test_host}" \
  "cd '${remote_relative}' && chmod +x RetroCloudAppGUITests && ./RetroCloudAppGUITests --app \"\$HOME/${remote_relative}/rCloud.app\" --screenshots \"\$HOME/${remote_relative}/screenshots\""; then
  echo "app test artifacts: ${test_host}:~/${remote_relative}"
else
  result=$?
  if [ "$result" -eq 77 ]; then
    echo "UI coverage blocked: Accessibility approval is required for ${test_host}:~/${remote_relative}/RetroCloudAppGUITests" >&2
    echo "After approval, rerun the retained command in that directory; no TCC settings were modified." >&2
    exit 77
  fi
  local_artifacts="${build_root}/tests/macOS/app/remote-artifacts/${run_name}"
  mkdir -p "${local_artifacts}"
  scp -O -r "${test_host}:${remote_relative}/screenshots" \
    "${local_artifacts}/" 2>/dev/null || true
  echo "app test failed; screenshots copied to ${local_artifacts}" >&2
  exit 1
fi
