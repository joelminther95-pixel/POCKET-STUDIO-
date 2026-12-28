"""Portable integration test of the Swift decision list using a separate FFmpeg renderer."""
import array, json, math, statistics, subprocess, sys, tempfile
from pathlib import Path
root = Path(__file__).resolve().parents[1]
src = root / "Tests/Fixture.mp4"

def run(*cmd):
    return subprocess.check_output(cmd,cwd=root)

def levels(file):
    samples = array.array('f',run('ffmpeg','-v','error','-i',file,'-ac','1','-ar','16000','-f','f32le','-'))
    return [math.sqrt(statistics.fmean(v*v for v in samples[i:i+8000])) for i in range(0,len(samples)-7999,8000)]

with tempfile.TemporaryDirectory() as temp:
    tmp = Path(temp)
    data = tmp / 'levels'
    data.write_text('\n'.join(map(str,levels(src))))
    run(sys.argv[1] if len(sys.argv)>1 else 'swiftc','App/Timeline.swift','Checks/main.swift','-o',tmp/'check')
    log = run(tmp/'check',data).decode()
    print(log)
    cuts = [line.split()[1:] for line in log.splitlines() if line.startswith('CUT')]
    assert len(cuts)==2
    duration = sum(float(b)-float(a) for a,b in cuts)
    assert 4<duration<5
    filters = ''.join(f'[0:v]trim={a}:{b},setpts=PTS-STARTPTS[v{i}];[0:a]atrim={a}:{b},asetpts=PTS-STARTPTS[a{i}];' for i,(a,b) in enumerate(cuts))
    for w,h in [(720,1280),(1280,720),(720,720)]:
        path = tmp / f'{w}x{h}.mp4'
        graph = filters+f'[v0][a0][v1][a1]concat=n=2:v=1:a=1[v][audio];[v]scale={w}:{h}:force_original_aspect_ratio=increase,crop={w}:{h},setsar=1[video]'
        run('ffmpeg','-v','error','-i',src,'-filter_complex',graph,'-map','[video]','-map','[audio]','-c:v','libx264','-preset','ultrafast','-c:a','aac',path)
        result = json.loads(run('ffprobe','-v','error','-show_streams','-of','json',path))
        video,audio = result['streams']
        assert video['codec_name']=='h264' and audio['codec_name']=='aac'
        assert (video['width'],video['height'])==(w,h)
        assert abs(float(video['duration'])-duration)<0.06 and abs(float(audio['duration'])-duration)<0.06
        run('ffmpeg','-v','error','-xerror','-i',path,'-f','null','-')
        assert min(levels(path))>0.01
        print(path.name,'H.264 + AAC, decoded, signal present',video['duration'])
