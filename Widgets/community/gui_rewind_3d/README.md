# 3D Rewind

Rewatch a fight from any angle while spectating a match or watching a replay. The game keeps running unless you pause it separately.

## How to rewind

1. Enable the Picture-in-Picture (PIP) minimap and its history. Switch to full spectator vision and wait a few seconds for history to build up.
2. Click the **◀◀** rewind icon under the replay speed buttons or the rewind icon at the bottom centre when spectating live. You can also press **Ctrl+Shift+F9**. The viewer opens paused about ten seconds back.
3. Drag the timeline to seek. Click **Play/Pause** to start or stop the preview. Right-click the same button to change direction. Move the camera as usual.
4. Click **LIVE** to return to the current frame and live minimap. Press **Esc** to return while restoring the previous minimap mode.

When reviewing the current session, the minimap, recent chat and the watched team's resource bars follow the 3D timeline. In two-sided matches, the Spectator HUD follows it too. A dash means no data was recorded.

White rings mark free metal spots and green rings mark free geothermal vents. Both follow the timeline and your spot display settings.

The player list shows teams and resources at the selected time, even if a team has since resigned. It follows your column, scale and resource bar settings. Votes and the Awards screen are hidden until you exit.

Play forwards to hear nearby shots, explosions and announcer messages. Pausing, dragging the timeline or playing backwards silences the replay effects. Music keeps playing.

Health, construction, shield and EMP bars use BAR's status icons and numbers. A stunned unit shows seconds remaining and a blue electrical effect driven by the recorded EMP value. Nano cubes travel from builders to their targets and a pulsing grid shows construction progress.

With full shadows enabled, the viewer estimates terrain shadows from the cached height map. Historical units, rocks, trees and wrecks cast shadows. With Map Edge Extension and the rewind HUD enabled, the mirrored terrain outside the map is visible too.

## Jump ahead in a saved replay

With 3D Rewind 0.17.0 bundled in BAR Replay Launcher, the first viewing saves completed sections as you play. Open the same replay again, wait for the map and PIP history to initialize, then click **◀◀** and drag to any saved time. Hover over the timeline for the saved duration. The times above the slider show the preview position and the end of the available history. The **LIVE** button shows the actual simulation time, marked in amber on the slider.

Seeking leaves the simulation speed unchanged. Use **0.5x** to switch between half and normal preview speed. Pausing preserves that choice. Click **Prebuffer** (double arrows above a segmented bar) beside LIVE to run the underlying replay at 10×, even from pause. The segments light up in sequence while active. The replay keeps advancing while you pause, reverse or scrub the preview. Click **Prebuffer** again, **LIVE** or **Esc** to restore the previous speed and pause state. A manual speed change in BAR takes precedence.

The camera moves freely in the saved scene. Recoil still simulates the replay from the start. The minimap cannot show future positions. Chat and voice announcements are session-only. Types that have no live model yet can use a static pose.

The launcher supplies a private working file and a key for the replay, engine, map, game and file format. These files are optional. A standalone installation or live spectator session keeps the usual in-memory history. With a writable cache, full-rate samples stay in memory for one minute. Completed older sections supply two poses per second, finer combat and construction samples, and the corresponding PIP history on demand. The viewer keeps the index, feature changes and a small window of decoded details in memory. Only completed sections can be reused after a restart.

## Limitations

The widget keeps up to five minutes of sound events. It uses BAR’s current voice pack, so the exact take can vary. With notification text disabled, fewer announcements are available and timing is approximate. Older history only includes selected weapon effects.

Live battle and UI channels stay muted. Other sounds on BAR’s general channel may be audible during forward playback. Full chat history stays live. Messages you send go to the current session. Moving the camera can reveal terrain changes from later in the match.

The historical player list is read-only. It needs the built-in AdvPlayersList widget and only covers the time recorded in full vision. Temporary row expansions can differ from live play.

Unit animations, nano emissions, EMP and shield charge are recorded for up to five minutes. The nearest units get detailed animations. Solar panels, factory doors and retractable weapons are sampled twice per second even away from the camera. Nano particles are reconstructed from the recorded positions. Other units face the way they did, walk with a cycle learned from their type and turn their weapon towards their target, so their steps and aim are approximate. Some shots may be missing or approximate.

Rapid-fire beams retain their individual muzzle positions even when the whole salvo shares a sound. Standard unit explosions generate drifting smoke for up to 110 frames. When only the PIP death record is available, a plume rises from ground level for up to 75 frames. The viewer reconstructs up to 64 visible plumes from the selected time, so pausing and reversing playback also control the smoke. A beam that misses without generating an impact may still be absent. Weapons that share the same definition on multiple mounts can use the wrong muzzle.

Aircraft use recorded position and orientation at two samples per second, with interpolation for takeoff, turns and landing. The first 512 aircraft in the PIP list can use this detail. Other aircraft fall back to their nominal flying height. Up to 128 units per sample get finer health and progress values, with construction first. Older, thinned samples use PIP's original values.

Queued buildings appear as translucent previews until construction occupies the site. The viewer estimates time remaining from the preceding second of detailed progress samples. When that history is missing, the estimate disappears.

Wind turbines share one reference pose per type. Each rotor spins according to the viewed time, with an approximate speed and phase. Horizontal turbines follow the recorded wind direction. The animation follows playback speed, pauses and reverses with the timeline. Commander awards hidden by default are omitted because piece transforms do not encode visibility.

### Memory and detail

The widget packs builder emissions into 16-bit fields whenever both endpoints fit the map range. It falls back to 32-bit floats for larger coordinates. It keeps up to 10 samples per second for nearby poses, emissions, shield charge and EMP. When memory use rises, it discards intermediate samples starting at the oldest end of the five-minute window. Playback interpolates poses and reconstructs particle streams between retained samples. The original PIP data and shared timeline are unchanged.

| Trigger (either value) | Full detail | 2 samples/s | 1 sample/s |
| --- | --- | --- | --- |
| Estimated detail buffer ≥96 MiB or shared Lua ≥1080 MiB | Last 90 s | 90–210 s ago | Earlier |
| Estimated detail buffer ≥144 MiB or shared Lua ≥1280 MiB | Last 20 s | 20–60 s ago | Earlier |

These are soft thresholds. The estimate counts repeated poses conservatively. The engine reports memory across all Lua states. Graphics textures and system RAM are separate. Once both readings fall below 80 and 1000 MiB respectively, new samples can age without further thinning. Discarded detail cannot be recovered.

In a local 8v8 Esker Creek replay at minute 20 (about 2,320 units), estimated retained data for poses, motion, nano emissions, shield charge and EMP fell from about 159 MiB in 0.9.0 to 60 MiB in 0.10.0. These estimates count Lua table capacity and distinct packed strings. They exclude PIP, HUD, audio, models and graphics memory. The engine reported 391 and 377 MiB across all Lua states at that instant. Allocation and garbage collection timing affect these readings.

Version 0.11.0 adds at most 4.69 MiB of packed flight samples and 2.93 MiB of packed health and progress samples over five minutes, before Lua overhead. The electrical effect and map edge add no history samples.

Version 0.12.0 checks the first six commands of each non-factory builder twice per second and keeps at most 64 building previews per sample. Five packed 16-bit fields per preview take at most 375 KiB over five minutes before Lua overhead. All turbines share one wind bearing per half-second sample. Rotor animation needs no per-turbine pose history.

Version 0.13.0 stores nearby mobile positions with the corresponding poses and aircraft positions with their flight samples. Half-elmo X/Z values cost four bytes per position. In the detailed interval, up to 128 PIP projectiles per sample get height and vertical velocity. Each uses eight bytes, at most 2.93 MiB over five minutes before thinning. Coarse playback falls back to PIP for these paths. Recorded sounds supply muzzle and impact positions even during silent playback. Smoke, beam duration and fusion glows are approximations.

A compact builder emission uses 18 bytes instead of 36. At 128 continuous emitters and 10 samples per second this saves up to 6.59 MiB of payload over five minutes before thinning. The precision is a quarter of an elmo per coordinate, with float fallback for positions outside the compact range.

In an 8v8 Carrot Mountains replay at 31:00 (2,570 units), estimated retained detail including motion fell from 64.86 MiB in 0.12.0 to 60.24 MiB in 0.13.0. Builder emissions fell from 9.84 to 4.88 MiB and projectile heights used 0.33 MiB. The new run retained 202 seconds at full rate, then 71 seconds at two samples per second and 27 at one. These intervals vary with the workload. The highest one-minute sample across all Lua states rose from 376 to 397 MiB. Whole-process resident memory at 31:00 was about 6.7 GiB in both runs.

Version 0.14.0 caches custom parameters per unit definition. Recoil creates a fresh table on each read. In paired 0.13.0 and 0.14.0 runs of the same 8v8, the mean net change in LuaUI memory summed over this widget's GameFrame calls per game second fell from 6.48 to 0.48 MiB in the last ten minutes before 31:00. This measures temporary allocation pressure and includes any collection during those calls. Across all Lua states the highest one-second sample fell from 420.57 to 332.65 MiB and the 95th percentile from 386.87 to 322.87 MiB. A second measurement with the same cache reached 333.23 MiB. All three runs followed the same thinning schedule. The estimated detail buffer stayed at 60.24 MiB. The separate sound ring grew from 4.43 to 4.58 MiB. These peaks use finer sampling than the earlier minute values and depend on garbage collection timing.

## Manual installation

Copy the entire `gui_rewind_3d` folder into `LuaUI/Widgets/` in your BAR data directory, then reload LuaUI or restart the match. Keep both **3D Rewind** and **3D Rewind HUD** enabled.

## Credits

Rendering techniques adapted from [Snowtarn's bar-web renderer](https://github.com/snowtarn/bar-web/tree/8ceb8ab7e9611606a79d4f70369789c431664a6e/renderer/ts/webgl2/src/shaders) (GPL-2.0-or-later).
