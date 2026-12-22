# Atlas — area maps from travel, with submaps, a 3D view and click-to-walk

Date: 2026-11-28. Approved in chat, section by section, by the user.
Repositories: `lera-plugins` (the `mapper` recorder and the new `atlas` plugin) and `lera`
(a plugin canvas and mouse/key events). No mudlib changes.

## Purpose

As the player travels 3Scapes, Lera builds a map of each area from what the game reports,
saves it, and shows it live in a map panel. A library lists every mapped area; any map can be
brought up to look at, turned in 3D, and clicked to walk there.

Success: walk into a new area and watch its map draw itself, floors stacked in 3D; later open
the library, pick the area, see its submaps, waypoints and speedwalk places, click a room, and
be walked there — special passages included.

## Rulings (the user, 2026-11-28)

1. Maps live in a Lera plugin and save; a browse function brings any area's map up.
2. No area rating for now: areas are told apart by name, room id and what the client sees.
3. Hidden exits and the commands that reach hidden rooms are learned.
4. Click a room or waypoint to walk there.
5. Build on the existing `mapper` (approach 1); a new `atlas` plugin draws and walks.
6. Areas need per-map modes, including mapping a changing area for one reboot.
7. Submaps are first-class.
8. A real 3D map, turned with the mouse and keys, through a new Lera canvas (approach 1).

## What the game gives

`roominfo` receives GMCP `Room.Info` `{num, name, area, exits}`: `num` is the explorer
daemon's id for the room's file (stable; a VR cell's file carries its coordinates, so each
cell is its own room), `area` is the room's `query_area_name()`, and `exits` maps each listed
direction to the destination room's id. Hidden exits are not listed. Some areas report id 0
or one id for many rooms (the Chaos Sea); those cannot be mapped room by room.

## Section 1 — what gets recorded (`mapper`)

- **Rooms** as today: id, name, area, exits, last seen. Old saves load.
- **Areas** (new): one record per reported area name — its rooms, first and last visit, map
  mode, display name, notes, submaps.
- **Links.** Normal exits from `Room.Info`. **Learned links** `{from, to, command, kind,
  boot, learned_at, fails}`: `kind` is `hidden` (a direction not listed) or `special` (any
  other command). Learned only when the player's own command is followed within 2 s by a
  room change with no other command between; teleports, death, summons and follows never
  teach. Every learned link can be edited or deleted.
- **Map modes**, guessed and overridable per area:
  - **Fixed** (default) — learn and keep.
  - **Grid** — VR areas: strict grid layout; very large areas draw only what was explored.
  - **Per boot** — changing areas: fully trusted within one reboot; at the next reboot the old
    links show faded as last boot's and routes skip them until walked again. The boot comes
    from `mudstatus`; a large uptime jump or a reconnect after a server restart also counts.
    Optionally keep last boot's map to compare.
  - **Don't map** — id 0 or one id for many rooms: record nothing, say why.
  Guesses: id 0 → Don't map; one id with different names or exits → Per boot or Don't map;
  a large area of single grid steps → Grid. The player confirms.
- **Storage**: the existing store with a version; saves at most every few seconds and on quit;
  an old save's rooms are grouped into areas by the names they carry; export, import and
  "forget this map" per map. The Chaos Sea ignore list stays.

## Section 2 — drawing the maps (`atlas`)

- **Layout** per area from directions: the first room at the origin; n/s/e/w and diagonals one
  step; up/down one floor. A room that wants a taken spot moves to the nearest free one and its
  exit draws as a longer connector. Layout is computed, not stored, and redraws when later rooms
  fit better. Grid mode snaps to a strict grid.
- **Submaps**: named maps inside an area — a building's interior, a castle's floors, a dungeon,
  a cave, a ship. Made automatically (rooms reached by `enter`/`in`/`out` or a special link
  become an interior; a tangle that will not fit its parent becomes its own submap) or by hand
  (select rooms → make submap; name, move rooms between, merge, split; hand edits are never
  undone by the automatic rules). On its parent a submap is a labelled marker at its entrance;
  clicking opens it; a breadcrumb (`Town › Hall › Cellar`) leads back. The live panel follows the
  player into and out of submaps.
- **3D view**: rooms are boxes at (x, y, floor), floors stacked with up/down links as vertical
  lines; normal exits are lines, hidden and special links dashed with their command as a label;
  unvisited rooms seen through an exit are faint outlines; Per-boot areas draw last boot's links
  faded. The camera orbits: drag to rotate, wheel to zoom, right-drag or arrow keys to pan,
  `PgUp`/`PgDn` to move a floor, a key to show one floor alone or all floors see-through, and
  a key to snap back to a flat top view.
- **Map panel** follows the current area (or a pinned one). **Library**: every mapped area with
  room count, explored share, last visit, mode and notes, searchable, submaps listed under their
  area; picking one brings its map up.

## Section 3 — walking, speedwalk, testing

- **Route finding**: shortest path over mapped rooms across submaps; every link costs 1;
  learned links are used only when seen this boot or in a Fixed area; last boot's faded links
  never. The route becomes the autostepper's step list (`n|2e|climb tree|s`), sending special
  commands exactly as typed. Arriving somewhere unexpected stops the walk and says where; a
  special link that fails is doubtful after one failure and left out after two; no route →
  say so and point to the nearest known room; combat stops the walk (as the autostepper does).
- **Speedwalk**: named places are pinned to the room their walk ends in, the next time each is
  run; pinned places show on the maps beside `mapper`'s waypoints, clicking one walks the
  mapper's route; `.place` commands work as before; a waypoint can be made a place and a pinned
  place shows among waypoints.
- **Tests** in the existing Lua test setup, playing back recorded room data: layout (taken spots,
  falling over to a submap); link learning accepted on the player's own command and refused on
  teleport, death, summons and follow; Per-boot fading at a reboot; routes across submaps that
  skip stale links; walking that completes and that stops on an unexpected room; the old save
  upgrading. The panel gets screenshots checked by eye.

## The Lera core addition

A plugin canvas and input for panels, as a `lera` pull request:

- Drawing inside a plugin's rect: lines (width, colour, dash), filled polygons, circles, text
  labels — clipped to the rect, batched into the GUI's existing geometry.
- Input to the panel's plugin: mouse button down/up/click with position, drag motion, and keys
  while the panel has focus (the wheel callback already exists).
- Terminal builds without the GUI fall back to a text map (the current ASCII view).

## Where it goes

`lera-plugins` (`mapper` changes, new `atlas`) and `lera` (canvas and input), each in its own
worktree and branch, submitted as pull requests (per `AGENTS.md`). Nothing private goes into the
public plugins.
