"""Same compatibility cases over DLNA and AirPlay, with a simulated LAN sender."""
import contextlib, functools, http.client, http.server, os, pathlib, re, socket, subprocess, sys, tempfile, threading, time, uuid
import xml.etree.ElementTree as ET
from xml.sax.saxutils import escape
from test_airplay_hls import Session, discover, stop
bundle=pathlib.Path(sys.argv[1]).resolve()
lan=os.environ.get('AIRSREEN_TEST_LAN')
if not lan:
    for interface in ['en0','en1','en2','en3']:
        result=subprocess.run(['ipconfig','getifaddr',interface],capture_output=True,text=True)
        if result.returncode==0 and result.stdout.strip(): lan=result.stdout.strip(); break
assert lan and not lan.startswith('127.'), 'Set AIRSREEN_TEST_LAN to an active physical LAN interface'
seen=[]
active_flv=0
class Origin(http.server.SimpleHTTPRequestHandler):
    def log_message(self,*_): pass
    def do_GET(self):
        seen.append((self.path,self.headers.get('Host'),self.headers.get('Range')))
        if self.headers.get('Host') != f'{lan}:{self.server.server_port}' or self.headers.get('Accept')!='*/*' or not self.headers.get('User-Agent','').startswith('Mozilla/5.0'):
            self.send_error(403); return
        route=self.path.split('?')[0]
        if route=='/redirect':
            self.send_response(302); self.send_header('Location',f'http://[::ffff:127.0.0.1]:{self.server.server_port}/entry?sig=a%2Bb+c'); self.send_header('Content-Length','0'); self.end_headers(); return
        if route=='/denied': self.send_error(403); return
        if route=='/entry':
            assert 'sig=a%2Bb+c' in self.path
            body=f'#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=600000\nhttp://127.0.0.7:{self.server.server_port}/quality.m3u8/token?key=a%2Bb+c\n'.encode()
            self.send_response(200); self.send_header('Content-Type','application/octet-stream'); self.send_header('Content-Length',str(len(body))); self.end_headers(); self.wfile.write(body); return
        if route in ['/quality.m3u8/token','/live','/encrypted']:
            body=(pathlib.Path(self.directory)/('encrypted.m3u8' if route=='/encrypted' else 'vod.m3u8')).read_text()
            if route=='/live': body=body.replace('#EXT-X-ENDLIST','')
            if route=='/encrypted': body=body.replace('key.bin',f'http://localhost:{self.server.server_port}/key.bin')
            body=re.sub(r'(?m)^(vod\d+\.ts)$',lambda m:f'http://localhost:{self.server.server_port}/{m[1]}?token=a%2Bb+c',body).encode()
            self.send_response(200); self.send_header('Content-Type','application/octet-stream'); self.send_header('Content-Length',str(len(body))); self.end_headers(); self.wfile.write(body); return
        if route=='/flv':
            global active_flv
            data=bytearray((pathlib.Path(self.directory)/'stream.flv').read_bytes()); data[4]=0
            if 'Range' in self.headers and self.headers['Range']=='bytes=0-15': data=data[:16]
            self.send_response(200); self.send_header('Content-Type','video/x-flv'); self.send_header('Content-Length',str(len(data))); self.end_headers()
            active_flv+=1
            try:
                for offset in range(0,len(data),8192):
                    self.wfile.write(data[offset:offset+8192]); self.wfile.flush()
                    if len(data)>16: time.sleep(.15)
            except (BrokenPipeError,ConnectionResetError): pass
            finally: active_flv-=1
            return
        if route=='/clip.mp4' and 'Range' in self.headers:
            data=(pathlib.Path(self.directory)/'clip.mp4').read_bytes()
            match=re.fullmatch(r'bytes=(\d+)-(\d*)',self.headers['Range']); assert match
            start=int(match[1]); end=min(int(match[2]) if match[2] else len(data)-1,len(data)-1)
            if start>=len(data): self.send_error(416); return
            self.send_response(206); self.send_header('Content-Type','video/mp4'); self.send_header('Content-Range',f'bytes {start}-{end}/{len(data)}'); self.send_header('Content-Length',str(end-start+1)); self.end_headers(); self.wfile.write(data[start:end+1]); return
        super().do_GET()
def eventually(fn,seconds=25):
    end=time.monotonic()+seconds
    while time.monotonic()<end:
        result=fn()
        if result: return result
        time.sleep(.15)
    raise AssertionError('Expected playback state did not converge')
with tempfile.TemporaryDirectory() as temp, contextlib.ExitStack() as stack:
    root=pathlib.Path(temp)
    subprocess.run(['ffmpeg','-v','error','-f','lavfi','-i','testsrc2=s=256x144:r=12','-f','lavfi','-i','sine=f=660','-t','36','-c:v','libx264','-threads','1','-g','24','-c:a','aac','-movflags','+faststart',str(root/'clip.mp4')],check=True)
    for args in [['-hls_time','2','-hls_list_size','0',str(root/'vod.m3u8')],['-f','flv',str(root/'stream.flv')]]:
        subprocess.run(['ffmpeg','-v','error','-i',str(root/'clip.mp4'),'-c','copy',*args],check=True)
    (root/'key.bin').write_bytes(os.urandom(16))
    (root/'key-info').write_text('key.bin\n'+str(root/'key.bin')+'\n')
    subprocess.run(['ffmpeg','-v','error','-i',str(root/'clip.mp4'),'-c','copy','-hls_time','2','-hls_list_size','0','-hls_key_info_file',str(root/'key-info'),str(root/'encrypted.m3u8')],check=True)
    server=http.server.ThreadingHTTPServer(('0.0.0.0',0),functools.partial(Origin,directory=root))
    threading.Thread(target=server.serve_forever,daemon=True).start(); stack.callback(server.server_close); stack.callback(server.shutdown)
    trace=stack.enter_context(open(root/'trace.log','w+'))
    name='AirSreen Compatibility QA '+uuid.uuid4().hex[:6]
    app=subprocess.Popen([bundle/'Contents/MacOS/AirSreen','-name',name,'-deviceID',str(uuid.uuid4()),'-pin','','-hasOpened','YES'],env={**os.environ,'AIRSCREEN_TRACE':'1','AIRSCREEN_DATA_DIRECTORY':temp},stderr=trace)
    stack.callback(stop,app)
    def dlna_port():
        match=re.search(r'DLNA HTTP port (\d+)',(root/'trace.log').read_text()); return int(match[1]) if match else None
    port=eventually(dlna_port)
    def soap(action,expected=200,**args):
        urn='urn:schemas-upnp-org:service:AVTransport:1'
        values=''.join(f'<{k}>{escape(str(v))}</{k}>' for k,v in {'InstanceID':'0',**args}.items())
        body=f'<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body><u:{action} xmlns:u="{urn}">{values}</u:{action}></s:Body></s:Envelope>'
        conn=http.client.HTTPConnection(lan,port,timeout=6)
        conn.request('POST','/ctl/avt',body.encode(),{'SOAPAction':f'"{urn}#{action}"','Content-Type':'text/xml'})
        response=conn.getresponse(); data=response.read(); conn.close(); assert response.status==expected,(action,response.status,data)
        return {e.tag.split('}')[-1]:e.text for e in ET.fromstring(data).iter()}
    for protocol in ['DLNA','AirPlay']:
        for route in ['redirect','encrypted','live','flv']:
            before=(root/'trace.log').read_text().count('AirPlay first video frame ready')
            url=f'http://localhost:{server.server_port}/{route}'
            if protocol=='DLNA':
                soap('SetAVTransportURI',CurrentURI=url,CurrentURIMetaData='')
                eventually(lambda: soap('GetTransportInfo')['CurrentTransportState']=='PLAYING')
                if route in ['redirect','encrypted']:
                    eventually(lambda: soap('GetPositionInfo')['TrackDuration']=='00:00:36')
                    assert 'Seek' in soap('GetCurrentTransportActions')['Actions']
                else:
                    eventually(lambda: soap('GetPositionInfo')['RelTime']!='00:00:00')
                    assert soap('GetPositionInfo')['TrackDuration']=='00:00:00'
                    assert 'Seek' not in soap('GetCurrentTransportActions')['Actions']
                    soap('Seek',expected=500,Unit='REL_TIME',Target='00:00:01')
                    soap('Play',expected=500,Speed='1.5')
                eventually(lambda: (root/'trace.log').read_text().count('AirPlay first video frame ready')>before)
                soap('Pause'); first=soap('GetPositionInfo')['RelTime']; time.sleep(.6); assert soap('GetPositionInfo')['RelTime']==first
                soap('Play',Speed='1'); soap('Stop')
            else:
                _, airport=discover(name,'_airplay._tcp')
                with contextlib.closing(Session(airport,lan)) as session:
                    session.request('POST','/play',{'Content-Location':url})
                    session.until(lambda s:s.get('position',0)>.3,timeout=30)
                    state=session.request('GET','/playback-info')
                    if route in ['redirect','encrypted']: assert state['duration']>=35
                    else:
                        assert state['duration']==0
                        session.request('POST','/rate?value=1.5'); session.until(lambda s:s.get('rate')==1)
                    eventually(lambda: (root/'trace.log').read_text().count('AirPlay first video frame ready')>before)
                    session.request('POST','/rate?value=0'); session.until(lambda s:s.get('rate')==0)
                    session.request('POST','/rate?value=1'); session.until(lambda s:s.get('rate')==1)
                    session.request('POST','/stop')
            if route=='flv': eventually(lambda: active_flv==0,seconds=5)
            print('PASS',protocol,route,'sender proxy, request headers, playback and control',flush=True)
    # A real LAN peer must not retarget the receiver's private reverse-HLS port.
    _, airport=discover(name,'_airplay._tcp')
    with contextlib.closing(Session(airport,lan)) as session:
        origin=f'http://{lan}:{server.server_port}'
        variant=re.sub(r'(?m)^(vod\d+\.ts)$',lambda m:f'http://localhost:{server.server_port}/{m[1]}?token=a%2Bb+c',(root/'vod.m3u8').read_text()).encode()
        master=f'#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=600000\n{origin}/variant.m3u8\n'.encode()
        session.play(origin,master,variant,stack)
        session.until(lambda s:s.get('duration',0)>=35 and s.get('position',0)>.3,timeout=30)
        session.request('POST','/stop')
    print('PASS LAN AirPlay reverse-HLS keeps private receiver port and resolves phone segments',flush=True)
    assert any('/vod0.ts?token=a%2Bb+c' in p for p,_,_ in seen)
    assert all(host==f'{lan}:{server.server_port}' for _,host,_ in seen),seen
    # Startup connection refusal retries; stop/source replacement cancels any delayed attempt.
    reserved=socket.socket(); reserved.bind(('0.0.0.0',0)); retryport=reserved.getsockname()[1]; reserved.close()
    retry_server=None
    def delayed_server():
        global retry_server
        retry_server=http.server.ThreadingHTTPServer(('0.0.0.0',retryport),functools.partial(Origin,directory=root))
        threading.Thread(target=retry_server.serve_forever,daemon=True).start()
    timer=threading.Timer(.6,delayed_server); timer.start()
    soap('SetAVTransportURI',CurrentURI=f'http://{lan}:{retryport}/clip.mp4',CurrentURIMetaData='')
    try: eventually(lambda: soap('GetTransportInfo')['CurrentTransportState']=='PLAYING')
    finally:
        timer.join()
        if retry_server: retry_server.shutdown(); retry_server.server_close()
    soap('Stop')
    print('PASS delayed phone proxy startup recovered automatically',flush=True)
    soap('SetAVTransportURI',CurrentURI=f'http://{lan}:{retryport}/clip.mp4',CurrentURIMetaData='')
    soap('Stop'); time.sleep(1.5); assert soap('GetTransportInfo')['CurrentTransportState']=='STOPPED'
    soap('SetAVTransportURI',CurrentURI=f'http://{lan}:{server.server_port}/denied',CurrentURIMetaData='')
    eventually(lambda: soap('GetTransportInfo')['CurrentTransportStatus']=='ERROR_OCCURRED')
    assert len([p for p,_,_ in seen if p=='/denied'])==1
    print('PASS stop cancels pending recovery; HTTP 403 is not retried',flush=True)
