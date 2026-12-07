## 1.1.0

- App hangs: the UI not answering for `hangThreshold` (3 s) is reported as `AppHang`, even if the app is then closed. Release and profile builds only.
- `BliptraceNavigatorObserver(nameOf:)` keeps ids and tokens in route names on the device.

## 1.0.0

- First release: captures Flutter framework, platform-dispatcher and zone errors.
- Offline disk queue with replay (same `event_id`, so the server drops duplicates).
- Device and app context, navigation breadcrumbs, user id.
- Client-side PII scrub, sampling (errors always kept), size caps.
