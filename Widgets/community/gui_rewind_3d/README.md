# 3D Rewind

Revisit a fight with a free camera while spectating a match or watching a demo replay. The widget draws historical unit positions from the Picture-in-Picture minimap. It never changes the game clock.

## Using the viewer

Enable the Picture-in-Picture minimap and its history, switch to full spectator vision and wait for a few seconds of history. Click **3D Rewind** at the bottom of the screen or press **Ctrl+Shift+F9**. The shortcut is listed in the keybind editor as `rewind3d`. The button is hidden and the action is inactive while you are playing.

The viewer opens paused about ten seconds before the latest recorded position. Drag the timeline to seek or use the buttons to play backwards, pause and play forwards. Move the camera as usual. **Esc**, **Exit** or the shortcut returns you to the current view.

The PIP minimap follows the 3D timeline, including pause and reverse playback. PIP opens its own history strip automatically. Use the **3D Rewind** controls while the viewer is open. On exit, the minimap returns to live or resumes its previous history position. Other PIP windows keep their own timelines.

## Manual test installation

Copy the entire `gui_rewind_3d` folder into your BAR data directory under `LuaUI/Widgets/`. Keep the manifest and translations next to the Lua file. Reload LuaUI or restart the match. **3D Rewind** replaces the older **Replay Rewind 3D** prototype automatically on BAR versions that support widget replacement. If both controls appear, disable **Replay Rewind 3D** manually.

## Graphics

3D Rewind runs as a standalone LuaUI widget on stock Recoil. It uses the game's own model textures, normal maps, reflections and map lighting. The viewer hides current ground shadows while open and projects shadows from the recorded units. It draws trees and wrecks from the PIP feature history when available.

Version 0.3 adapts rendering techniques from [Snowtarn's bar-web renderer](https://github.com/snowtarn/bar-web/tree/8ceb8ab7e9611606a79d4f70369789c431664a6e/renderer/ts/webgl2/src/shaders) (GPL-2.0-or-later). Metal highlights, tinted ground light, dust and variations in the paint make the models easier to read. Team colors follow the painted areas of the model texture at every zoom level.

- A grid in the team color displays the unfinished part of a building or unit. The grid recedes as construction progresses.
- Scorch marks follow recorded health. A short flash highlights recent hits.
- Colored bars show remaining health, construction progress and shield charge. They follow the height, scale and variable size settings of BAR's health bars when available.
- Active, charged shields appear as translucent domes at the generator's recorded position. Their radius comes from the unit definition. The dome turns orange at low charge.
- Recorded impacts light nearby surfaces. Heavy beams and longer projectile flights leave visible streaks when PIP recorded them.

All of these effects use the selected game frame, so pausing and seeking work in either direction. The widget draws up to 384 visible weapon effects and four local impact lights per frame. Distant models skip the extra shadow pass.

Zoom out to see strategic icons. The viewer reads the game's icon atlas, size and distance settings and draws icons in recorded team colors. Icons stack by type and depth. At a distance a small model gives way to its icon. An unfinished unit keeps its construction model.

## Animation and shield history

Version 0.4 records the actual poses of ground units and turrets when full spectator vision and PIP history are active. It records while the viewer is closed too. Walking, aiming and barrel movement follow the selected time in both directions. Each model's geometry is cached once so a destroyed unit can still be animated.

The widget samples every three game frames and interpolates between poses. It keeps up to five minutes in memory, prioritizing units near the camera focus at recording time. The limits are 112 units and 1,152 model pieces per sample, with up to 3,072 cached meshes. Packed poses use at most about 56 MiB plus Lua and graphics resources. Older frames, air units and units without recorded poses use static models. Shield activity and charge use the same five-minute window, independent of the animation budget. When a shield sample is missing the viewer omits the dome and charge bar. Reloading LuaUI or leaving full vision clears both histories.

The viewer captures the ground before live impact marks appear. With a fixed camera it reuses the terrain image, depth and heights while you scrub, even when the game continues. Moving or zooming the camera refreshes the terrain from the running game. PIP has no historical terrain mesh, so deformations that already exist when the ground is captured can still be visible.

## Chat and spectator displays

Version 0.5 shows the watched team's recorded metal and energy, including storage, demand, income and sharing thresholds. Switch the watched team to see its readings at the same time. The viewer hides live wind and commander indicators until you exit.

With Spectator HUD enabled in a two-sided match, the comparison on the right follows the timeline. Income comes from PIP. Build power and the metal value of the army, defenses and economy come from completed units across the whole map. Production, excess and damage totals are sampled once per game second while spectating with full vision and the HUD enabled. The native HUD can smooth its readings, so the numbers may differ slightly. A dash means no sample is available.

The chat overlay displays up to 40 seconds of earlier messages with game timestamps, including map point labels and unit or resource transfers. It keeps the last 512 messages in memory and skips private and ignored messages. Opening the normal chat input or requesting the full chat history still accesses live chat. Sending a message always sends it to the current session. Reloading LuaUI or leaving full vision clears the recorded chat and cumulative statistics.

## Limitations

Only recorded history is available. PIP stores selected weapon events and horizontal positions. Projectile altitude, beam endpoints, flight height and the orientation of static fallback models are approximate. The viewer cannot reproduce every shot or changes in visibility of individual model pieces. The player list, replay controls, chat sounds and other audio still reflect the current game. The simulation or replay continues unless paused separately.
