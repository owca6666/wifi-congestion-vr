"""Drives the VR side of the page with a simulated headset. Needs playwright.
#3d shows that scene in a flat window; test_window.py covers the normal one.

Run from the repo root: PATH=$PWD/test/bin:$PATH python3 test/test_page.py
"""
import base64,os,subprocess,sys,tempfile,time
from playwright.sync_api import sync_playwright
HOME=tempfile.mkdtemp();LOG=HOME+"/.local/share/Steam/logs/vrlink.txt";os.makedirs(os.path.dirname(LOG));open(LOG,"w").write("old\n")
srv=subprocess.Popen([sys.executable,"src/server.py","--no-browser"],env=dict(os.environ,HOME=HOME));time.sleep(1)
MOCK="""
(()=>{const I=()=>({x:0,y:0,z:0});
const M=(x,y,z,yaw=0,pitch=0)=>{const c=Math.cos(yaw),s=Math.sin(yaw),e=Math.cos(pitch),g=Math.sin(pitch);
 const m=new Float32Array([c,0,-s,0, s*g,e,c*g,0, s*e,-g,c*e,0, x,y,z,1]);
 const r=[0,1,2].map(i=>[m[i*4],m[i*4+1],m[i*4+2]]);
 const inv=new Float32Array([r[0][0],r[1][0],r[2][0],0,r[0][1],r[1][1],r[2][1],0,r[0][2],r[1][2],r[2][2],0,0,0,0,1]);
 for(let i=0;i<3;i++)inv[12+i]=-(r[i][0]*x+r[i][1]*y+r[i][2]*z);return {matrix:m,inverse:{matrix:inv}}};
window.H={x:.4,y:1.25,z:.3,yaw:.5,pitch:-.25};window.C={yaw:.5,pitch:0};window.sels=[];window.logs=[];
class S extends EventTarget{constructor(k){super();this.k=k;this.environmentBlendMode=k=='immersive-ar'?'alpha-blend':'opaque';this.renderState={};this.inputSources=[{targetRayMode:'tracked-pointer',targetRaySpace:'ray'}];window.SS=this}
 updateRenderState(o){Object.assign(this.renderState,o)}
 async requestReferenceSpace(){return new EventTarget()}
 requestAnimationFrame(f){if(!this.dead)requestAnimationFrame(t=>{if(!this.dead)f(t,this.fr())})}
 fr(){const t=Math.tan(.87),P=new Float32Array([1/t,0,0,0,0,1/t,0,0,0,0,-1,-1,0,0,-.1,0]);
  return {getViewerPose:()=>({transform:M(H.x,H.y,H.z,H.yaw,H.pitch),views:[-.032,.032].map((d,i)=>({i,projectionMatrix:P,transform:M(H.x+d*Math.cos(H.yaw),H.y,H.z-d*Math.sin(H.yaw),H.yaw,H.pitch)}))}),
   getPose:()=>({transform:M(H.x+.1,H.y-.2,H.z,C.yaw,C.pitch)})}}
 click(){const e=new Event('select');e.frame=this.fr();e.inputSource=this.inputSources[0];this.dispatchEvent(e)}
 end(){this.dead=true;this.dispatchEvent(new Event('end'))}}
window.XRWebGLLayer=class{constructor(){this.framebuffer=null}getViewport(v){const c=document.getElementById('gl');return {x:v.i*c.width/2,y:0,width:c.width/2,height:c.height}}};
const x=new EventTarget();x.isSessionSupported=async()=>true;x.requestSession=async k=>new S(k);
Object.defineProperty(navigator,'xr',{value:x});WebGL2RenderingContext.prototype.makeXRCompatible=async()=>{}})()
"""
try:
 with sync_playwright() as p:
  b=p.chromium.launch(args=["--use-gl=angle","--use-angle=swiftshader","--enable-unsafe-swiftshader"])
  def pg(w,h,mock=False):
    c=b.new_page(viewport={"width":w,"height":h});c.on("pageerror",lambda e:print("ERR",e));c.on("console",lambda m:print("CON",m.text) if m.type in("error","warning") else 0)
    if mock:c.add_init_script(MOCK)
    return c
  def ck(name,ok,info=""):print("ok  " if ok else "FAIL",name,info)
  seen="localStorage.setItem('toured','true')"
  a=pg(1400,850);a.goto("file://"+os.path.abspath("src/index.html")+"#3d");a.wait_for_timeout(1500);a.screenshot(path="test/demo.png")
  def overlap(q):return q.evaluate("buttons.some((a,i)=>buttons.some((b,j)=>j>i&&a.x<b.x+b.w&&b.x<a.x+a.w&&a.y<b.y+b.h&&b.y<a.y+a.h))")
  def desk(q,n):
    q.wait_for_timeout(400)
    if overlap(q):print("FAIL overlapping buttons",n)
    open("test/"+n+".png","wb").write(base64.b64decode(q.evaluate("dc.toDataURL().split(',')[1]")))
  desk(a,"d_net");a.evaluate("yaw=-1.75;pitch=-.02");a.wait_for_timeout(600);a.screenshot(path="test/demo24.png")
  a.evaluate("yaw=0;pitch=-.45;act('page:fix')");desk(a,"d_fix")
  a.evaluate("act('names')");desk(a,"d_fix_hidden");ck("no real names while hidden",a.evaluate("(()=>{const t=JSON.stringify([fixes(),pcLink().text,S.aps.map(nameOf)]);return !S.aps.some(a=>a.ssid&&t.includes(a.ssid))})()"));a.evaluate("yaw=-1.75;pitch=-.02");a.wait_for_timeout(500);a.screenshot(path="test/hidden.png");a.evaluate("act('names');yaw=0;pitch=-.45")
  a.evaluate("act('tab:map')");a.wait_for_timeout(600);a.screenshot(path="test/map.png");desk(a,"d_map")
  a.evaluate("act('metric')");a.wait_for_timeout(500);a.screenshot(path="test/lag.png")
  # save, change the map, compare
  a.evaluate("act('save')");desk(a,"d_count");a.wait_for_timeout(4500);ck("map saved",a.evaluate("maps.length===1&&memory('maps').length===1"))
  a.evaluate("[...tiles.values()].forEach(t=>{t.d+=t.i>0?9:t.i<-2?-6:1;t.lags=t.lags.map(v=>t.i>0?v*.5:v)});act('page:saves')");desk(a,"d_saves")
  a.evaluate("act('compare')");a.wait_for_timeout(500);a.screenshot(path="test/cmp.png");desk(a,"d_cmp");ck("same session needs no lining up",a.evaluate("!!cmp"))
  a.evaluate("act('metric')");desk(a,"d_cmp2");a.evaluate("act('cmpview')");a.wait_for_timeout(300);ck("before view",a.evaluate("shownTiles().length")>30);a.evaluate("act('stopcmp')")
  # a later session, standing elsewhere: lining up must recover the same places
  err=a.evaluate("""(()=>{const pose={p:[1.3,1.6,-.7],yaw:.8},m=maps[0],inv={p:[0,0,0],yaw:0};startCompare(m,pose);
    const at=place({p:[1.3,0,-.7],yaw:.8});let e=0;m.t.forEach(([x,z],i)=>{const w=xf(at,[x,0,z],1);e=Math.max(e,Math.hypot(w[0]-cmp.pts[i].x,w[2]-cmp.pts[i].z))});
    const o=[...tiles.values()];saveMap(pose);startCompare(maps[0],pose);const e2=Math.max(...o.map((t,i)=>Math.hypot(cmp.pts[i].x-t.i*CELL,cmp.pts[i].z-t.j*CELL)));cmp=null;return [e,e2]})()""");ck("line up",max(err)<.02,err)
  a.evaluate("for(let i=0;i<6;i++)saveMap({p:[0,0,0],yaw:0});act('page:saves')");ck("keeps five",a.evaluate("maps.length")==5);desk(a,"d_saves5");a.evaluate("while(maps.length)act('delete')");ck("delete",a.evaluate("[maps.length,page].join()")=="0,")
  a.evaluate("act('tab:pc')");desk(a,"d_pc");a.evaluate("act('page:rec')");desk(a,"d_rec");a.evaluate("act('page:recd')");desk(a,"d_mom1");a.evaluate("act('mnext')");desk(a,"d_mom2");a.evaluate("act('mprev');act('mprev')");desk(a,"d_mom4");a.evaluate("act('page:reccmp')");desk(a,"d_reccmp");a.evaluate("rec.double=true;act('page:rec')");desk(a,"d_rec2");a.evaluate("S.update={on:true,new:'1.8'};act('tab:more')");desk(a,"d_upd");a.evaluate("S.update={on:false};act('tab:pc');act('page:recd');moment=3");ck("steps round",a.evaluate("moment")==3);a.evaluate("act('tab:more')");desk(a,"d_more")
  a.evaluate("act('tab:pc');act('check')");ck("check starts",a.evaluate("page==='check'&&chk.busy"));desk(a,"d_check0");a.wait_for_timeout(1000);desk(a,"d_check1");ck("a clear channel is ready, even if another is quieter",a.evaluate("setup().sure&&!setup().bad.length&&setup().rows[2][1].includes('looks quieter')"),a.evaluate("JSON.stringify(setup())"))
  a.evaluate("window.aps=S.aps;S.aps=[...aps,...[1,2,3].map(i=>({...aps.find(a=>a.freq===6135),bssid:'02:0'+i,ssid:'Busy neighbour with a long name '+i,dbm:-45,util:.8}))];rebuild()");desk(a,"d_check_busy");ck("names a busy channel",a.evaluate("setup().bad.length===1&&setup().bad[0].t==='The PC link is on a busy channel'"),a.evaluate("JSON.stringify(setup())"))
  a.evaluate("hideNames=true");ck("check hides names",not a.evaluate("S.aps.some(a=>a.ssid&&JSON.stringify(setup()).includes(a.ssid))"));a.evaluate("hideNames=false;S.aps=window.aps")
  for js,want in (("chk.home=80","The headset is downloading something"),("chk.home=0;chk.near=-78","The PC adapter's signal is weak"),("chk.near=-46",""),("chk.near=null","")):
    ck("check: "+(want or "ready"),a.evaluate(js+";[setup().bad[0]?.t||'',setup().sure]")==[want,True],a.evaluate("JSON.stringify(setup())"));a.evaluate("rebuild()");desk(a,"d_check_"+str(len(js)))
  ck("no Ready with the PC link off",a.evaluate("window.pc=S.pc;S.pc=null;const q=setup();!q.sure&&!q.bad.length"));a.evaluate("rebuild()");desk(a,"d_check_off");a.evaluate("S.pc=window.pc;act('tab:more')")
  for k in range(5):a.evaluate("tour=%d;rebuild()"%k);desk(a,"d_tour%d"%k)
  a.evaluate("act('upno');S.pc.freq=5975;S.pc.centre=5985;S.pc.width=80;S.pc.channel=5;rebuild()");print("80",a.evaluate("[pcOptions().list.map(x=>x.ch),pcOptions().best.ch,pcOptions().move]"))
  for js in ("S.pc.freq=null","S.pc.freq=5180","S.pc=null","S.aps=[];link=null"):
    for t in ("net","pc","map","more"):a.evaluate(js+";act('tab:%s')"%t);a.wait_for_timeout(80)
    a.evaluate("act('tab:net');act('page:fix')");a.wait_for_timeout(80)
  l=pg(1400,850);l.goto("http://localhost:47813/#3d");l.wait_for_timeout(5000);print("title",l.title());print("live",l.evaluate("[S.aps.length,link&&link.bssid,S.error,mine().ssid,JSON.stringify(S.update),JSON.stringify(fixes())]"));l.screenshot(path="test/live.png")
  v=pg(1800,900,True);v.goto("http://localhost:47813/#3d");v.wait_for_timeout(3000);v.click("#vr");v.wait_for_timeout(1000)
  aim="""id=>{const b=buttons.find(b=>b.id===id);if(!b)throw Error("no button "+id+" in "+buttons.map(b=>b.id));const z=deskSize(),k=deskPlane(),q=add(add(k.c,k.r,((b.x+b.w/2)/z.pw-.5)*z.w),k.u,(.5-(b.y+b.h/2)/z.ph)*z.h),w=xf(place(deskFrame()),q,1),d=norm(sub(w,[H.x+.1,H.y-.2,H.z]));C.yaw=Math.atan2(-d[0],-d[2]);C.pitch=Math.asin(d[1]);SS.click()}"""
  def press(q,i,ms=350):
    q.evaluate(aim,i);q.wait_for_timeout(ms)
    if overlap(q):print("FAIL overlapping buttons after",i)
  ck("guide on first run",v.evaluate("tour")==0);v.screenshot(path="test/xrtour.png")
  for k in range(4):press(v,"tournext")
  press(v,"upyes",1500);ck("guide done, updates on",v.evaluate("tour===-1&&memory('toured')&&S.update.on"),v.evaluate("JSON.stringify(S.update)"));v.screenshot(path="test/xr.png")
  press(v,"tab:more");press(v,"updates",600);ck("updates off",not v.evaluate("S.update.on"));press(v,"autorec",600);on=v.evaluate("S.autorec");press(v,"autorec",600);ck("record every stream on, then off",on is True and v.evaluate("S.autorec") is False and not v.evaluate("S.update.on"));press(v,"tab:net")
  press(v,"pause",500);ck("pause",v.evaluate("S.paused"));press(v,"page:fix");ck("fix page",v.evaluate("page")=="fix");press(v,"page:")
  press(v,"tab:map")
  for i in range(6):v.evaluate("H.x+=.5;H.z-=.3");v.wait_for_timeout(1100)
  v.wait_for_timeout(3500);press(v,"metric");ck("latency tiles",v.evaluate("[...tiles.values()].filter(t=>t.lags.length).length")>=1,v.evaluate("tiles.size"))
  v.evaluate("H.pitch=-.6");v.wait_for_timeout(300);v.screenshot(path="test/xrmap.png")
  press(v,"save",4600);ck("saved in VR",v.evaluate("maps.length")==1,v.evaluate("JSON.stringify(maps[0].pose)"))
  press(v,"small",400);ck("small, no left hand",v.evaluate("isSmall()&&!wrist"));v.evaluate("SS.inputSources.push({handedness:'left',targetRayMode:'tracked-pointer',targetRaySpace:'ray',gripSpace:'grip'})")
  v.evaluate("(()=>{const o=SS.fr.bind(SS);SS.fr=()=>{const f=o(),g=f.getPose;f.getPose=(s,r)=>{if(s!=='grip')return g(s,r);const p=g(s,r),c=Math.cos(H.yaw),n=Math.sin(H.yaw),m=new Float32Array([c,0,-n,0,0,1,0,0,n,0,c,0,0,0,0,1]);m[12]=H.x-n*.4-c*.15;m[13]=H.y-.4;m[14]=H.z-c*.4+n*.15;return {transform:{matrix:m}}};return f}})()")
  v.wait_for_timeout(400);ck("on the wrist",v.evaluate("!!wrist"));v.evaluate("H.pitch=-.5");v.wait_for_timeout(300);v.screenshot(path="test/wrist.png");desk(v,"d_small")
  m0=v.evaluate("metric");press(v,"metric");ck("wrist button works",v.evaluate("metric")!=m0);
  # move the wrist menu with the other hand; it must then follow the left hand and be remembered
  v.evaluate(aim,"metric");v.evaluate(aim,"metric")
  where="wrist&&[...wrist.c]";spoint="""([x,y])=>{const z=deskSize(),k=deskPlane(),q=add(add(k.c,k.r,(x/z.pw-.5)*z.w),k.u,(.5-y/z.ph)*z.h),d=norm(sub(q,[H.x+.1,H.y-.2,H.z]));C.yaw=Math.atan2(-d[0],-d[2]);C.pitch=Math.asin(d[1])}"""
  sfire="""t=>{const e=new Event(t);e.frame=SS.fr();e.inputSource=SS.inputSources[0];SS.dispatchEvent(e)}"""
  for name,xy,on,off in (("bar",[320,461],"selectstart","selectend"),("grip",[300,120],"squeezestart","squeezeend")):
    v.evaluate(spoint,xy);v.wait_for_timeout(250);b0=v.evaluate(where);v.evaluate(sfire,on);v.wait_for_timeout(250);held=v.evaluate(where);v.evaluate("C.yaw-=.35;C.pitch-=.2");v.wait_for_timeout(350)
    if name=="bar":v.screenshot(path="test/wristgrab.png")
    v.evaluate(sfire,off);v.wait_for_timeout(200);c1=v.evaluate(where);v.evaluate("C.yaw+=.2");v.wait_for_timeout(250);c2=v.evaluate(where)
    dist=lambda a,b:sum((x-y)**2 for x,y in zip(a,b))**.5
    ck("move small menu by "+name,dist(b0,held)<.02 and dist(b0,c1)>.05 and dist(c1,c2)<.001,[b0,held,c1,c2])
  v.evaluate("H.x+=1");v.wait_for_timeout(300);c3=v.evaluate(where);ck("follows the hand",abs(dist(c1,c3)-1)<.05,[c1,c3]);v.evaluate("H.x-=1");v.wait_for_timeout(200)
  ck("remembered on the hand",v.evaluate("goodSpot(memory('wrist'))"));p0=v.evaluate("panel");desk(v,"d_small");press(v,"small");ck("big menu not moved by it",v.evaluate("panel")==p0);ck("big again",v.evaluate("!isSmall()"));v.evaluate("SS.inputSources.pop()")
  press(v,"tab:net")
  point="""([x,y])=>{const k=deskPlane(),q=add(add(k.c,k.r,(x/DW-.5)*dw),k.u,(.5-y/DH)*dh),w=xf(place(desk),q,1),d=norm(sub(w,[H.x+.1,H.y-.2,H.z]));C.yaw=Math.atan2(-d[0],-d[2]);C.pitch=Math.asin(d[1])}"""
  fire="""t=>{const e=new Event(t);e.frame=SS.fr();e.inputSource=SS.inputSources[0];SS.dispatchEvent(e)}"""
  at="xf(place(desk),deskPlane().c,1)"
  for name,xy,on,off in (("bar",[600,962],"selectstart","selectend"),("grip",[500,300],"squeezestart","squeezeend")):
    v.evaluate(point,xy);v.wait_for_timeout(200);b0=v.evaluate(at);v.evaluate(fire,on);v.wait_for_timeout(200);held=v.evaluate(at);v.evaluate("C.yaw+=.6;C.pitch+=.35");v.wait_for_timeout(400)
    if on=="selectstart":v.evaluate("SS.click()")
    v.evaluate(fire,off);v.wait_for_timeout(200);after=v.evaluate(at);v.evaluate("C.yaw-=.4");v.wait_for_timeout(300)
    ck("grab "+name,max(abs(x-y) for x,y in zip(b0,held))<.02 and max(abs(x-y) for x,y in zip(b0,after))>.2 and v.evaluate(at)==after and v.evaluate("tab")=="net")
  want=v.evaluate("panel");press(v,"room",1200);ck("switch to room view",v.evaluate("see&&!!xr&&SS.k==='immersive-ar'"));ck("keeps menu place, no guide again",max(abs(x-y) for x,y in zip(want,v.evaluate("panel")))<.01 and v.evaluate("tour")==-1)
  press(v,"tab:map");press(v,"page:saves");press(v,"compare",300);ck("later session asks to line up",v.evaluate("count&&count.why")=="line up");v.wait_for_timeout(4500);ck("then compares",v.evaluate("!!cmp"));press(v,"stopcmp")
  press(v,"centre");ck("recentre",v.evaluate("panel.join()===DESK0.join()&&wristAt===null&&!memory('wrist')"))
  press(v,"tab:pc");press(v,"check",300);ck("checking",v.evaluate("chk.busy"));v.wait_for_function("!chk.busy",timeout=70000);ck("checked in VR",v.evaluate("!chk.failed&&chk.near===-40&&chk.wifi<-40&&page==='check'"),v.evaluate("JSON.stringify([chk,setup()])"))
  # stutter recorder, on the simulated radio
  press(v,"tab:pc");press(v,"page:rec");press(v,"recstart",4000);open(LOG,"a").write(time.strftime("%a %b %d %Y %H:%M:%S")+".100000 [Info] - frame 7 was entirely dropped\n");v.wait_for_timeout(4000);ck("recording",v.evaluate("rec.on&&rec.secs>=3&&rec.events&&rec.log"),v.evaluate("JSON.stringify([rec.secs,rec.typical,rec.source,rec.buckets.length])"));press(v,"recstop",2000);ck("stopped",not v.evaluate("rec.on"))
  press(v,"exit");ck("exit",v.evaluate("xr===null"))
  hits=[];v.route("**/api/quit",lambda q:(hits.append(q.request.method),q.fulfill(json={})));v.evaluate("window.close=()=>{window.shut=true}")
  v.click("#vr");v.wait_for_timeout(1200);v.evaluate("act('tab:net')");v.wait_for_timeout(300);open("/tmp/vrdesk.png","wb").write(base64.b64decode(v.evaluate("dx.canvas.toDataURL()").split(",")[1]))
  press(v,"quit",600);ck("quit from VR",hits==["POST"] and v.evaluate("xr===null&&window.shut===true"),hits)
  r=pg(1800,900,True);r.add_init_script(seen);r.goto("file://"+os.path.abspath("src/index.html")+"#3d");r.wait_for_timeout(1500)
  r.evaluate("(()=>{const o=gl.clearColor.bind(gl);window.dimSeen=[];gl.clearColor=(x,y,z,a)=>{if(see){dimSeen.push(a);const k=.75*(1-a);o(x+k,y+k,z+k,1)}else o(x,y,z,a)}})()")
  r.click("#ar");r.wait_for_timeout(1200);r.evaluate("H.yaw=.15;H.pitch=-.12");r.wait_for_timeout(400);r.screenshot(path="test/ar.png")
  got=[r.evaluate("dimSeen.at(-1)")]
  for i in range(3):press(r,"room");got.append(r.evaluate("dimSeen.at(-1)"))
  ck("dimming in networks",got==[.6,0,.95,.6],got)
  press(r,"tab:map");got=[r.evaluate("dimSeen.at(-1)")];press(r,"room");got.append(r.evaluate("dimSeen.at(-1)"));ck("dimming in room map",got==[0,.45],got);ck("remembered",r.evaluate("memory('mapDim')")==1)
  b.close()
 import urllib.request as u
 def st(h):
  try:return u.urlopen(u.Request("http://127.0.0.1:47813/api/state",headers=h)).status
  except Exception as e:return e.code
 print("guard",st({}),st({"Host":"evil.com"}),st({"Origin":"http://evil.com"}))
finally: srv.terminate()
