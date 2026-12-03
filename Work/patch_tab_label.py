#!/usr/bin/env python3
p = "/home/boss/Music/VNC_For_Android/VNC_For_IOS/Our_version/vnc_controll.py"
s = open(p).read()
old = """  const fp=$('#filepath');if(fp)fp.placeholder=ios?'Documents (leave empty for the app folder)':'/sdcard/Download';
  if(ios&&S.msgTab==='sms')showMsgTab('contacts');"""
new = """  const fp=$('#filepath');if(fp)fp.placeholder=ios?'Documents (leave empty for the app folder)':'/sdcard/Download';
  const msgBtn=document.querySelector('[data-tab="messages"]');
  if(msgBtn)msgBtn.textContent=ios?'Contacts':'Messages';
  if(ios&&S.msgTab==='sms')showMsgTab('contacts');"""
assert s.count(old) == 1
s = s.replace(old, new)
open(p, "w").write(s)
print("tab label updated")
