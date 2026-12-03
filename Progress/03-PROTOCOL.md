# Wire protocol (`vncguard.v1`)

Last updated: 2026-12-02 00:05

The iOS agent speaks exactly the protocol the Android agent and
`Our_version/vnc_controll.py` already use. Nothing in this document is
iOS-specific unless it says so.

## Transports

| Mode | URL | Notes |
| --- | --- | --- |
| HTTPS/WSS | `wss://host:8443/agent` | default; TLS protects the stream, so frames are not double-encrypted |
| HTTP/WS | `ws://host:8080/agent` | plain transport; app-layer AES-GCM is negotiated |
| Raw TCP | `tcp://host:9443` | 4-byte length prefix, app-layer AES-GCM |

- WebSocket path `/agent`, subprotocol `vncguard.v1`.
- Browser UI: `https://host:8443/ui` (served by the controller).
- WebSocket messages: binary = `[type:1][payload]`; text = JSON (treated as
  type 1). TCP messages: `[len:4 BE][type:1][payload]`, where `len` counts
  the type byte plus payload.
- Maximum frame payload: 16 MiB. Anything larger is a protocol error and the
  link is closed.

## Frame types

| # | Name | Payload |
| --- | --- | --- |
| 1 | JSON | UTF-8 JSON object |
| 2 | SCREEN | `[seq:4][w:4][h:4][ts:8][jpeg]`, big-endian |
| 3 | FILE_UP | `[tidlen:1][tid][offset:8][data]` |
| 4 | FILE_DOWN | same layout as FILE_UP |
| 5 | PING | unused (JSON ping is used) |
| 6 | PONG | unused |
| 7 | ENC | `[nonce:12][ciphertext][tag:16]` around `[innerType:1][payload]` |
| 8 | AUDIO | `[rate:2 BE][channels:1][bits:1][pcm]` |

## Handshake

```
server → {"t":"auth","nonce":"<base64 32 bytes>"}
client → {"t":"hello","v":1,
          "proof":"<hex HMAC-SHA256(authKey, nonce)>",
          "client_nonce":"<base64 32 bytes>",
          "instance":"<uuid>",
          "device":{...}, "caps":[...], "limits":{...}}
server → {"t":"hello_ack","session":"...","server":"...","secure":true,
          "server_nonce":"<base64 32 bytes>"}     // server_nonce only if secure
```

- `authKey = PBKDF2-HMAC-SHA256(password, "vncguard-auth-v1", 120000, 32)`.
- `secure` is true on ws/tcp and false on wss (TLS already encrypts).
- When `secure` is true both sides derive
  `sessionKey = HKDF-SHA256(authKey, salt = clientNonce ‖ serverNonce,
  info = "vncguard-session-v1", 32)` and wrap every frame as type 7.
- AES-256-GCM nonce: `[dir:4 BE][counter:8 BE]`, dir 1 = client→server,
  2 = server→client, counter starts at 0 and increments per frame. AAD is
  `vncguard-frame-v1`. The receiver rejects a frame whose nonce does not
  match its expected counter.
- A wrong password gets `{"t":"error","error":"auth failed"}` and the client
  retries every 30 s instead of every second.

The iOS agent also accepts `hello_ack` with `secure:false` and continues in
plaintext over TLS.

## Commands

Request: `{"id":"c…","cmd":"name","args":{...}}`

Response: `{"id":"c…","ok":true,"done":true,"data":{...}}` or
`{"id":"c…","ok":false,"error":"..."}`. `data.ok` may repeat the status for
commands that return structured results; the controller checks both.

Events (unsolicited): `{"event":"name","data":{...}}`, broadcast to every
ready link of the agent.

Fast-path commands (handled on the receive thread, never queued):
`screen_ack`, `file_put`, `file_get`, `file_end`, `file_cancel`, `cancel`,
`ping`.

### Supported on iOS

`info`, `log`, `ping2`, `screenshot`, `screen_start`, `screen_stop`,
`screen_info`, `render_start`, `render_stop`, `camera`,
`camera_render_start`, `camera_render_stop`, `mic_live_start`, `mic_stop`,
`mic_record`, `mic_video_start`, `mic_video_record`, `mic_video_stop`,
`file_list`, `file_stat`, `file_read`, `file_write`, `file_delete`,
`file_mkdir`, `file_rename`, `file_zip`, `file_search`, `battery`,
`permissions`, `contacts`, `location`, `location_status`, `apps`,
`app_details`, `app_open`, `clipboard_get`, `clipboard_set`, `open_url`,
`vibrate`, `find`, `find_stop`, `notification_send`, `photos`,
`photo_export`, `brightness`, `wifi`, `servers`, `server_add`,
`server_remove`, `server_toggle`, `password`, `restart`, `stop`,
`open_settings`.

### Explicitly unsupported (returns `{"ok":false,"unsupported":true}`)

`shell*`, `exec`, `upex`, `sms*`, `calls`, `notifications`,
`notification_dismiss`, `input`, `ime_*`, `icon`, `stealth`, `guard`,
`app_install*`, `app_uninstall`, `app_force_stop`, `app_enable`,
`app_disable`, `volume`, `toast`, `wake`, `lock`, `reboot`, `wipe`, `logcat`,
`settings_get`, `mobile_data`, `admin_status`, `add_admin`, `device_owner*`,
`camera_disabled`, `uninstall_blocked`.

The error text explains the OS restriction; the controller hides these
controls for `platform:"ios"` and shows the message if one is invoked.

### iOS result notes

- `screen_start`: first call returns `{"ok":false,"needs_consent":true}` and
  the picker is presented on the device. On iOS 18–26 it asks the user to
  start the Control Center broadcast instead. The controller turns this into
  the `needs_consent` event and banner.
- `screen_start` after consent returns `{ok, w, h, fps, quality, window}`.
- `camera_render_start` returns `{ok, facing, interval_ms, quality,
  max_width}`.
- `mic_live_start` returns `{ok, mode:"live", rate:16000, channels:1,
  bits:16}`.
- `mic_record` returns `{ok, path, name, size, seconds, recorded, rate,
  channels, bits}`; the controller downloads `path` and deletes it.
- `mic_video_record` returns `{ok, path, name, size, seconds, facing, w, h}`.
- `camera` returns `{ok, jpeg_b64, w, h, facing}`.
- `screenshot` returns `{ok, w, h, jpeg_b64}` only while a screen stream is
  live (the last frame, at most 5 s old).
- `contacts` returns `{ok, contacts:[{name, number, type, label,
  contact_id}], count}`.
- `location` returns `{ok, lat, lon, accuracy, provider:"ios", time,
  age_ms, altitude, speed, bearing}`.
- `apps` returns `{ok, apps:[{package,label,system,enabled}], count,
  limited:true}` unless `LSApplicationWorkspace` exists (TrollStore).
- `servers` returns `{ok, servers:[{id,name,type,host,port,pin,insecure,
  enabled,state,session,error}], max:5}`.

## Screen flow control

Each subscriber starts with a credit of 2. The agent sends a type 2 frame
only when credit > 0 and decrements it; the controller replies
`{"cmd":"screen_ack","args":{"seq":N}}` as soon as the frame is decoded,
which restores one credit. If the browser is slow, frames are dropped rather
than queued, so the viewer always sees "now".

## File transfer

### Download (controller pulls)

1. `file_get {path, offset?}` → `{ok, tid, name, path, size, offset}`.
2. Agent streams type 4 frames in 256 KiB chunks, at most 4 unacknowledged.
3. Controller acks each: `{"t":"ack","kind":"down","tid":"…","offset":N}`.
4. Agent finishes with `{"t":"file_done","tid","size","path"}` or
   `{"t":"file_error","tid","error"}`.

### Upload (controller pushes)

1. `file_put {tid, path, size, offset?, sha256?}` →
   `{ok, tid, offset, path}`. The agent writes `<path>.vncguard-part` and
   resumes from `offset` (0 truncates).
2. Controller sends type 3 frames; the agent acks every chunk with
   `{"t":"ack","kind":"up","tid","offset":N}`.
3. `file_end {tid, sha256}` → verifies size (and hash when given), renames
   the part file over the destination, returns `{ok, path, size, sha256}`.
   On a mismatch the part file is kept so the transfer can resume.

## `hello` device payload (iOS)

```
platform: "ios"
os, ios:  "27.2.1"
model, product, hardware: "iPhone17,1" (hw.machine)
device:  UIDevice.model ("iPhone")
name:    user-set device name
instance: stable UUID from NSUserDefaults
screen:  {w,h,dpi,scale,rotation,locked:false}
battery: {level,status,plugged}
storage: {total,free,path}
memory:  {total,avail}
network: {connected,type,metered}
ips:     [IPv4…]
perms:   {camera,mic,photos,contacts,location} as raw OS status codes
caps:    ["screen","camera","mic","files","contacts","location",
          "clipboard","find","apps","battery","open_url","screenshot"]
limits:  {platform:"ios", screen:"consent", camera:"foreground",
          mic:"background", shell:"restricted", sms:"no", calls:"no",
          notifications:"local", input:"no", apps:"limited", admin:"no",
          device_owner:"no", uninstall:"no", boot:"no",
          background:"audio"}
```

## Keep-alive

JSON `{"t":"ping","ts":ms}` → `{"t":"pong","ts":ms}` every 10 s from the
agent; the controller also sends its own pings. Either side treats 45 s of
silence as a dead link. RTT is reported in `servers` as `rtt` (ms).
