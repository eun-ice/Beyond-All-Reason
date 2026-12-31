# 3D Rewind

Rewatch a fight from any angle while spectating a match or watching a replay. The game keeps running unless you pause it separately.

## How to rewind

1. Enable the Picture-in-Picture (PIP) minimap and its history. Switch to full spectator vision and wait a few seconds for history to build up.
2. Click **3D Rewind** or press **Ctrl+Shift+F9**. The viewer opens paused about ten seconds back.
3. Drag the 3D timeline or use its buttons to play backwards, pause or play forwards. Move the camera as usual.
4. Press **Esc** or click **Exit** to return. The minimap resumes where you left it.

The minimap, recent chat and the watched team's resource bars follow the 3D timeline. In two-sided matches, the Spectator HUD follows it too. A dash means no data was recorded.

White rings mark free metal spots and green rings mark free geothermal vents. Both follow the timeline and your spot display settings.

Play forwards to hear nearby shots, explosions and announcer messages. Pausing, dragging the timeline or playing backwards silences the replay effects. Music keeps playing.

## Limitations

The widget keeps up to five minutes of sound events. It uses BAR’s current voice pack, so the exact take can vary. With notification text disabled, fewer announcements are available and timing is approximate. Older history only includes selected weapon effects.

Live battle and UI channels stay muted. Other sounds on BAR’s general channel may be audible during forward playback. The player list and full chat history stay live. Messages you send go to the current session. Moving the camera can reveal terrain changes from later in the match.

Unit animations and shield charge are recorded for up to five minutes. Some units may appear static, and some shots may be missing or approximate.

## Manual installation

Copy the entire `gui_rewind_3d` folder into `LuaUI/Widgets/` in your BAR data directory, then reload LuaUI or restart the match.

## Credits

Rendering techniques adapted from [Snowtarn's bar-web renderer](https://github.com/snowtarn/bar-web/tree/8ceb8ab7e9611606a79d4f70369789c431664a6e/renderer/ts/webgl2/src/shaders) (GPL-2.0-or-later).
