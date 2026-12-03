#!/usr/bin/env python3
"""Patch vnc_controll.py so one controller serves Android and iOS agents."""
import sys

P = "/home/boss/Music/VNC_For_Android/VNC_For_IOS/Our_version/vnc_controll.py"
s = open(P, encoding="utf-8").read()
orig = s

def rep(old, new, count=1):
    global s
    n = s.count(old)
    if n != count:
        raise SystemExit("expected %d occurrence(s), found %d for:\n%r" % (count, n, old[:160]))
    s = s.replace(old, new)

# ---------------------------------------------------------------- Python side
rep('''            "name": self.device.get("name") or self.device.get("model") or "Android",
            "model": self.device.get("model", ""),
            "manufacturer": self.device.get("manufacturer", ""),
            "android": self.device.get("android", ""),''',
'''            "name": self.device.get("name") or self.device.get("model")
                    or ("iPhone" if self.device.get("platform") == "ios" else "Android"),
            "model": self.device.get("model", ""),
            "manufacturer": self.device.get("manufacturer", ""),
            "platform": self.device.get("platform", "android"),
            "os": self.device.get("os", ""),
            "android": self.device.get("android", ""),
            "caps": self.device.get("caps", []),
            "limits": self.device.get("limits", {}),''')

rep('''            print("%s %d) %-24s %-10s %s  %s" % (
                mark, i + 1, d.get("name", "?")[:24], d.get("transport", "?"),
                d.get("android", "?"), d.get("id", "")))''',
'''            os_name = ("iOS " + str(d.get("os", "?"))) if d.get("platform") == "ios" \\
                else ("Android " + str(d.get("android", "?")))
            print("%s %d) %-24s %-10s %s  %s" % (
                mark, i + 1, d.get("name", "?")[:24], d.get("transport", "?"),
                os_name, d.get("id", "")))''')

rep('description="VNC Guard controller (Android agent + browser UI).",',
    'description="VNC Guard controller (Android + iOS agents, browser UI).",')

rep('print("  Password is set on the Android device; this PC stores only the")',
    'print("  Password is set on the device; this PC stores only the")')

# ---------------------------------------------------------------- CSS
rep('@media(max-width:820px){',
    '.ios .android-only{display:none!important}\n@media(max-width:820px){')

# ---------------------------------------------------------------- HTML markers
rep('<button class="tabbtn" data-tab="shell">Shell</button>',
    '<button class="tabbtn android-only" data-tab="shell">Shell</button>')
rep('<section class="tab" id="tab-shell">',
    '<section class="tab android-only" id="tab-shell">')
rep('<div class="controls">', '<div class="controls android-only">')
rep('<div class="controls" style="margin-top:6px">',
    '<div class="controls android-only" style="margin-top:6px">')
rep('''          <div class="row" style="margin-top:8px">
            <input id="textinput"''',
'''          <div class="row android-only" style="margin-top:8px">
            <input id="textinput"''')
rep('<button id="btnwake">Wake</button>',
    '<button id="btnwake" class="android-only">Wake</button>')
rep('<button class="active" data-msg="sms">SMS</button>',
    '<button class="active android-only" data-msg="sms">SMS</button>')
rep('<button data-msg="calls">Call log</button>',
    '<button class="android-only" data-msg="calls">Call log</button>')
rep('<div id="msg-sms">', '<div id="msg-sms" class="android-only">')
rep('<div id="msg-calls" style="display:none">',
    '<div id="msg-calls" class="android-only" style="display:none">')
rep('<button data-action="wake">Wake</button>',
    '<button data-action="wake" class="android-only">Wake</button>')
rep('<button data-action="lock">Lock</button>',
    '<button data-action="lock" class="android-only">Lock</button>')
rep('<button data-action="admin_status">Admin</button>',
    '<button data-action="admin_status" class="android-only">Admin</button>')
rep('<button data-action="device_owner">Owner</button>',
    '<button data-action="device_owner" class="android-only">Owner</button>')
rep('<button data-action="device_owner_set" title="Grant device owner (adb or root; the phone must have no accounts)">Become owner</button>',
    '<button data-action="device_owner_set" class="android-only" title="Grant device owner (adb or root; the phone must have no accounts)">Become owner</button>')
rep('<button data-action="device_owner_clear" title="Give up device owner">Drop owner</button>',
    '<button data-action="device_owner_clear" class="android-only" title="Give up device owner">Drop owner</button>')
rep('''            <div class="row" style="margin-top:8px">
              <button data-settings="accessibility">Accessibility</button>''',
'''            <div class="row android-only" style="margin-top:8px">
              <button data-settings="accessibility">Accessibility</button>''')
rep('<button data-action="notifications">Notifications</button>',
    '<button data-action="notifications" class="android-only">Notifications</button>')
rep('<button data-action="logcat">Logcat</button>',
    '<button data-action="logcat" class="android-only">Logcat</button>')
rep('''            <div class="row">
              <button data-action="vol_up">Vol +</button>''',
'''            <div class="row android-only">
              <button data-action="vol_up">Vol +</button>''')
rep('<button data-action="notification_send">Test notification</button>',
    '<button data-action="notification_send" class="android-only">Test notification</button>')
rep('''          <div class="card">
            <h3>Stealth</h3>''',
'''          <div class="card android-only">
            <h3>Stealth</h3>''')
rep('<label class="primary" style="display:inline-block;padding:7px 10px;border-radius:7px;cursor:pointer">Install APK<input id="appupload"',
    '<label class="primary android-only" style="display:inline-block;padding:7px 10px;border-radius:7px;cursor:pointer">Install APK<input id="appupload"')

# ---------------------------------------------------------------- JS helpers
rep('''function agent(name,args){if(!S.selected){toast('Select a device first');return;}send({cmd:'agent',name:name,args:args||{}});}
function defaultDir(){return S.filesPath||'/sdcard/Download';}
function joinPath(dir,name){dir=String(dir||'').replace(/\\/+$/,'');return dir?dir+'/'+name:'/'+name;}
function parentPath(p){p=String(p||'/sdcard/Download').replace(/\\/+$/,'');const i=p.lastIndexOf('/');return i<=0?'/':p.slice(0,i);}''',
'''function agent(name,args){if(!S.selected){toast('Select a device first');return;}send({cmd:'agent',name:name,args:args||{}});}
function platformOf(d){d=d||S.devices.find(x=>x.id===S.selected)||{};return d.platform||(d.limits&&d.limits.platform)||'android';}
function isIOS(){return platformOf()==='ios';}
function defaultDir(){return S.filesPath||(isIOS()?'':'/sdcard/Download');}
function joinPath(dir,name){dir=String(dir||'').replace(/\\/+$/,'');if(!dir)return isIOS()?name:'/'+name;return dir+'/'+name;}
function parentPath(p){
  if(isIOS()){p=String(p==null?'':p).replace(/\\/+$/,'');if(!p)return '';const i=p.lastIndexOf('/');return i<=0?'':p.slice(0,i);}
  p=String(p||'/sdcard/Download').replace(/\\/+$/,'');const i=p.lastIndexOf('/');return i<=0?'/':p.slice(0,i);
}
function applyPlatform(dev){
  dev=dev||S.devices.find(x=>x.id===S.selected)||{};
  const ios=(dev.platform||(dev.limits&&dev.limits.platform))==='ios';
  document.body.classList.toggle('ios',ios);
  const ph=$('#screenplaceholder');
  if(ph)ph.innerHTML='Start screen sharing to see the device.<br><span class="muted">'+
    (ios?'iOS asks for screen-capture permission the first time you start it.':'Android asks for consent on the device.')+'</span>';
  const fp=$('#filepath');if(fp)fp.placeholder=ios?'Documents (leave empty for the app folder)':'/sdcard/Download';
  if(ios&&S.msgTab==='sms')showMsgTab('contacts');
}''')

rep('function updateHeader(){const d=S.devices.find(x=>x.id===S.selected);$(\'#title\').textContent=d?(d.name||d.model||d.id):\'No device selected\';}',
    'function updateHeader(){const d=S.devices.find(x=>x.id===S.selected);$(\'#title\').textContent=d?(d.name||d.model||d.id):\'No device selected\';applyPlatform(d);}')

# ---------------------------------------------------------------- device card
rep('''    el.innerHTML='<div class="name">'+esc(d.name||d.model||'Android')+'</div><div class="meta">'+esc(d.transport||'')+' · Android '+esc(d.android||'?')+' · '+esc((d.ips&&d.ips[0])||d.id)+'</div>';''',
'''    const osName=d.platform==='ios'?('iOS '+esc(d.os||'?')):('Android '+esc(d.android||'?'));
    el.innerHTML='<div class="name">'+esc(d.name||d.model||(d.platform==='ios'?'iPhone':'Android'))+'</div><div class="meta">'+esc(d.transport||'')+' · '+osName+' · '+esc((d.ips&&d.ips[0])||d.id)+'</div>';''')

# ---------------------------------------------------------------- info panel
rep('''  add('Name',d.name);add('Model',d.manufacturer+' '+d.model);add('Android',d.android+' (SDK '+d.sdk+')');
  add('Root',d.root?'yes':'no');add('Device admin',d.admin?'yes':'no');add('Accessibility',d.accessibility?'yes':'no');
  add('Notification access',d.notification_access?'yes':'no');add('All files',d.all_files?'yes':'no');''',
'''  const ios=(d.platform||(d.limits&&d.limits.platform))==='ios';
  add('Name',d.name);add('Model',((d.manufacturer||'')+' '+(d.model||'')).trim());
  if(ios){add('iOS',d.os||'?');}
  else{
    add('Android',d.android+' (SDK '+d.sdk+')');
    add('Root',d.root?'yes':'no');add('Device admin',d.admin?'yes':'no');add('Accessibility',d.accessibility?'yes':'no');
    add('Notification access',d.notification_access?'yes':'no');add('All files',d.all_files?'yes':'no');
  }''')

# ---------------------------------------------------------------- app actions
rep('''    const stop=document.createElement('button');stop.className='small';stop.textContent='Stop';stop.onclick=()=>agent('app_force_stop',{package:a.package});act.appendChild(stop);
    const info=document.createElement('button');info.className='small';info.textContent='Info';info.onclick=()=>agent('app_details',{package:a.package});act.appendChild(info);
    if(!a.system){const un=document.createElement('button');un.className='small danger';un.textContent='Uninstall';un.onclick=()=>{if(confirm('Uninstall '+a.package+'?'))agent('app_uninstall',{package:a.package});};act.appendChild(un);}''',
'''    if(!isIOS()){
      const stop=document.createElement('button');stop.className='small';stop.textContent='Stop';stop.onclick=()=>agent('app_force_stop',{package:a.package});act.appendChild(stop);
      const info=document.createElement('button');info.className='small';info.textContent='Info';info.onclick=()=>agent('app_details',{package:a.package});act.appendChild(info);
      if(!a.system){const un=document.createElement('button');un.className='small danger';un.textContent='Uninstall';un.onclick=()=>{if(confirm('Uninstall '+a.package+'?'))agent('app_uninstall',{package:a.package});};act.appendChild(un);}
    }''')

# ---------------------------------------------------------------- file defaults
rep("$('#uploadtarget').textContent=S.filesPath?('Uploads go to: '+S.filesPath):'Uploads go to: /sdcard/Download';",
    "$('#uploadtarget').textContent=S.filesPath?('Uploads go to: '+S.filesPath):('Uploads go to: '+(isIOS()?'the app Documents folder':'/sdcard/Download'));")
rep("src=src||S.filesPath||'/sdcard/Download';",
    "src=src||S.filesPath||(isIOS()?'':'/sdcard/Download');")

# ---------------------------------------------------------------- control gating
rep('''function setControl(on){
  S.control=!!on;
  const h=$('#screenhint');
  if(h)h.textContent=on''',
'''function setControl(on){
  S.control=!!on;
  const h=$('#screenhint');
  if(h&&isIOS())h.textContent='View only — iOS does not allow remote taps, swipes or typing in other apps. Use the phone to interact.';
  else if(h)h.textContent=on''')
rep('''function canControl(){
  if(!S.selected){toast('Select a device first');return false;}''',
'''function canControl(){
  if(!S.selected){toast('Select a device first');return false;}
  if(isIOS()){toast('iOS does not allow remote taps, swipes or typing');return false;}''')

open(P, "w", encoding="utf-8").write(s)
print("patched: %d -> %d bytes" % (len(orig), len(s)))
