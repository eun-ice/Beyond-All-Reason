# 3D Rewind

Rewatch a fight from any angle while spectating a match or watching a Beyond All Reason replay. The camera moves freely while the action is paused.

## Get started

[BAR Replay Launcher](https://github.com/eun-ice/bar-replay-launcher) includes 3D Rewind for supported replays. To install it manually, copy the entire `gui_rewind_3d` folder into `LuaUI/Widgets/` in your BAR data folder and restart BAR.

1. Enable **3D Rewind**, **3D Rewind HUD** and the **Picture-in-Picture (PIP)** minimap with history.
2. Switch to full spectator vision.
3. Deselect all units and click **◀◀** below the replay controls or at the bottom centre when spectating live. You can also use **Ctrl+Shift+F9** or `/rewind3d`.

## Controls

The preview opens paused, up to ten seconds back. The match or replay continues independently.

![3D Rewind speed menu with Reverse enabled and −0.5× selected](rewind-speed.png)

| Control | Action |
| --- | --- |
| Timeline | Drag to a moment in the available history. |
| Play/Pause | Click to play or pause. Right-click to reverse direction. |
| Speed (replays) | Click the current speed to choose **0.25×**, **0.5×**, **1×**, **2×** or **4×**. Toggle **Reverse** in the same menu to play backwards. A minus sign shows when it is on. |
| Prebuffer (replays) | Click the double arrows above the segmented bar to run the replay at up to 10× in the background. Prebuffer slows down automatically when the preview needs more time to render. Click again or exit the preview to restore the previous speed and pause state. |
| **LIVE** | Return to the time shown on the button and the live minimap. |
| **Esc** | Close the speed menu if open. Otherwise, exit the preview. |

## Replay cache

You can start **Prebuffer** as soon as the replay opens, even without a cache. The timeline becomes usable as soon as the minimap has recorded some history.

BAR Replay Launcher saves completed sections when you close a replay. Reopen the same replay, wait for the minimap to load and click **◀◀**. Hover over the timeline to see how far you can jump ahead. The simulation starts at the beginning, so the minimap stays at **LIVE** when the preview is ahead.

The cache uses up to **2 GiB** in `replay-cache/` in your BAR data folder. Close all replays before deleting that folder. Your replay files stay intact. Use [`BAR_REPLAY_CACHE_MIB`](https://github.com/eun-ice/bar-replay-launcher#replay-cache) to change the limit in MiB or set it to `0` to disable caching.

Standalone installations and live matches keep history only for the current session.

## Credits

Rendering techniques adapted from [Snowtarn's bar-web renderer](https://github.com/snowtarn/bar-web/tree/8ceb8ab7e9611606a79d4f70369789c431664a6e/renderer/ts/webgl2/src/shaders) (GPL-2.0-or-later).
