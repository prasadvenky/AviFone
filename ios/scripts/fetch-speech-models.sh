#!/bin/bash
# Downloads the speech models that ship inside the app and verifies them against pinned
# SHA-256 hashes. Files are kept in ios/.speech-models/, so only the first run needs internet.
# Xcode runs this in a build phase, with the app's resource folder as the argument.
#
#   scripts/fetch-speech-models.sh             download (or check) only
#   scripts/fetch-speech-models.sh DIRECTORY   also copy them to DIRECTORY/models
set -euo pipefail

cache="$(cd "$(dirname "$0")/.." && pwd)/.speech-models"
models="$cache/models"
release="https://github.com/k2-fsa/sherpa-onnx/releases/download"

# Same files as speechPins in android/app/build.gradle.kts. Change a URL and its hash together.
moonshine="sherpa-onnx-moonshine-tiny-en-quantized-2026-02-27.tar.bz2"
moonshine_sha="9ec31b342d8fa3240c3b81b8f82e1cf7e3ac467c93ca5a999b741d5887164f8d"
vad="silero_vad.onnx"
vad_sha="9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6"
speakernet="nemo_en_speakerverification_speakernet.onnx"
speakernet_sha="d204dc8aac0014b8543f05fc8e310510c7022bc65b6452c203ec205ef7a66b23"

matches() { [ -f "$1" ] && echo "$2  $1" | shasum -a 256 --check --status; }

# obtain URL SHA256: leaves the verified file in the cache.
obtain() {
    local file="$cache/${1##*/}"
    if matches "$file" "$2"; then return; fi
    echo "Downloading ${1##*/}"
    curl --fail --location --silent --show-error --output "$file.part" "$1"
    if ! matches "$file.part" "$2"; then
        rm -f "$file.part"
        echo "error: ${1##*/} doesn't match its pinned checksum" >&2
        exit 1
    fi
    mv "$file.part" "$file"
}

# The stamp records the pins that `models` was built from, so later builds can skip the hashing.
pins="$moonshine_sha $vad_sha $speakernet_sha"
stamp="$cache/stamp"
if [ "$(cat "$stamp" 2>/dev/null)" != "$pins" ]; then
    mkdir -p "$cache"
    obtain "$release/asr-models/$moonshine" "$moonshine_sha"
    obtain "$release/asr-models/$vad" "$vad_sha"
    # The misspelling is upstream's.
    obtain "$release/speaker-recongition-models/$speakernet" "$speakernet_sha"

    rm -rf "$models"
    mkdir -p "$models/moonshine"
    tar -xjf "$cache/$moonshine" -C "$models/moonshine" --strip-components 1 \
        --include '*/encoder_model.ort' --include '*/decoder_model_merged.ort' \
        --include '*/tokens.txt' --include '*/LICENSE'
    cp "$cache/$vad" "$cache/$speakernet" "$models/"
    echo "$pins" > "$stamp"
fi

if [ $# -gt 0 ]; then
    mkdir -p "$1"
    rsync -a --delete "$models" "$1/"
fi
