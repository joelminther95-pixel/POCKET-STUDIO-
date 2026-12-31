"""Portable control only. No AVFoundation. Optional local camera file never leaves this process."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile


def ff(*args):
    subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-xerror", *args], check=True)


def tracks(path):
    data = json.loads(subprocess.check_output(
        ["ffprobe", "-v", "error", "-show_streams", "-of", "json", path]))
    return [next(t for t in data["streams"] if t["codec_type"] == kind)
            for kind in ("video", "audio")]


with tempfile.TemporaryDirectory() as work:
    for encoder, tag, rotation, width, height in [
            ("libx264", "avc1", 90, 1080, 1920), ("libx265", "hvc1", 0, 1920, 1080)]:
        options = ["-c:v", encoder, "-threads", "4", "-preset", "ultrafast", "-tag:v", tag]
        if tag == "hvc1":
            options += ["-x265-params", "pools=none:frame-threads=2:log-level=error"]
        if len(sys.argv) > 1:
            source = Path(sys.argv[1])
        else:
            raw = Path(work) / (tag + "-raw.mov")
            source = Path(work) / (tag + ".mov")
            ff("-f", "lavfi", "-i", "testsrc2=size=640x360:rate=30000/1001:duration=82",
               "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=44100:duration=82",
               *options, "-c:a", "aac", raw)
            ff("-display_rotation:v:0", str(rotation), "-i", raw, "-c", "copy", source)
            if rotation:
                assert any(s.get("rotation") == rotation for s in tracks(source)[0]["side_data_list"])
        video, audio = tracks(source)
        duration = float(video["duration"])
        assert duration >= 80
        print("Input", video["codec_name"], duration, audio["codec_name"],
              [s.get("rotation") for s in video.get("side_data_list", [])], flush=True)
        target = Path(work) / (tag + ".mp4")
        ff("-i", source, "-map", "0:v:0", "-map", "0:a:0", "-vf",
           f"scale={width}:{height}:force_original_aspect_ratio=increase,crop={width}:{height},setsar=1,fps=30,format=yuv420p",
           *options, "-c:a", "aac", "-ar", "48000", "-ac", "2", target)
        v, a = tracks(target)
        assert v["codec_tag_string"] == tag and a["codec_name"] == "aac"
        assert (v["width"], v["height"], v["avg_frame_rate"]) == (width, height, "30/1")
        assert abs(float(v["duration"]) - duration) < .1
        assert abs(float(a["duration"]) - float(audio["duration"])) < .1
        ff("-i", target, "-f", "null", "-")
        print(tag, width, height, "decoded", v["duration"], a["duration"], flush=True)
