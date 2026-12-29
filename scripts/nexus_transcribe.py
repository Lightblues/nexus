"""Offline Nexus transcript worker. Read finalized segments, never the listening mix."""
import json
import math
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

os.environ.update(HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1", HF_HUB_DISABLE_TELEMETRY="1")
import numpy as np

RATE = 16000
MODEL = "Qwen3-ASR-1.7B-4bit"
LABEL = {"mic": "麦克风", "remote": "应用音频", "import": "导入文件"}
SILENT = "全程静音，未转写"
EMPTY = "没有检测到清晰语音"


def decode(path, ffmpeg, seek=()):
    data = subprocess.check_output([
        ffmpeg, "-nostdin", "-v", "error", "-protocol_whitelist", "file",
        *seek, "-f", "mov", "-i", str(path), "-ac", "1", "-ar", str(RATE), "-f", "f32le", "-"
    ], timeout=120)
    samples = np.frombuffer(data, dtype="<f4")
    if not samples.size or not np.isfinite(samples).all():
        raise ValueError("Invalid audio")
    return samples


def windows(folder, parts, ffmpeg):
    # Keep adjacent 30s segments together. Never close a missing interval by concatenation.
    if len(parts) == 1 and parts[0]["role"] == "import":
        path = folder / "review.m4a"
        duration = parts[0]["end"]
        if path.is_symlink() or not 0 < duration <= 86400:
            raise ValueError("Invalid import")
        for offset in range(0, math.ceil(duration), 120):
            if duration - offset < 0.01:
                break
            yield offset, decode(path, ffmpeg, ("-ss", str(offset), "-t", "120"))
        return
    buffers = []
    start = end = 0
    for part in sorted(parts, key=lambda p: p["start"]):
        path = folder / part["name"]
        duration = part["end"] - part["start"]
        if (not re.fullmatch(r"(mic|remote)-[0-9]+\.m4a", part["name"])
                or path.is_symlink() or not 0 < duration < 180 or not math.isfinite(part["start"])):
            raise ValueError("Invalid segment")
        if buffers and (abs(part["start"] - end) > 0.01 or part["end"] - start > 125):
            yield start, np.concatenate(buffers)
            buffers = []
        if not buffers:
            start = part["start"]
        end = part["end"]
        buffers.append(decode(path, ffmpeg)[:round(duration * RATE)])
    if buffers:
        yield start, np.concatenate(buffers)


def groups(intervals):
    result = []
    for v in intervals:
        a, b = v["start"], v["end"]
        if result and a - result[-1][1] < 1.5 and b - result[-1][0] <= 22:
            result[-1][1] = b
        else:
            result.append([a, b])
    return result


class Recognizer:
    def __init__(self, runtime):
        self.runtime = runtime
        self.model = self.detector = None

    def speech(self, audio):
        import torch
        from silero_vad import get_speech_timestamps, load_silero_vad
        if self.detector is None:
            torch.set_num_threads(1)
            self.detector = load_silero_vad(onnx=True)
        intervals = get_speech_timestamps(
            torch.from_numpy(audio), self.detector, threshold=0.5, sampling_rate=RATE,
            max_speech_duration_s=22, min_speech_duration_ms=250, min_silence_duration_ms=400,
            speech_pad_ms=100, return_seconds=True, time_resolution=3)
        return groups(intervals)

    def text(self, clip):
        if self.model is None:
            from mlx_audio.stt.utils import load_model
            self.model = load_model(str(self.runtime / MODEL))
        seconds = len(clip) / RATE
        signal = clip * (0.85 / max(0.05, np.max(np.abs(clip))))
        output = self.model.generate(signal, language="Chinese", temperature=0,
                                     max_tokens=int(24 + seconds * 14), verbose=False)
        return clean(output.text, seconds)


def clean(text, seconds):
    text = " ".join(text.split())
    if len(text) > 12 + 18 * seconds or re.search(r"(.{1,12})\1{5,}", text):
        return "〔疑似重复或过长，请回听〕"
    return text


def transcribe(folder, manifest, engine, ffmpeg):
    if manifest.get("version") != 1 or manifest["state"] not in ("finished", "partial"):
        raise ValueError("Recording is not finalized")
    origin = min((p["start"] for p in manifest["parts"]), default=0)
    rows, status = [], {}
    roles = ("import",) if manifest.get("bundle") == "Imported" else ("mic",) if manifest.get("bundle") == "Voice" else ("mic", "remote")
    for role in roles:
        parts = [p for p in manifest["parts"] if p["role"] == role]
        status[role] = SILENT if parts else "没有录到此轨"
        count = 0
        try:
            for start, samples in windows(folder, parts, ffmpeg):
                peak = float(np.max(np.abs(samples)))
                if peak == 0:
                    continue
                if status[role] == SILENT:
                    status[role] = EMPTY
                normalized = samples * (0.89 / max(0.05, peak))
                for a, b in engine.speech(normalized):
                    clip = samples[max(0, round((a - 0.25) * RATE)):round((b + 0.25) * RATE)]
                    text = engine.text(clip)
                    if text:
                        rows.append(dict(role=role, start=round(start - origin + a, 3),
                                         end=round(start - origin + b, 3), text=text))
                        count += 1
            if count:
                status[role] = f"{count} 段"
        except subprocess.SubprocessError:
            status[role] = "音频解码失败，请检查原始文件"
    return dict(model=MODEL, state=manifest["state"], tracks=status,
                segments=sorted(rows, key=lambda x: x["start"]))


def stamp(seconds):
    t = int(seconds)
    return f"{t//3600:02}:{t//60%60:02}:{t%60:02}"


def markdown(result):
    lines = ["# 会议转写", "", "本地自动识别 · 时间相对录音起点 · 按音轨标注，未区分发言人", ""]
    if result["state"] == "partial":
        lines.extend(["**录音不完整，部分内容可能缺失。**", ""])
    for role, status in result["tracks"].items():
        lines.append(f"- {LABEL[role]}　{status}")
    lines.append("")
    for row in result["segments"]:
        text = re.sub(r"([\\<>!*_\[\]`])", r"\\\1", row["text"])
        lines.extend([f'**{stamp(row["start"])} · {LABEL[row["role"]]}**　{text}', ""])
    return "\n".join(lines)


def atomic(path, value):
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent, delete=False) as f:
        f.write(value)
    os.replace(f.name, path)


if __name__ == "__main__":
    os.umask(0o077)
    folder, runtime, ffmpeg = map(Path, sys.argv[1:])
    manifest = json.loads((folder / "manifest.json").read_text())
    result = transcribe(folder, manifest, Recognizer(runtime), ffmpeg)
    atomic(folder / "transcript.json", json.dumps(result, ensure_ascii=False, indent=2))
    atomic(folder / "transcript.md", markdown(result))
