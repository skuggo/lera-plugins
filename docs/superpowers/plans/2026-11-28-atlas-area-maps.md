# Atlas Area Maps Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Lera builds, saves and shows per-area maps from travel — submaps, a turnable 3D view, a browsable library and click-to-walk.

**Architecture:** `mapper` stays the recorder and gains areas, map modes and learned links. A new `atlas` plugin computes layouts and submaps, draws the 3D map through a new Lera vector layer, keeps the library, and walks routes through the autostepper. Lera core gains a per-frame vector scene (lines, polygons, labels in pane-local pixels, modelled on the image scene) and pixel coordinates on pointer events.

**Tech Stack:** C11 + SDL3 renderer (`lera`), LuaJIT plugins (`lera-plugins`), each repo's own test runner.

**Spec:** `docs/superpowers/specs/2026-11-28-atlas-area-maps-design.md` (this branch).

## Global Constraints

- Work in worktrees on branches, never in the running client's checkouts: `lera-plugins` → `~/lera-plugins-wt-atlas` (`feature/atlas`); `lera` → `~/lera-wt-canvas` (`feature/plugin-canvas`, from `origin/master`). Each lands as a pull request (AGENTS.md).
- No mudlib changes. No area rating.
- Learning a link: only the player's own command (`M.on_input`), followed within 2 s by a room change, with no other command between. `M.on_send` (automated) never teaches.
- Map modes: `fixed` (default), `grid`, `per_boot`, `dont_map`.
- A learned link is "doubtful" after 1 failure and left out of routes after 2.
- Routes: every link costs 1; learned links count only when seen this boot or in a `fixed` area.
- Tests: `lera` → `./test.sh`; `lera-plugins` → `LERA_ROOT=~/lera-wt-canvas ./run_tests.sh <test>`.

## Review Focus

1. Room id 0 or one id reported for many rooms (Chaos Sea): nothing is recorded, the map says why (Task 5 test `dont_map_records_nothing`).
2. A move with no preceding command (pushed, summoned, followed, death respawn): no link is learned (Task 6 test `a_move_without_a_command_teaches_nothing`).
3. Two rooms claiming one layout spot in a loop that never closes: no overlap, one is displaced or split to a submap (Task 7 test `a_loop_that_does_not_close_never_overlaps`).
4. The player leaves the route mid-walk (fled, blocked): the walk stops and says where (Task 10 test `an_unexpected_room_stops_the_walk`).
5. A save from today's `mapper` loads with rooms and waypoints intact (Task 5 test `an_old_save_upgrades`).

---

### Task 1: Lera vector scene (C core)

**Files:**
- Create: `include/lera/vector_scene.h`, `src/gui/vector_scene.c`
- Test: `tests/vector_scene_test.c` (wire into `test.sh` like `tests/image*` tests)

**Interfaces:**
- Produces: `lera_vector_scene_t`; `lera_vector_scene_begin_frame(s)`; `lera_vector_scene_line(s, owner, clip, x0,y0,x1,y1, width, rgba, dash)`; `lera_vector_scene_poly(s, owner, clip, const float *xy, size_t n, rgba)` (convex, triangulated as a fan); `lera_vector_scene_label(s, owner, clip, x, y, const char *utf8, rgba)`; `lera_vector_scene_generation(s)`; item cap `LERA_VECTOR_MAX_ITEMS = 8192`, returning `LERA_VECTOR_LIMIT` when full. Coordinates are window pixels; `clip` is the pane's pixel rect.

- [ ] **Step 1:** Tests: a line inside the clip is kept and one fully outside is dropped; a polygon of 4 points becomes 2 triangles; appending past the cap returns `LERA_VECTOR_LIMIT`; `begin_frame` empties the scene and bumps the generation only when the previous frame had items.
- [ ] **Step 2:** `./test.sh` → FAIL (missing symbols).
- [ ] **Step 3:** Implement, mirroring `lera_image_scene` ownership and generation rules.
- [ ] **Step 4:** `./test.sh` → PASS.
- [ ] **Step 5:** Commit `gui: per-frame vector scene for plugin drawing`.

### Task 2: Lua drawing API

**Files:**
- Create: `src/lua/api_ui_vector.c`; Modify: `src/lua/api_ui.c` (register), `src/lua/api_help.c` (help entries)
- Test: `tests/ui_vector_api_test.c`

**Interfaces:**
- Consumes: Task 1.
- Produces (Lua): `ui.line(rect, x0, y0, x1, y1, {width=1, color={r,g,b,a}, dash=0})`, `ui.polygon(rect, {x1,y1,x2,y2,...}, {color=...})`, `ui.label(rect, x, y, text, {color=...})`; `x/y` are pixels local to `rect`; the call errors outside a renderer's draw pass, like `ui.image`.

- [ ] **Step 1:** Tests: each call appends one scene item with coordinates offset by the rect's pixel origin; a call from outside a draw pass errors; a polygon with fewer than 3 points errors.
- [ ] **Step 2–4:** fail → implement (same capability checks as `l_image`) → pass.
- [ ] **Step 5:** Commit `lua: ui.line / ui.polygon / ui.label for plugin panels`.

### Task 3: Render the vector scene; pixels on pointer events

**Files:**
- Modify: `src/display/gui.c` (draw the scene after the image scene: `SDL_RenderGeometry` for polygons, quads for wide or dashed lines, the glyph path for labels; redraw when the generation changes), `src/lua/pointer.c` (add `px`, `py`: pane-local pixels), `src/lua/api_help.c`
- Test: `tests/pointer_test.c` (or the existing pointer test) — `px/py` present and pane-local.

- [ ] **Step 1:** Pointer test fails without `px/py`.
- [ ] **Step 2:** Implement both; `./test.sh` passes.
- [ ] **Step 3:** Manual check: `examples/vector_demo.lua` draws a triangle, a dashed line and a label in a pane; screenshot it.
- [ ] **Step 4:** Commit `gui: draw plugin vectors; pointer events carry pane pixels`. Open the `lera` PR.

### Task 4: (lera-plugins) test stubs for the new API

**Files:** Modify: `tests/base_stubs.lua` (or the shared stub file the mapper tests use) — record calls to `ui.line/polygon/label` into a table tests can inspect.

- [ ] **Step 1:** Add stubs; `./run_tests.sh mapper_test` still passes. Commit `tests: stub the vector draw API`.

### Task 5: Areas, map modes, storage v2

**Files:** Modify: `3scapes/mapper.lua`; Test: `tests/mapper_areas_test.lua`

**Interfaces:**
- Produces: `M.get_area(name) -> {name, rooms={id=true}, first_seen, last_seen, mode, display, notes, submaps={}}`; `M.areas() -> {name, ...}`; `M.set_mode(area, mode)`; `M.suggest_mode(area) -> mode, reason`; store field `version = 2`.

- [ ] **Step 1:** Tests: `rooms_group_into_their_area`; `dont_map_records_nothing` (id 0, and one id seen with two different names within an area → suggestion `dont_map`/`per_boot`, nothing recorded once set); `an_old_save_upgrades` (a v1 save with rooms and waypoints loads, rooms grouped by their `area`, waypoints unchanged); `grid_is_suggested_for_single_step_areas` (>200 rooms, every exit one step).
- [ ] **Step 2–4:** fail → implement → pass.
- [ ] **Step 5:** Commit `mapper: areas, map modes, storage v2`.

### Task 6: Learned links

**Files:** Modify: `3scapes/mapper.lua`; Test: `tests/mapper_links_test.lua`

**Interfaces:**
- Consumes: Task 5; `M.on_input(text)` hook; `mudstatus` boot id.
- Produces: `M.links(room_id) -> {{to, command, kind="hidden"|"special", boot, learned_at, fails}}`; `M.edit_link(from, to, command)`; `M.delete_link(from, to)`; `M.link_failed(from, to)`.

- [ ] **Step 1:** Tests: `climb_tree_is_learned_as_special`; `an_unlisted_north_is_learned_as_hidden`; `a_move_without_a_command_teaches_nothing`; `a_second_command_in_between_teaches_nothing`; `a_move_after_two_seconds_teaches_nothing`; `per_boot_links_carry_the_boot`; `two_failures_drop_a_link_from_use`.
- [ ] **Step 2–4:** fail → implement → pass.
- [ ] **Step 5:** Commit `mapper: learn hidden and special links from the player's own commands`.

### Task 7: Layout and submaps

**Files:** Create: `3scapes/atlas/layout.lua`; Test: `tests/atlas_layout_test.lua`

**Interfaces:**
- Consumes: `mapper.get_area`, `mapper.get_room`, `mapper.links`.
- Produces: `layout.build(area) -> {rooms={id={x,y,z,submap}}, submaps={name={rooms={...}, entrance=id, label}}, connectors={{from,to,long=true}}}`; `layout.make_submap(area, ids, name)`, `layout.move_rooms(area, ids, submap)`, `layout.merge(area, a, b)`, `layout.split(area, submap, ids)`; hand edits persist in the area record and win over automatic rules.

- [ ] **Step 1:** Tests: `exits_place_rooms_one_step_apart`; `up_and_down_change_z`; `a_taken_spot_moves_to_the_nearest_free_one`; `a_loop_that_does_not_close_never_overlaps`; `enter_starts_an_interior_submap`; `a_hand_made_submap_survives_a_rebuild`; `grid_mode_snaps_to_the_grid`.
- [ ] **Step 2–4:** fail → implement → pass.
- [ ] **Step 5:** Commit `atlas: per-area layout and submaps`.

### Task 8: The 3D map panel

**Files:** Create: `3scapes/atlas/view.lua`, `3scapes/atlas.lua` (plugin entry: panel, commands, keys via `bind`); Test: `tests/atlas_view_test.lua`

**Interfaces:**
- Consumes: Tasks 2/4 draw API, Task 7 layout, `mapper` waypoints, `speedwalk` places.
- Produces: `view.project(camera, x, y, z) -> px, py, depth`; `view.draw(rect, area, submap, camera)`; `view.pick(px, py) -> room_id|submap|nil`; camera `{yaw, pitch, zoom, pan_x, pan_y, floor, solo}`.

- [ ] **Step 1:** Tests: `a_terminal_without_vectors_falls_back_to_the_text_map` (draw API absent → `mapview`'s text map renders); `projection_of_the_origin_is_the_panel_centre`; `drawing_an_area_emits_one_box_per_room` (stub counts); `hidden_links_draw_dashed_with_their_command`; `last_boots_links_draw_faded`; `pick_returns_the_room_under_the_pointer`; `solo_floor_draws_only_that_floor`.
- [ ] **Step 2–4:** fail → implement (drag = rotate, wheel = zoom, right-drag or arrows = pan, PgUp/PgDn = floor, `f` = solo floor, `t` = top view; follows the current area and submap live unless pinned) → pass.
- [ ] **Step 5:** Manual: screenshots of a town with an interior and two floors, top view and turned; check by eye.
- [ ] **Step 6:** Commit `atlas: 3D map panel`.

### Task 9: Library

**Files:** Create: `3scapes/atlas/library.lua`; Modify: `3scapes/atlas.lua`; Test: `tests/atlas_library_test.lua`

- [ ] **Step 1:** Tests: `areas_list_with_room_count_explored_share_last_visit_and_mode`; `search_matches_name_and_notes`; `submaps_list_under_their_area`; `picking_an_area_pins_it_in_the_panel`; `forget_this_map_removes_its_rooms`; `export_then_import_round_trips`.
- [ ] **Step 2–4:** fail → implement → pass.
- [ ] **Step 5:** Commit `atlas: library, search, export and import`.

### Task 10: Routes and walking, speedwalk places

**Files:** Create: `3scapes/atlas/route.lua`; Modify: `3scapes/atlas.lua`, `3scapes/speedwalk.lua` (pin a place to the room its walk ends in); Test: `tests/atlas_route_test.lua`

**Interfaces:**
- Consumes: mapper links, layout submaps, autostepper's step-list entry point.
- Produces: `route.find(from_id, to_id) -> {steps={...}, rooms={...}}|nil, reason`; `route.steps_string(r) -> "n|2e|climb tree|s"`; `atlas.walk_to(room_id)`; speedwalk `place_room(name) -> id|nil`.

- [ ] **Step 1:** Tests: `shortest_route_crosses_submaps`; `stale_links_are_skipped_in_per_boot_areas`; `special_commands_are_sent_as_typed`; `consecutive_moves_compress` (`e|e` → `2e`); `an_unexpected_room_stops_the_walk`; `no_route_names_the_nearest_known_room`; `a_place_is_pinned_where_its_walk_ends`.
- [ ] **Step 2–4:** fail → implement → pass.
- [ ] **Step 5:** Commit `atlas: click-to-walk routes and speedwalk places on the map`. Open the `lera-plugins` PR (spec, plan, Tasks 4–10).
