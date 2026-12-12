"""Replay a locally captured URI without printing signed URLs or metadata."""
import argparse,contextlib,http.client,json,os,pathlib,re,subprocess,tempfile,time,uuid
from xml.sax.saxutils import escape
import xml.etree.ElementTree as ET
p=argparse.ArgumentParser();p.add_argument('app',type=pathlib.Path);p.add_argument('source',type=pathlib.Path);p.add_argument('--expect',choices=['failure','playing'],required=True);p.add_argument('--seek',type=int);args=p.parse_args()
url=json.loads(args.source.read_text())['CurrentURI']
with tempfile.TemporaryDirectory() as temp:
    log=pathlib.Path(temp)/'receiver.log'
    with log.open('w') as stderr:
        app=subprocess.Popen([str(args.app.resolve()/'Contents/MacOS/AirSreen'),'-name','AirSreen DLNA verification '+uuid.uuid4().hex[:5],'-deviceID',str(uuid.uuid4()),'-pin','','-hasOpened','YES'],env={**os.environ,'AIRSCREEN_TRACE':'1','AIRSCREEN_DATA_DIRECTORY':temp},stderr=stderr)
    try:
        deadline=time.monotonic()+20;port=None
        while time.monotonic()<deadline:
            match=re.search(r'DLNA HTTP port (\d+)',log.read_text())
            if match:port=int(match[1]);break
            if app.poll() is not None:raise RuntimeError('QA app stopped')
            time.sleep(.2)
        assert port,'no DLNA port'
        def soap(action,fields):
            urn='urn:schemas-upnp-org:service:AVTransport:1'
            content=''.join(f'<{k}>{escape(v)}</{k}>' for k,v in {'InstanceID':'0',**fields}.items())
            body=f'<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body><u:{action} xmlns:u="{urn}">{content}</u:{action}></s:Body></s:Envelope>'
            with contextlib.closing(http.client.HTTPConnection('127.0.0.1',port,timeout=10)) as c:
                c.request('POST','/ctl/avt',body.encode(),{'SOAPAction':f'"{urn}#{action}"','Content-Type':'text/xml'});r=c.getresponse();data=r.read();assert r.status==200,r.status
                return {e.tag.split('}')[-1]:e.text for e in ET.fromstring(data).iter()}
        soap('SetAVTransportURI',{'CurrentURI':url,'CurrentURIMetaData':''})
        deadline=time.monotonic()+50
        outcome='timeout'
        while time.monotonic()<deadline:
            trace=log.read_text();state=soap('GetTransportInfo',{})
            if 'first video frame ready' in trace:
                position=soap('GetPositionInfo',{})
                if position.get('RelTime') not in ['00:00:00',None]:outcome='playing';break
            if state.get('CurrentTransportStatus')=='ERROR_OCCURRED':outcome='failure';break
            time.sleep(.3)
        trace=log.read_text()
        for line in trace.splitlines():
            if any(value in line for value in ['player failed','first video frame ready','retrying HLS','playlist fetch failed']): print(line)
        print('DLNA replay result:',outcome)
        assert outcome==args.expect,(outcome,args.expect)
        if outcome=='playing':
            if args.seek is not None:
                target=args.seek
                soap('Seek',{'Unit':'REL_TIME','Target':f'{target//3600:02}:{target//60%60:02}:{target%60:02}'})
                deadline=time.monotonic()+25;advanced=False
                while time.monotonic()<deadline:
                    parts=soap('GetPositionInfo',{})['RelTime'].split(':')
                    seconds=sum(float(v)*m for v,m in zip(parts,[3600,60,1]))
                    if seconds>target+4:advanced=True;break
                    time.sleep(.25)
                assert advanced,'real source did not advance after seek without manual resume'
                print('PASS actual source seek continued without manual resume')
            soap('Pause',{});time.sleep(.8)
            assert soap('GetTransportInfo',{})['CurrentTransportState']=='PAUSED_PLAYBACK'
            soap('Play',{'Speed':'1'});time.sleep(.8)
            assert soap('GetTransportInfo',{})['CurrentTransportState']=='PLAYING'
            print('PASS actual source: visible first frame, advancing time, pause and resume')
        soap('Stop',{})
    finally:
        app.terminate()
        try:app.wait(timeout=5)
        except subprocess.TimeoutExpired:app.kill();app.wait()
