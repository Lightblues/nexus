#!/bin/bash
# Install into a dedicated directory, never replace the user's evaluation environment.
set -euo pipefail
umask 077
export PATH="/opt/homebrew/bin:$HOME/.local/bin:/usr/bin:/bin"
[[ "$(uname -m)" == arm64 ]] || { echo "Apple Silicon required"; exit 1; }
case "$1" in
summary)
  model=Qwen3-4B-Instruct-2507-4bit
  rev=50d427756c6b1b2fe0c0a10f67fbda1fc8e82c1b
  sha=2a73c6c248601ab904e035548abd8e6abb65ea27dcb5f342fb0a8910eb44173f
  extra="added_tokens.json chat_template.jinja special_tokens_map.json tokenizer.json"
  packages="mlx-lm==0.32.2"
  ;;
asr)
  model=Qwen3-ASR-1.7B-4bit
  rev=78a389c776a5483b2d0d4ea5494e11012e0d6159
  sha=9848eaf7a5c1589c671b35035ac27b72e248dd0c604eacae547e7e403d29db45
  extra="chat_template.json preprocessor_config.json"
  packages="mlx-audio==0.6.13 onnxruntime==1.32.0 silero-vad==6.3"
  if [[ ! -x /opt/homebrew/bin/ffmpeg ]]; then brew install ffmpeg; fi
  ;;
*) exit 2 ;;
esac
command -v uv >/dev/null || brew install uv
mkdir -p "$2/$model"
cd "$2"
[[ -x .venv/bin/python ]] || uv venv --python 3.12 .venv
uv pip install --python .venv/bin/python $packages
for file in config.json generation_config.json merges.txt model.safetensors.index.json tokenizer_config.json vocab.json $extra model.safetensors; do
  dest="$model/$file"
  if [[ $file = model.safetensors && -f "$dest" ]] && echo "$sha  $dest" | shasum -a 256 -c -; then continue; fi
  echo "Downloading $file"
  curl --proto '=https' --proto-redir '=https' -fsSL --retry 3 --connect-timeout 20 --max-time 1800 -o "$dest.part" "https://huggingface.co/mlx-community/$model/resolve/$rev/$file?download=true"
  if [[ $file = model.safetensors ]]; then echo "$sha  $dest.part" | shasum -a 256 -c -; fi
  mv "$dest.part" "$dest"
done
export HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1
if [[ $1 = asr ]]; then
  .venv/bin/python -I -c 'import sys; from mlx_audio.stt.utils import load_model; from silero_vad import load_silero_vad; load_silero_vad(onnx=True); load_model(sys.argv[1])' "$PWD/$model"
else
  .venv/bin/python -I -c 'import sys; from mlx_lm import load; load(sys.argv[1])' "$PWD/$model"
fi
touch ready
