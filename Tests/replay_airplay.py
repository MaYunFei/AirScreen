"""Replay a private captured media URL through the packaged AirPlay endpoint."""
import contextlib,json,os,pathlib,subprocess,sys,tempfile,uuid
from test_airplay_hls import Session,discover,stop
bundle=pathlib.Path(sys.argv[1]).resolve()
url=json.loads(pathlib.Path(sys.argv[2]).read_text())['CurrentURI']
with tempfile.TemporaryDirectory() as folder, contextlib.ExitStack() as stack:
    trace=stack.enter_context(open(pathlib.Path(folder)/'trace.log','w+'))
    name='AirSreen actual seek QA '+uuid.uuid4().hex[:6]
    app=subprocess.Popen([str(bundle/'Contents/MacOS/AirSreen'),'-name',name,'-deviceID',str(uuid.uuid4()),'-pin','','-hasOpened','YES'],env={**os.environ,'AIRSCREEN_DATA_DIRECTORY':folder,'AIRSCREEN_TRACE':'1'},stderr=trace)
    stack.callback(stop,app)
    _,port=discover(name,'_airplay._tcp')
    with contextlib.closing(Session(port)) as session:
        session.request('POST','/play',{'Content-Location':url,'Start-Position-Seconds':0})
        session.until(lambda s:s.get('position',0)>1,timeout=30)
        session.request('POST','/scrub?position=209')
        session.until(lambda s:s.get('position',0)>213,timeout=25)
        session.request('POST','/stop')
    trace.flush()
    assert 'first video frame ready' in (pathlib.Path(folder)/'trace.log').read_text()
    print('PASS actual AirPlay source: displayed frame and seek advanced without manual resume')
