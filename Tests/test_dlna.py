"""Black-box test of the packaged DLNA receiver: SSDP, SOAP, GENA and actual AVPlayer state."""
import contextlib, functools, http.client, http.server, os, pathlib, queue, re, socket, subprocess, sys, tempfile, threading, time, uuid
import xml.etree.ElementTree as ET
bundle=pathlib.Path(sys.argv[1]).resolve()
class Origin(http.server.SimpleHTTPRequestHandler):
    def log_message(self,*_): pass
    def do_GET(self):
        if not self.headers.get('User-Agent','').startswith('Mozilla/5.0') or self.headers.get('Accept') != '*/*':
            self.send_error(403); return
        if self.path.split('?')[0]=='/clip.mp4' and 'Range' in self.headers:
            path=pathlib.Path(self.directory)/'clip.mp4'; size=path.stat().st_size
            match=re.fullmatch(r'bytes=(\d+)-(\d*)',self.headers['Range']); assert match
            start=int(match[1]); end=min(int(match[2]) if match[2] else size-1,size-1)
            if start>=size: self.send_error(416); return
            self.send_response(206); self.send_header('Content-Type','video/mp4'); self.send_header('Content-Range',f'bytes {start}-{end}/{size}'); self.send_header('Content-Length',str(end-start+1)); self.end_headers()
            with path.open('rb') as stream: stream.seek(start); self.wfile.write(stream.read(end-start+1))
        else: super().do_GET()
notifications=queue.Queue()
class Events(http.server.BaseHTTPRequestHandler):
    def log_message(self,*_): pass
    def do_NOTIFY(self):
        if self.path=='/reject':
            self.rfile.read(int(self.headers['Content-Length'])); self.send_response(404); self.send_header('Content-Length','0'); self.end_headers(); return
        notifications.put((dict(self.headers),self.rfile.read(int(self.headers['Content-Length']))))
        self.send_response(200); self.send_header('Content-Length','0'); self.end_headers()
def eventually(fn, timeout=15):
    end=time.monotonic()+timeout
    while time.monotonic()<end:
        result=fn()
        if result: return result
        time.sleep(.15)
    raise AssertionError('Timed out waiting for expected state')
with tempfile.TemporaryDirectory() as temp, contextlib.ExitStack() as stack:
    root=pathlib.Path(temp)
    subprocess.run(['ffmpeg','-v','error','-f','lavfi','-i','testsrc2=s=256x144:r=12','-f','lavfi','-i','sine=f=660','-t','20','-c:v','libx264','-g','24','-c:a','aac','-movflags','+faststart',str(root/'clip.mp4')],check=True)
    subprocess.run(['ffmpeg','-v','error','-i',str(root/'clip.mp4'),'-c','copy','-hls_time','2','-hls_list_size','0',str(root/'vod.m3u8')],check=True)
    origin=http.server.ThreadingHTTPServer(('0.0.0.0',0),functools.partial(Origin,directory=root))
    events=http.server.ThreadingHTTPServer(('127.0.0.1',0),Events)
    for server in [origin,events]:
        threading.Thread(target=server.serve_forever,daemon=True).start(); stack.callback(server.server_close); stack.callback(server.shutdown)
    trace=stack.enter_context(open(root/'trace.log','w+'))
    identifier=str(uuid.uuid4()); name='AirSreen DLNA QA '+identifier[:6]
    app=subprocess.Popen([str(bundle/'Contents/MacOS/AirSreen'),'-name',name,'-deviceID',identifier,'-pin','','-hasOpened','YES'],env={**os.environ,'AIRSCREEN_TRACE':'1','AIRSCREEN_DATA_DIRECTORY':temp},stderr=trace)
    def stop():
        app.terminate()
        try: app.wait(timeout=5)
        except subprocess.TimeoutExpired: app.kill(); app.wait()
    stack.callback(stop)
    def port_ready():
        text=(root/'trace.log').read_text(); match=re.search(r'DLNA HTTP port (\d+)',text)
        if app.poll() is not None: raise AssertionError(text)
        return int(match[1]) if match else None
    port=eventually(port_ready)
    def request(method,path,body=None,headers=None):
        connection=http.client.HTTPConnection('127.0.0.1',port,timeout=5)
        connection.request(method,path,body,headers or {}); response=connection.getresponse(); result=(response.status,dict(response.getheaders()),response.read()); connection.close(); return result
    code,_,body=request('GET','/description.xml'); assert code==200 and name.encode() in body
    for key in ['avt','rcs','cmn']:
        code,_,body=request('GET',f'/scpd/{key}.xml'); assert code==200; ET.fromstring(body)
    def soap(key,action,expected=200,**args):
        service={'avt':'AVTransport','rcs':'RenderingControl','cmn':'ConnectionManager'}[key]; urn=f'urn:schemas-upnp-org:service:{service}:1'
        if key!='cmn': args={'InstanceID':'0',**args}
        from xml.sax.saxutils import escape
        values=''.join(f'<{k}>{escape(str(v))}</{k}>' for k,v in args.items())
        body=f'<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body><u:{action} xmlns:u="{urn}">{values}</u:{action}></s:Body></s:Envelope>'
        code,_,raw=request('POST',f'/ctl/{key}',body.encode(),{'SOAPAction':f'"{urn}#{action}"','Content-Type':'text/xml'})
        assert code==expected,(action,code,raw)
        return {element.tag.split('}')[-1]:element.text for element in ET.fromstring(raw).iter()}
    code,headers,_=request('SUBSCRIBE','/evt/avt',headers={'CALLBACK':f'<http://127.0.0.1:{events.server_port}/reject> <http://127.0.0.1:{events.server_port}/event>','NT':'upnp:event','TIMEOUT':'Second-60'})
    assert code==200; sid=headers['SID']; first,body=notifications.get(timeout=5); assert first['SEQ']=='0'; ET.fromstring(body)
    assert request('SUBSCRIBE','/evt/avt',headers={'SID':sid,'TIMEOUT':'Second-90'})[0]==200
    assert request('SUBSCRIBE','/evt/avt',headers={'CALLBACK':'<http://192.0.2.1/event>','NT':'upnp:event'})[0]==412
    soap('avt','Play',expected=500,Speed='1')
    soap('avt','GetPositionInfo',expected=500,InstanceID='9')
    soap('avt','SetAVTransportURI',expected=500,CurrentURI='file:///etc/passwd',CurrentURIMetaData='')
    for file in ['clip.mp4','vod.m3u8']:
        # Verify the sender-proxy loopback rewrite path, URL query preservation and XML metadata escaping.
        url=f'http://localhost:{origin.server_port}/{file}?token=a%2Bb&part=1'
        soap('avt','SetAVTransportURI',CurrentURI=url,CurrentURIMetaData='<DIDL-Lite><title>测试 &amp; 视频</title></DIDL-Lite>')
        eventually(lambda: soap('avt','GetTransportInfo').get('CurrentTransportState')=='PLAYING')
        position=eventually(lambda: (p if p.get('TrackDuration')=='00:00:20' and p.get('RelTime')!='00:00:00' else None) if (p:=soap('avt','GetPositionInfo')) else None)
        assert ('127.0.0.1' in position['TrackURI'] or 'localhost' in position['TrackURI']) and 'token=a%2Bb&part=1' in position['TrackURI']
        soap('avt','Seek',Unit='REL_TIME',Target='00:00:05')
        eventually(lambda: soap('avt','GetPositionInfo')['RelTime'] in ['00:00:06','00:00:07','00:00:08'])
        soap('avt','Pause'); eventually(lambda: soap('avt','GetTransportInfo')['CurrentTransportState']=='PAUSED_PLAYBACK')
        soap('avt','Seek',Unit='REL_TIME',Target='00:00:10'); eventually(lambda: soap('avt','GetPositionInfo')['RelTime']=='00:00:10')
        soap('rcs','SetVolume',Channel='Master',DesiredVolume='37'); assert soap('rcs','GetVolume',Channel='Master')['CurrentVolume']=='37'
        soap('rcs','SetMute',Channel='Master',DesiredMute='1'); assert soap('rcs','GetMute',Channel='Master')['CurrentMute']=='1'
        soap('rcs','SetMute',Channel='Master',DesiredMute='0')
        soap('avt','Play',Speed='1'); eventually(lambda: soap('avt','GetTransportInfo')['CurrentTransportState']=='PLAYING')
        soap('avt','Play',Speed='1.5'); eventually(lambda: float(soap('avt','GetTransportInfo')['CurrentSpeed'])==1.5)
        soap('avt','Pause'); soap('avt','Play',Speed='1'); eventually(lambda: float(soap('avt','GetTransportInfo')['CurrentSpeed'])==1.5)
        soap('avt','Play',expected=500,Speed='3')
        soap('avt','Seek',Unit='REL_TIME',Target='00:00:02'); soap('avt','Seek',Unit='REL_TIME',Target='00:00:12')
        eventually(lambda: soap('avt','GetPositionInfo')['RelTime'] in ['00:00:12','00:00:13'])
        soap('avt','Stop'); assert soap('avt','GetTransportInfo')['CurrentTransportState']=='STOPPED'
        print('PASS DLNA',file,'first playback, metadata, pause, seek, resume, volume, mute, stop',flush=True)
    observed=[]
    while not notifications.empty(): observed.append(notifications.get())
    assert any(b'PAUSED_PLAYBACK' in b for _,b in observed)
    seq=[int(h['SEQ']) for h,_ in observed]; assert seq==sorted(set(seq))
    assert request('UNSUBSCRIBE','/evt/avt',headers={'SID':sid})[0]==200
    assert request('UNSUBSCRIBE','/evt/avt',headers={'SID':sid})[0]==412
    assert (root/'trace.log').read_text().count('AirPlay first video frame ready')>=2
    # Discovery must work over the LAN multicast path, not only an HTTP test port.
    sock=socket.socket(socket.AF_INET,socket.SOCK_DGRAM); stack.callback(sock.close)
    sock.settimeout(5); sock.sendto(b'M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: "ssdp:discover"\r\nMX: 1\r\nST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n',('239.255.255.250',1900))
    found=False
    end=time.monotonic()+5
    while time.monotonic()<end:
        response,_=sock.recvfrom(8192)
        if identifier.lower().encode() in response:
            assert f':{port}/description.xml'.encode() in response; found=True; break
    assert found
    print('PASS SSDP multicast discovery, descriptions, GENA initial/renew/sequence/unsubscribe, invalid requests, actual rendered frames')
