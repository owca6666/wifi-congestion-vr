"""The headset app's normal window: its pages, buttons and charts, and in and out of the room map in VR. Needs playwright.

Run from the repo root: PATH=$PWD/test/bin:$PATH python3 test/test_window.py
"""
import os,subprocess,sys,tempfile,time
from playwright.sync_api import sync_playwright
MOCK=open("test/test_page.py",encoding="utf-8").read().split('MOCK="""')[1].split('"""')[0]     # the simulated headset
def ck(name,ok,info=""):print("ok  " if ok else "FAIL",name,info)
srv=subprocess.Popen([sys.executable,"src/server.py","--no-browser"],env=dict(os.environ,HOME=tempfile.mkdtemp()));time.sleep(1)
try:
 with sync_playwright() as p:
  b=p.chromium.launch(args=["--use-gl=angle","--use-angle=swiftshader","--enable-unsafe-swiftshader"])
  def pg(w,h,mock=False):
    c=b.new_page(viewport={"width":w,"height":h});c.on("pageerror",lambda e:print("ERR",e));c.on("console",lambda m:print("CON",m.text) if m.type in("error","warning") else 0)
    if mock:c.add_init_script(MOCK)
    return c
  def go(q,t):q.click("[data-tab=%s]"%t);q.wait_for_timeout(300);return q.inner_text("#body")
  # example data
  a=pg(1440,950);a.goto("file://"+os.path.abspath("src/index.html"));a.wait_for_timeout(1500)
  t=a.inner_text("#body");ck("opens on what to fix",t.startswith("What to fix"),t[:80]);ck("says it's an example","Example data" in a.inner_text("#status"));ck("no VR note outside the room map",not a.query_selector("#msg"))
  ck("a chart for each band",a.locator("#body svg").count()==3);ck("every network is listed",a.locator("tr[data-ap]").count()==a.evaluate("S.aps.length"))
  a.locator("#body svg").first.locator("path[data-ap]").last.hover();ck("pointing at a network shows its details","Signal:" in a.inner_text("#nettip"));ck("and marks it in the list",a.locator("tr.hot").count()==1)
  a.click("#b-names");a.wait_for_timeout(300);ck("no real names while hidden",not a.evaluate("S.aps.some(x=>x.ssid&&$('app').innerHTML.includes(x.ssid))"));a.click("#b-names")
  t=go(a,"pc");ck("PC link gives the steps","Restart the Steam Frame" in t,t[:80]);a.click("#b-check");a.wait_for_timeout(1500);ck("check my setup","Ready" in a.inner_text("#body"))
  t=go(a,"rec");ck("stutters",t.startswith("4 stutters") and "Compared with" in t,t[:80]);a.click("#m1");a.wait_for_timeout(300);ck("picks one from the list","The stutter at 10:12" in a.inner_text("#body"));ck("keeps the focus",a.evaluate("document.activeElement.id")=="m1")
  r=a.locator("#rec").bounding_box();x=lambda s:r["x"]+r["width"]*(84+848*s/1440)/940;y=r["y"]+r["height"]*.4
  a.mouse.move(x(290),y);ck("pointing at the chart",a.inner_text("#tip").startswith("4:") and "Stutter:" in a.inner_text("#tip"),a.inner_text("#tip"));a.mouse.click(x(1130),y);a.wait_for_timeout(300);ck("clicking the chart picks the nearest",a.evaluate("moment")==3)
  ck("room map explains itself without VR","VR isn't available" in go(a,"map") and not a.is_visible("#vr"));ck("settings","Record every PC stream" in go(a,"more"))
  for w in (420,800,1149,1150,1440,2560):
    a.set_viewport_size({"width":w,"height":900})
    for t in ("net","pc","rec","map","more"):
      go(a,t);s=a.evaluate("[$('app').scrollWidth,$('app').clientWidth]")
      if s[0]>s[1]:ck("fits the window",False,[w,t,s])
  a.evaluate("S.aps=[];S.error='No Wi-Fi adapter was found.';link=null;rebuild()");ck("says when it can't scan","Can't scan for Wi-Fi" in go(a,"net") and "No Wi-Fi adapter" in a.inner_text("#body"))
  # the real server, and the room map in VR
  v=pg(1440,950,True);lag=[];v.on("request",lambda q:lag.append(1) if q.url.endswith("/api/lag") else 0);v.goto("http://localhost:47813/");v.wait_for_timeout(5000)
  ck("live networks",v.locator("tr[data-ap]").count()==v.evaluate("S.aps.length")>0)
  go(v,"more");v.click("#b-autorec");v.wait_for_timeout(600);on=v.evaluate("S.autorec");v.click("#b-autorec");v.wait_for_timeout(600);ck("record every stream on, then off",on is True and v.evaluate("S.autorec") is False)
  go(v,"net");v.click("#b-pause");v.wait_for_timeout(500);ck("pause",v.evaluate("S.paused") and "paused" in v.inner_text("#status"));v.click("#b-pause");v.wait_for_timeout(500)
  go(v,"rec");v.click("#b-recstart");v.wait_for_timeout(5000);ck("recording shows live","Recording for" in v.inner_text("#body") and v.evaluate("rec.secs")>=2);v.click("#b-recstop");v.wait_for_timeout(2500);ck("stopped",not v.evaluate("rec.on") and v.is_visible("#b-recstart"))
  go(v,"map");ck("no latency checks from the window",not lag);v.click("#ar");v.wait_for_timeout(1500);ck("opens the room map in VR",v.evaluate("!!xr&&see&&mode==='map'&&tab==='map'"));ck("guide starts at the map",v.evaluate("tour")==2)
  v.evaluate("act('upno')")
  for i in range(5):v.evaluate("H.x+=.5;H.z-=.3");v.wait_for_timeout(1000)
  v.evaluate("act('save')");v.wait_for_timeout(4600);v.evaluate("act('exit')");v.wait_for_timeout(500);n=len(lag);t=v.inner_text("#body")
  ck("back in the window, with the map",v.evaluate("xr===null&&maps.length===1") and "Map from" in t and v.locator("#body svg rect").count()>=4,t[-160:]);v.wait_for_timeout(1500);ck("latency checks end with VR",n>0 and len(lag)-n<=1,[n,len(lag)])
  v.click("#b-metric");v.wait_for_timeout(300);ck("map of latency","milliseconds" in v.inner_text("#body"));v.click("#b-delete");v.wait_for_timeout(300);ck("map deleted",v.evaluate("maps.length")==0)
  v.evaluate("void(navigator.xr.requestSession=async()=>{throw Error('busy')})");v.click("#vr");v.wait_for_timeout(400);ck("says when VR doesn't start, and lets scans carry on","VR didn't start" in v.inner_text("#msg") and v.evaluate("mode")=="spectrum")
  hits=[];v.route("**/api/quit",lambda q:(hits.append(1),q.fulfill(json={})));v.evaluate("void(window.close=()=>{})");v.click("[data-act=quit]");v.wait_for_timeout(300);v.evaluate("dirty=true");v.wait_for_timeout(300);ck("quit",hits==[1] and "has closed" in v.inner_text("body"))
  b.close()
finally: srv.terminate()
