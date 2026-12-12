"""Exercise the shipping Swift downloader and bundled remuxer against controlled HTTP media."""
import functools, hashlib, http.server, json, pathlib, subprocess, sys, tempfile, threading, time, os
binary, remuxer = [str(pathlib.Path(p).resolve()) for p in sys.argv[1:3]]
class Origin(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *_): pass
    def do_GET(self):
        if self.headers.get('Accept') != '*/*' or not self.headers.get('User-Agent','').startswith('Mozilla/5.0'):
            self.send_error(403); return
        if self.path == '/slow.mp4':
            data=(pathlib.Path(self.directory)/'clip.mp4').read_bytes()
            if 'Range' in self.headers:
                self.send_response(206); self.send_header('Content-Length',str(len(data))); self.end_headers(); self.wfile.write(data); return
            self.send_response(200); self.send_header('Content-Length',str(len(data))); self.end_headers()
            try:
                for i in range(0,len(data),128): self.wfile.write(data[i:i+128]); self.wfile.flush(); time.sleep(.02)
            except (BrokenPipeError,ConnectionResetError): pass
        else: super().do_GET()
with tempfile.TemporaryDirectory() as temp:
    root = pathlib.Path(temp)
    def run(*args): subprocess.run(args, cwd=root, check=True, stdout=subprocess.DEVNULL)
    run('ffmpeg','-v','error','-f','lavfi','-i','testsrc2=s=160x90:r=12','-f','lavfi','-i','sine=f=660','-t','4','-c:v','libx264','-g','12','-c:a','aac','-movflags','+faststart','clip.mp4')
    run('ffmpeg','-v','error','-i','clip.mp4','-c','copy','-hls_time','1','-hls_list_size','0','vod.m3u8')
    run('ffmpeg','-v','error','-i','clip.mp4','-an','-c:v','copy','-hls_time','1','-hls_list_size','0','video.m3u8')
    run('ffmpeg','-v','error','-i','clip.mp4','-vn','-c:a','copy','-hls_time','1','-hls_list_size','0','audio.m3u8')
    run('ffmpeg','-v','error','-i','clip.mp4','-c','copy','-hls_time','1','-hls_list_size','0','-hls_segment_type','fmp4','fragmented.m3u8')
    (root/'key.bin').write_bytes(os.urandom(16))
    (root/'key-info').write_text('key.bin\n'+str(root/'key.bin')+'\n')
    run('ffmpeg','-v','error','-i','clip.mp4','-c','copy','-hls_time','1','-hls_list_size','0','-hls_key_info_file',str(root/'key-info'),'encrypted.m3u8')
    (root/'wrong-duration.m3u8').write_text((root/'vod.m3u8').read_text().replace('#EXTINF:1.000000,','#EXTINF:10.000000,'))
    (root/'missing-segment.m3u8').write_text((root/'vod.m3u8').read_text().replace('vod0.ts','gone.ts'))
    (root/'master.m3u8').write_text('#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="default",DEFAULT=YES,URI="audio.m3u8?signature=a%2Bb"\n#EXT-X-STREAM-INF:BANDWIDTH=1000000,AUDIO="a"\nvideo.m3u8?signature=x%2By\n')
    (root/'live.m3u8').write_text((root/'vod.m3u8').read_text().replace('#EXT-X-ENDLIST',''))
    (root/'drm.m3u8').write_text((root/'vod.m3u8').read_text().replace('#EXTM3U','#EXTM3U\n#EXT-X-KEY:METHOD=SAMPLE-AES,URI="skd://test",KEYFORMAT="com.apple.streamingkeydelivery"'))
    (root/'cycle.m3u8').write_text('#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\ncycle.m3u8\n')
    (root/'bad.m3u8').write_text('#EXTM3U\n#EXTINF:4,\nfile:///etc/passwd\n#EXT-X-ENDLIST\n')
    server = http.server.ThreadingHTTPServer(('127.0.0.1',0),functools.partial(Origin,directory=root))
    thread = threading.Thread(target=server.serve_forever,daemon=True); thread.start()
    base = f'http://127.0.0.1:{server.server_port}/'
    try:
        for source,name in [('clip.mp4','direct'),('vod.m3u8','hls'),('master.m3u8','separate-audio'),('fragmented.m3u8','fragmented'),('encrypted.m3u8','encrypted')]:
            out = root/(name+'.mp4')
            subprocess.run([binary,base+source,str(out),remuxer],check=True,timeout=60)
            info = json.loads(subprocess.check_output(['ffprobe','-v','error','-show_streams','-show_format','-of','json',str(out)]))
            assert {s['codec_type'] for s in info['streams']} == {'video','audio'},info
            assert float(info['format']['duration']) >= 3.9,info
            run('ffmpeg','-v','error','-i',str(out),'-f','null','-')
            if name == 'direct': assert hashlib.sha256(out.read_bytes()).digest() == hashlib.sha256((root/'clip.mp4').read_bytes()).digest()
        for source in ['live.m3u8','drm.m3u8','cycle.m3u8','bad.m3u8','missing.mp4']:
            out=root/'rejected.mp4'
            subprocess.run([binary,base+source,str(out),remuxer,'--reject'],check=True,timeout=40)
            assert not out.exists()
        for source,flag in [('wrong-duration.m3u8','--save-fail'),('missing-segment.m3u8','--save-fail'),('slow.mp4','--cancel')]:
            out=root/'existing.mp4'; out.write_bytes(b'existing destination must survive')
            subprocess.run([binary,base+source,str(out),remuxer,flag],check=True,timeout=40)
            assert out.read_bytes()==b'existing destination must survive'
        assert not list(root.glob('.airsreen-*'))
        print('PASS MP4 byte preservation, HLS tracks/duration/decode, separate audio, live/DRM/cycle/unsafe URL rejection, temporary cleanup')
    finally: server.shutdown(); server.server_close()
