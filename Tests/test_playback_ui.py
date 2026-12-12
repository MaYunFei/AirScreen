import os, contextlib, functools, hashlib, http.server, pathlib, subprocess, sys, tempfile, threading
from test_airplay_video import VideoOrigin
binary=pathlib.Path(sys.argv[1]).resolve()/'Contents/MacOS/AirSreen'
with tempfile.TemporaryDirectory() as temp:
    root=pathlib.Path(temp)
    for name,color in [('clip.mp4','blue'),('other.mp4','red')]:
        subprocess.run(['ffmpeg','-v','error','-f','lavfi','-i',f'color=c={color}:s=256x144:r=12','-f','lavfi','-i','sine=f=660','-t','90','-c:v','libx264','-g','12','-c:a','aac','-movflags','+faststart',str(root/name)],check=True)
    subprocess.run(['ffmpeg','-v','error','-i',str(root/'clip.mp4'),'-c','copy','-hls_time','1','-hls_list_size','0',str(root/'vod.m3u8')],check=True)
    (root/'live.m3u8').write_text((root/'vod.m3u8').read_text().replace('#EXT-X-ENDLIST',''))
    server=http.server.ThreadingHTTPServer(('127.0.0.1',0),functools.partial(VideoOrigin,directory=root))
    threading.Thread(target=server.serve_forever,daemon=True).start()
    try:
        result=root/'saved.mp4'
        subprocess.run((["xcrun","lldb","--batch","-o","breakpoint set -n objc_exception_throw","-o","run","-o","thread backtrace all","--"] if os.environ.get("AIRSREEN_DEBUG_UI") else []) + [str(binary),f'http://127.0.0.1:{server.server_port}',str(result),'-AppleLanguages',f'({os.environ.get("AIRSCREEN_TEST_LANGUAGE","zh-Hans")})']+(['--preview'] if '--preview' in sys.argv else []),check=True,timeout=100)
        if os.environ.get('AIRSCREEN_TEST_TIMELINE_ONLY'): sys.exit(0)
        assert hashlib.sha256(result.read_bytes()).digest()==hashlib.sha256((root/'clip.mp4').read_bytes()).digest()
        assert result.read_bytes()!=(root/'other.mp4').read_bytes()
        print('PASS save button saved the original item despite a subsequent cast')
    finally: server.shutdown(); server.server_close()
