# 3D Rewind

Revisit a fight with a free camera while spectating a match or watching a demo replay. The widget draws historical unit positions from the Picture-in-Picture minimap. It never changes the game clock.

## Using the viewer

Enable the Picture-in-Picture minimap and its history, switch to full spectator vision and wait for a few seconds of history. Click **3D Rewind** at the bottom of the screen or press **Ctrl+Shift+F9**. The shortcut is listed in the keybind editor as `rewind3d`. The button is hidden and the action is inactive while you are playing.

The viewer opens paused about ten seconds before the latest recorded position. Drag the timeline to seek or use the buttons to play backwards, pause and play forwards. Move the camera as usual. **Esc**, **Exit** or the shortcut returns you to the current view.

## Manual test installation

Copy the entire `gui_rewind_3d` folder into your BAR data directory under `LuaUI/Widgets/`. Keep the manifest and translations next to the Lua file. Reload LuaUI or restart the match. **3D Rewind** replaces the older **Replay Rewind 3D** prototype automatically on BAR versions that support widget replacement. If both controls appear, disable **Replay Rewind 3D** manually.

## Graphics

3D Rewind runs as a standalone LuaUI widget on stock Recoil. It uses the game's own model textures, normal maps, reflections and map lighting. The viewer hides current ground shadows while open and projects shadows from the recorded units. It draws trees and wrecks from the PIP feature history when available.

Version 0.3 adapts rendering techniques from [Snowtarn's bar-web renderer](https://github.com/snowtarn/bar-web/tree/8ceb8ab7e9611606a79d4f70369789c431664a6e/renderer/ts/webgl2/src/shaders) (GPL-2.0-or-later). Metal highlights, tinted ground light, dust and variations in the paint make the models easier to read. Team colors remain visible at a distance.

- A grid in the team color displays the unfinished part of a building or unit. The grid recedes as construction progresses.
- Scorch marks follow recorded health. A short flash highlights recent hits.
- Recorded impacts light nearby surfaces. Heavy beams and longer projectile flights leave visible streaks when PIP recorded them.

All of these effects use the selected game frame, so pausing and seeking work in either direction. The widget draws up to 384 visible weapon effects and four local impact lights per frame. Distant models skip the extra shadow pass.

## Limitations

Only recorded history is available. PIP stores selected weapon events and horizontal positions. Projectile altitude, beam endpoints, model orientation and flight height are approximate. The viewer cannot reproduce every shot, leg movement or turret pose. Terrain, HUD and sound reflect the current game. The simulation or replay continues unless paused separately.
