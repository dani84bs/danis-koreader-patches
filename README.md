# danis-koreader-patches

A personal collection of independent KOReader userpatches. Each `N-<slug>.lua`
file is its own fix or feature, applied by KOReader's patch loader in
filename order; they don't share state and can be dropped in individually.

## Patches

- `2-beforesleep.lua` — before suspend, turns Wi-Fi on, broadcasts
  `PreSuspendSync` (a Profiles auto-exec trigger: "before sleep, with
  Wi-Fi") so a bound profile can run sync actions, then lets suspend
  proceed once it's given them a grace window to finish.
- `2-sendevent-broadcast-fallback.lua` — makes `Dispatcher:execute` fall
  back to a full broadcast when its normal targeted delivery finds no
  consumer, so a Dispatcher-bound action (e.g. a profile) never silently
  drops just because some dialog was topmost.
- `2-profiles-network-condition.lua` — adds an "if network is connected"
  condition to Profiles' auto-execute-on-document-event conditions.
- `2-fix-dict-unpack-root-strip.lua` — dictionary lookup fix.

## Android setup

`2-beforesleep.lua`'s sync window only works if Android doesn't throttle
KOReader's network access while it's backgrounded. By default, Android
kills a backgrounded app's network connections within a few seconds
(observed: ~5-6s) regardless of any in-app grace period, and there's no
Lua-exposed API in KOReader's Android backend to request an exemption for
this.

Required device setting: **Settings → Apps → KOReader → Battery →
Unrestricted**. Without this, sync actions bound to "before sleep, with
Wi-Fi" (or anything else relying on `PreSuspendSync`) will intermittently
or consistently fail once the app is backgrounded, even though the logs
show them starting normally.

Also worth checking: **Settings → Apps → KOReader → Mobile data & Wi-Fi →
Background data** is allowed.
