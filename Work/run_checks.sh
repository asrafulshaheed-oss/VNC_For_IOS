#!/usr/bin/env bash
# Build the IPA and run every check. Exits non-zero on the first failure, so it
# can be used as a handover gate: ./Work/run_checks.sh
set -euo pipefail
cd "$(dirname "$0")/.."

echo "==> build"
(cd Our_version/Source_code/ios && ./build.sh)

echo "==> packaged IPA"
python3 Work/verify_ipa.py

echo "==> python <-> objc contract"
python3 Work/check_contract.py

echo "==> controller <-> agent protocol"
python3 Work/test_ios_agent.py

echo
echo "all checks passed"
