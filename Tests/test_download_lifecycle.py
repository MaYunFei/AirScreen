import pathlib, subprocess, tempfile, http.server, functools, threading, time, hashlib, sys
binary,remuxer=map(lambda p:str(pathlib.Path(p).resolve()),sys.argv[1:3])
class Origin(http.server.SimpleHTTPRequestHandler):
 def log_message(self,*args):pass
 def do_GET(self):
  if self.path=='/slow.mp4':
   data=(pathlib.Path(self.directory)/'clip.mp4').read_bytes()
   self.send_response(206 if 'Range' in self.headers else 200)
   self.send_header('Content-Length',str(len(data)));self.end_headers()
   if 'Range' in self.headers:self.wfile.write(data);return
   try:
    for i in range(0,len(data),1024):self.wfile.write(data[i:i+1024]);self.wfile.flush();time.sleep(.04)
   except (BrokenPipeError,ConnectionResetError):pass
  else:super().do_GET()
with tempfile.TemporaryDirectory() as directory:
 root=pathlib.Path(directory)
 subprocess.run(['ffmpeg','-v','error','-f','lavfi','-i','testsrc2=s=320x180:r=24','-f','lavfi','-i','sine=f=440','-t','4','-c:v','libx264','-preset','ultrafast','-g','24','-c:a','aac','-movflags','+faststart',str(root/'clip.mp4')],check=True)
 subprocess.run(['ffmpeg','-v','error','-i',str(root/'clip.mp4'),'-c','copy','-hls_time','1','-hls_list_size','0',str(root/'vod.m3u8')],check=True)
 server=http.server.ThreadingHTTPServer(('127.0.0.1',0),functools.partial(Origin,directory=root));threading.Thread(target=server.serve_forever,daemon=True).start()
 base=f'http://127.0.0.1:{server.server_port}'
 try:
  for source,mode in [('slow.mp4','transfer'),('vod.m3u8','before'),('slow.mp4','cancel-paused'),('clip.mp4','process-cancel')]:
   target=root/(mode+'.mp4')
   if mode=='cancel-paused':target.write_bytes(b'preserve existing file')
   subprocess.run([binary,base+'/'+source,str(target),remuxer,mode],check=True,timeout=45)
   if mode=='transfer':assert target.read_bytes()==(root/'clip.mp4').read_bytes()
   if mode=='before':subprocess.run(['ffmpeg','-v','error','-i',str(target),'-f','null','-'],check=True)
   if mode=='cancel-paused':assert target.read_bytes()==b'preserve existing file'
   assert not list(root.glob('.airsreen-*'))
  print('PASS paused download continuity, HLS, cancel cleanup, destination protection and suspended process cancellation')
 finally:server.shutdown();server.server_close()
