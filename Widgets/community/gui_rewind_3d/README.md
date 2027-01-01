# 3D Rewind

Rewatch a fight from any angle while spectating a match or watching a replay. The game keeps running unless you pause it separately.

## How to rewind

1. Enable the Picture-in-Picture (PIP) minimap and its history. Switch to full spectator vision and wait a few seconds for history to build up.
2. Click **3D** under the replay speed buttons or the rewind icon at the bottom centre when spectating live. You can also press **Ctrl+Shift+F9**. The viewer opens paused about ten seconds back.
3. Drag the 3D timeline or use its buttons to play backwards, pause or play forwards. Move the camera as usual.
4. Click **LIVE** to return to the current frame and live minimap. Press **Esc** to return while restoring the previous minimap mode.

The minimap, recent chat and the watched team's resource bars follow the 3D timeline. In two-sided matches, the Spectator HUD follows it too. A dash means no data was recorded.

White rings mark free metal spots and green rings mark free geothermal vents. Both follow the timeline and your spot display settings.

The player list shows teams and resources at the selected time, even if a team has since resigned. It follows your column, scale and resource bar settings. Votes and the Awards screen are hidden until you exit.

Play forwards to hear nearby shots, explosions and announcer messages. Pausing, dragging the timeline or playing backwards silences the replay effects. Music keeps playing.

Health, construction, shield and EMP bars use BAR's status icons and numbers. A stunned unit shows seconds remaining. Nano cubes travel from builders to their targets and a pulsing grid shows construction progress.

With full shadows enabled, the viewer estimates terrain shadows from the cached height map. Historical units, rocks, trees and wrecks cast shadows.

## Limitations

The widget keeps up to five minutes of sound events. It uses BAR’s current voice pack, so the exact take can vary. With notification text disabled, fewer announcements are available and timing is approximate. Older history only includes selected weapon effects.

Live battle and UI channels stay muted. Other sounds on BAR’s general channel may be audible during forward playback. Full chat history stays live. Messages you send go to the current session. Moving the camera can reveal terrain changes from later in the match.

The historical player list is read-only. It needs the built-in AdvPlayersList widget and only covers the time recorded in full vision. Temporary row expansions can differ from live play.

Unit animations, nano emissions, EMP and shield charge are recorded for up to five minutes. The nearest units get detailed animations. Solar panels, factory doors and retractable weapons are sampled twice per second even away from the camera. Nano particles are reconstructed from the recorded positions. Other units face the way they did, walk with a cycle learned from their type and turn their weapon towards their target, so their steps and aim are approximate. Some shots may be missing or approximate.

## Manual installation

Copy the entire `gui_rewind_3d` folder into `LuaUI/Widgets/` in your BAR data directory, then reload LuaUI or restart the match. Keep both **3D Rewind** and **3D Rewind HUD** enabled.

## Credits

Rendering techniques adapted from [Snowtarn's bar-web renderer](https://github.com/snowtarn/bar-web/tree/8ceb8ab7e9611606a79d4f70369789c431664a6e/renderer/ts/webgl2/src/shaders) (GPL-2.0-or-later).
