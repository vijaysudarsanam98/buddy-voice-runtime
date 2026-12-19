#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/clip
base=https://huggingface.co/veszelovszki/cmdr-clip-vit-b32-coreml/resolve/d75098e638ead36ef9bf1a86ec866aae1f066ea0
for kind in text image; do
  file=clip-$kind.mlpackage.zip
  if ! unzip -tq ".build/clip/$file" >/dev/null 2>&1; then
    curl -fSL --retry 2 -C - "$base/$file" -o ".build/clip/$file"
  fi
  expected=b3e3a3fe9a2268a05ea0d9e97f60e3a905d07f83a51678a467b03a629f77b237
  if [[ "$kind" == text ]]; then expected=d48091c587b32033920870dfb9db3d30866162e46f3e69d07e79df1a99e5d7d3; fi
  echo "$expected  .build/clip/$file" | shasum -a 256 -c -
  unzip -qo ".build/clip/$file" -d .build/clip
done
xcrun coremlcompiler compile .build/clip/clip-text.mlpackage .build/clip
swift -module-cache-path .build/modules scripts/scene-prompts.swift .build/clip/clip-text.mlmodelc ios/OpticalModels/prompts.json
xcrun coremlcompiler compile .build/clip/clip-image.mlpackage ios/OpticalModels
