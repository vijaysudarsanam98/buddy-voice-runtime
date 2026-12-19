#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/modules
swiftc -module-cache-path .build/modules ios/Buddy/Memory/*.swift ios/Buddy/Inference/PublicSkill.swift evals/runner/*.swift -o .build/evaluate
.build/evaluate | tee evals/reports/latest.txt
npm --prefix backend test
