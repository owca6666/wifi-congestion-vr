"""Drives the page with a simulated headset. Needs playwright.

Run from the repo root: PATH=$PWD/test/bin:$PATH python3 test/test_page.py
"""
import os,subprocess,sys,time
from playwright.sync_api import sync_playwright
srv=subprocess.Popen([sys.executable,"src/server.py","--no-browser"]);time.sleep(1)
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
  a=pg(1400,850);a.goto("file://"+os.path.abspath("src/index.html"));a.wait_for_timeout(1500);a.screenshot(path="test/demo.png")
  a.evaluate("yaw=-1.75;pitch=-.02");a.wait_for_timeout(600);a.screenshot(path="test/demo24.png")
  a.evaluate("yaw=0;pitch=-.45;act('mode')");a.wait_for_timeout(600);a.screenshot(path="test/map.png")
  a.evaluate("act('metric')");a.wait_for_timeout(500);a.screenshot(path="test/lag.png")
  a.evaluate("act('mode');yaw=1.45;pitch=-.05");a.wait_for_timeout(600);a.screenshot(path="test/six.png")
  a.evaluate("yaw=0;pitch=-.45");a.wait_for_timeout(600);a.screenshot(path="test/desk.png")
  a.evaluate("act('guide')");a.wait_for_timeout(400);a.screenshot(path="test/guide.png");print("guide",a.evaluate("JSON.stringify(pcOptions())"))
  a.evaluate("S.pc.freq=5975;S.pc.centre=5985;S.pc.width=80;S.pc.channel=5;rebuild()");a.wait_for_timeout(400);a.screenshot(path="test/guide80.png");print("80",a.evaluate("[pcOptions().list.map(x=>x.ch),pcOptions().best.ch,pcOptions().move]"))
  for js in ("S.pc.freq=null","S.pc.freq=5180","S.pc=null"):a.evaluate(js+";rebuild()");a.wait_for_timeout(200);print(js,a.evaluate("[pcOptions(),buttons.map(b=>b.id)]"))
  l=pg(1400,850);l.goto("http://localhost:47813/");l.wait_for_timeout(5000);print("title",l.title());print("live",l.evaluate("[S.aps.length,link&&link.bssid,S.error,mine().ssid,advise(BANDS[0]).text]"));l.screenshot(path="test/live.png")
  v=pg(1800,900,True);v.goto("http://localhost:47813/");v.wait_for_timeout(3000);v.click("#vr");v.wait_for_timeout(1200);v.screenshot(path="test/xr.png")
  # aim the controller at each button and press it
  print("btns",v.evaluate("buttons.map(b=>b.id)"))
  aim="""id=>{const b=buttons.find(b=>b.id===id),k=deskPlane(),q=add(add(k.c,k.r,((b.x+b.w/2)/DW-.5)*dw),k.u,(.5-(b.y+b.h/2)/DH)*dh),w=xf(place(desk),q,1),d=norm(sub(w,[H.x+.1,H.y-.2,H.z]));C.yaw=Math.atan2(-d[0],-d[2]);C.pitch=Math.asin(d[1]);SS.click()}"""
  v.evaluate(aim,"pause");v.wait_for_timeout(500);print("paused",v.evaluate("S.paused"))
  v.evaluate(aim,"mode");v.wait_for_timeout(300);print("mode",v.evaluate("mode"))
  for i in range(6):
    v.evaluate("H.x+=.5;H.z-=.3");v.wait_for_timeout(1100)
  print("tiles",v.evaluate("tiles.size"),"lag",v.evaluate("JSON.stringify(lag)"));v.wait_for_timeout(3500);v.evaluate(aim,"metric");v.wait_for_timeout(300);print("metric",v.evaluate("metric"),"lag tiles",v.evaluate("[...tiles.values()].filter(t=>t.lags.length).map(t=>t.lags)"));v.evaluate("H.pitch=-.6");v.wait_for_timeout(300);v.screenshot(path="test/xrmap.png")
  # grab the desk by its bar, move it, let go; then the same with the grip on the desk itself
  v.evaluate(aim,"mode");v.wait_for_timeout(400)
  point="""([x,y])=>{const k=deskPlane(),q=add(add(k.c,k.r,(x/DW-.5)*dw),k.u,(.5-y/DH)*dh),w=xf(place(desk),q,1),d=norm(sub(w,[H.x+.1,H.y-.2,H.z]));C.yaw=Math.atan2(-d[0],-d[2]);C.pitch=Math.asin(d[1])}"""
  fire="""t=>{const e=new Event(t);e.frame=SS.fr();e.inputSource=SS.inputSources[0];SS.dispatchEvent(e)}"""
  for name,xy,on,off in (("bar",[600,872],"selectstart","selectend"),("grip",[500,300],"squeezestart","squeezeend")):
    v.evaluate(point,xy);v.wait_for_timeout(200);b0=v.evaluate("xf(place(desk),deskPlane().c,1)")
    v.evaluate(fire,on);v.wait_for_timeout(200);held=v.evaluate("xf(place(desk),deskPlane().c,1)");v.evaluate("C.yaw+=.6;C.pitch+=.35");v.wait_for_timeout(400)
    if name=="bar":v.evaluate("H.yaw=C.yaw;H.pitch=-.1");v.wait_for_timeout(300);v.screenshot(path="test/grab.png")
    if on=="selectstart":v.evaluate("SS.click()")
    v.evaluate(fire,off);v.wait_for_timeout(200);after=v.evaluate("xf(place(desk),deskPlane().c,1)");v.evaluate("C.yaw-=.4");v.wait_for_timeout(300)
    print(name,"start",b0,"no jump",max(abs(a-b) for a,b in zip(b0,held))<.02,"moved",after,"stays",v.evaluate("xf(place(desk),deskPlane().c,1)")==after,"mode",v.evaluate("mode"),"saved",v.evaluate("localStorage.desk"))
  want=v.evaluate("panel");v.evaluate("SS.end()");v.wait_for_timeout(300);v.click("#vr");v.wait_for_timeout(900);print("next session keeps it",max(abs(a-b) for a,b in zip(want,v.evaluate("panel")))<.01,"in view of user",v.evaluate("Math.hypot(...sub(xf(place(desk),deskPlane().c,1),[H.x,H.y,H.z]))"))
  v.evaluate(aim,"mode");v.wait_for_timeout(400);print("button after move -> mode",v.evaluate("mode"));v.evaluate(aim,"mode");v.wait_for_timeout(300)
  v.evaluate(aim,"centre");v.wait_for_timeout(300);print("recentre",v.evaluate("[panel,localStorage.desk]"))
  v.evaluate(aim,"exit");v.wait_for_timeout(300);print("xr after exit",v.evaluate("xr"))
  # passthrough: paint a bright room wherever the headset would show the cameras
  r=pg(1800,900,True);r.goto("file://"+os.path.abspath("src/index.html"));r.wait_for_timeout(1500)
  r.evaluate("(()=>{const o=gl.clearColor.bind(gl);window.dimSeen=[];gl.clearColor=(x,y,z,a)=>{if(see){dimSeen.push(a);const k=.75*(1-a);o(x+k,y+k,z+k,1)}else o(x,y,z,a)}})()")
  r.click("#ar");r.wait_for_timeout(1200);r.evaluate("H.yaw=.15;H.pitch=-.12");r.wait_for_timeout(400);r.screenshot(path="test/ar.png")
  print("ar btns",r.evaluate("buttons.map(b=>b.t)"))
  r.evaluate(aim,"guide");r.wait_for_timeout(400);print("guide open",r.evaluate("guide"));r.evaluate(aim,"guide");r.wait_for_timeout(300)
  for i in range(3):r.evaluate(aim,"room");r.wait_for_timeout(300);print("dim",r.evaluate("dimSeen.at(-1)"))
  r.evaluate(aim,"mode");r.wait_for_timeout(300);print("map dim",r.evaluate("dimSeen.at(-1)"))
  b.close()
 import urllib.request as u
 def st(h):
  try:return u.urlopen(u.Request("http://127.0.0.1:47813/api/state",headers=h)).status
  except Exception as e:return e.code
 print("guard",st({}),st({"Host":"evil.com"}),st({"Origin":"http://evil.com"}))
finally: srv.terminate()
