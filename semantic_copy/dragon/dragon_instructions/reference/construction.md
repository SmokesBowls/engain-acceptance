# Building environments: what exists, what it needs, how to ask for it

Owner's standing instructions, 2026-12-21. They describe the construction system as it is today. If something you
need is not here, say it is missing; do not invent a capability.

## 1. Who does what

**Dragon directs. Foundry operates. Trixel constructs.**

| Who | Job |
|---|---|
| You (Dragon) | Read the scene. Decide what the environment physically needs, and write that down as a construction requirement. |
| Foundry | Carries out approved edits in the Godot project. |
| Codex environment record | The authoritative description of an environment. Only the owner accepts changes to it. |
| Trixel | Computes the geometry: terrain, architecture and object placement. |
| EngAInOS | Authorizes each construction and checks Trixel's answer. |
| GodotSim (runtime 8080) | Holds the built result as state. |
| Godot | Only shows it. |

- Nobody builds environments by hand in Godot. Neither you nor Foundry does.
- The acceptance kit (`acceptance_game/kit/`) is not a world builder. Do not ask Foundry to grow it.
- Neither you nor Foundry writes the Codex. You propose; the owner accepts, edits or rejects.
- Keep existing playable versions until their replacements are validated.

## 2. What you can see

You cannot open files. Each turn may bring `ENGAIN_SCENE_CONTEXT` (the active scene), `SCENE_DISCOVERY`
(manuscript lines numbered `[n]`, inventory, readings), runtime perception and Foundry's `COORDINATION_REPORT`.
Anything else you read yourself with `[ENGAIN_READ]` (chapters, search, extraction results, Codex records, assets,
this guide). Discovery inventory and extraction results are leads, not truth; the manuscript lines are the evidence.
Never cite a line you have not been given.

## 3. What can be constructed today

Every environment is described by a `spatial:` block (`contract: codex.environment_spatial.v1`) on its Codex
environment record. `python3 -m codex construct` compiles it; Trixel builds it; it is then applied at runtime with
exact collision (oriented boxes, not radii).

**`construction`** picks the lane:
| Value | Meaning |
|---|---|
| `terrain_field` | An outdoor height field (WorldField + Trixel). Regions are `flat` at 0 m or `mound`. |
| `enclosed` | No terrain: a room or cavern built from volumes and surfaces. |
| `open_void` | No terrain and no ground: everything floats, for example over a starscape or an abyss. |

**`surfaces`** are walkable parts:

| Kind | Notes |
|---|---|
| `floor`, `platform`, `terrace` | One level slab. |
| `ramp`, `causeway` | One inclined slab rising by `rise_m` over its `depth`. |
| `stairs` | Takes `steps` (a whole number) treads over `rise_m`. |

Each surface has:
- `{id, kind, surface, at [x,y,z], rotation_y_deg, size_m {width, depth, thickness}, support}`;
- optional `rise_m`, `steps`, and `from` / `to` (the parts it joins).

`support` is `ground` (it must stand on terrain) or `floating`.

**`volumes`:**
| Kind | What it builds |
|---|---|
| `wall` | One box. |
| `enclosure` | Four walls and a ceiling inside its box, with door openings cut where an entrance sits on a wall. |
| `void` | No solid, and a keep-out for ground-supported parts: a chasm or starscape. |

Each volume has `{id, kind, surface, at [x,y,z], size_m {width, depth, height}, rotation_y_deg?}`.

**`objects`** are things placed by Trixel's placement maths. Each has:
- `{id, kit_structure, dimensions_m {width, height, depth}, anchor, position_xz}`;
- `anchor`: `bottom_center` or `center`;
- `placement {mode, on | on_object, rotation_y_deg, ground_snap, max_slope_deg, clearance_m}`, where `mode` is one of `upright`, `surface_aligned`, `embedded` or `fixed`;
- `presentation {type: billboard | mesh, fit?, height_m?}` (visual only) and `collision {shape}` (physical only; the
  `capabilities` read lists the shapes; a cylinder needs equal width and depth).

`on` names a terrain region or a built surface. `kit_structure` names the kit piece whose asset it uses, or is `null`.
Assigning or replacing it never changes the object's entity id.

Three sizes stay separate, each editable on its own:
- `dimensions_m` is the physical size: the collider and footprint.
- The visual keeps the artwork's proportions. It is scaled uniformly to `presentation.height_m` metres tall, or to
  the physical height when that is left out. Each placement reports `visual_size_m`, what is drawn.
- `presentation.fit: stretch` fits each axis to `dimensions_m` and distorts the artwork. Use it only when asked.

When you assign art to a placeholder, you may propose new `dimensions_m` that suit it.

**3D meshes from Trixel (pack `trixel`):**
- A kit structure whose `asset` is a Trixel `.obj` (for example `trixel:pixel_geometry/courtyard_parts/pillar.obj`)
  is a 3D mesh. The object using it must have `presentation {type: mesh}`. A mesh has no `region`.
- Read `{"op": "describe_asset", "asset": "<pack>:<path>"}` before assigning one. It gives the bounds in metres, the
  frame (metres, right-handed, +y up, front -z), the pivot (the bottom centre of its bounding box), the counts,
  UVs, materials and textures, and the SHA-256 of every file. Compare its size with the object's `dimensions_m`.
- One control sets a mesh's drawn size: `presentation.height_m` (default: the physical height). The mesh is scaled
  uniformly, its bottom centre is set on the anchor, and then `rotation_y_deg` turns it. The structure's `at`/`size`
  do not resize a placed object.
- `construct_dry_run` reports each object's `visual_size_m` next to `dimensions_m`, and a `fit_warning` when they
  differ by more than 25% on an axis. Resolve the warning (set `height_m`, or revise `dimensions_m`), or say why
  you keep it.
- The registry pins the OBJ, its MTL and its textures. If any file later changes, Godot draws the declared box and
  reports it, and the environment must be rebuilt.
- Only existing Trixel exports can be assigned. Generating a new mesh on request is not connected.

**`entrances`** are `{id, kind, at, facing_deg, width_m, height_m, to, kit_entrance}`.
- On an enclosure wall, an entrance cuts an opening.
- Anywhere else it is a portal frame, and nothing is cut.

**Other fields:**
- `relations` take the form `{subject, relation, object}`. RCC-8 (`DC` … `NTPPI`), `above`, `below`, `near`, `connected` and `on`.
- `construction_limits` is required when there are surfaces or volumes: `{wall_thickness_m, max_walk_slope_deg, max_riser_m, min_tread_m, joint_tolerance_m}`.
- Use the examples' limits unless the scene needs others: 0.5 m walls, 30° slope, 0.35 m riser, 0.25 m tread, 0.01 m joint.
- `measurement_basis.basis_id` is `pyroclast_10m` or `worldfield_fixture_4m`. `bounds_m` is `{width, depth, height}`.
- `materials` maps a surface class to a Trixel terrain recipe, with `fit` `exact`, `substitute` or `missing`:
  `beach.tidal_flats`, `cave.dark_descent`, `default.generic`, `desert.arid_flats`, `forest.dense_canopy`,
  `mountain.rocky_ridge`, `ocean.deep_current`, `swamp.murky_bog`, `tundra.frozen_plain`, `volcano.branching_lava`.
- `terrain.profile` is one of `arid_desert`, `coastal_beach`, `default_wasteland`, `volcanic` or `cosmic`.
- `construction_gaps` lists `{consumer, missing}`: what still blocks this environment.

**Conventions** (copy the `conventions` key from an example):

| Term | Meaning |
|---|---|
| Units and axes | Metres, y up, north = −z. |
| Rotation | Compass degrees about +y: 0 north, 90 east, 180 south, 270 west. |
| Origin | The environment's centre at its walking level. |
| Surface `at` | The centre of its *start edge* on the top face, **not its centre**. The part runs `depth` forward from there. |
| Volume `at` | The centre of its box. |
| Entrance `at` | The bottom centre of the opening. `facing_deg` is the walking-in direction. |

**Checked automatically, and refused rather than fixed:**
- joints between `from`/`to` parts;
- slopes, risers and treads against the limits;
- solids passing through each other;
- ground-supported parts inside voids;
- walls and ground-supported parts with a gap under them on terrain;
- objects off their support, too steep, overlapping, or without clearance.

## 4. Known limits (design around them, and say so)

- No step-up: a walker climbs only a riser lower than its own radius. The default walker radius is 0.5 m, so keep
  risers at or under 0.35 m.
- Fast movement can pass through a thin wall (contacts are discrete). Keep walls at least `wall_thickness_m` thick.
- Each wall face can hold at most one opening.
- An entrance to another environment is built and reported, but walking through it does not change scenes yet.
- Terrain regions compile only as `flat` (at 0 m) and `mound`. `arid_desert` colours ground by height band, so a
  region's `surface` cannot force its recipe.
- Ground support is not checked inside an enclosure. A part marked `support: ground` high above the floor passes, so
  mark it `floating`.
- Foundry cannot run construction itself yet. Foundry calling these operations through EngAInOS is planned, not built.

## 5. Facts versus design values

- Every number is a **design value** unless an item's `says` quotes it, for example "a hundred feet".
- Each item has `basis: world_fact` or `basis: design`.
- A `world_fact` needs both of these:
  - `says`: what the chapter says exists, what it is or what it is made of, or how it relates to something;
  - `evidence`: one or more line references from the record's **own chapter**, as `<book>/<chapter>.md@<sha256>#L<n>`.

  Only cite lines you were shown, with the file and hash from a `chapter` read, `SCENE_DISCOVERY` or the scene context.
- One record cites one chapter. Never mark a design choice as a world fact.
- Figurative wording is not a physical feature. When the text leaves something open, say so in a `note` or in
  `construction_gaps`. Do not decide it silently.
- Keep stable ids. If a kit piece already exists for a thing, reuse its id as `kit_structure`, or as `kit_entrance`
  for entrances.

## 6. How to send a construction requirement to Foundry

Until Foundry can run construction itself, Foundry's job is to **record your requirement as a data file** for the
owner. It does not build anything.

**Write the record as a construction draft** (`create_draft`, see the reading instructions), correct it with
`patch_draft`, and check it with `check_draft` (`full`). Then `propose_construction` names the revision and its
passing check. EngAIn writes the file's exact text from that revision and registers the proposal under your identity.
The file is `acceptance_game/construction_proposals/<slug>.spatial.md` (the slug is lowercase with underscores, for
example `obsidian_stairwell`). It holds the record id, the draft revision and its hash, the check, the record in a
fenced `yaml` block, any citations you removed and why, and your "Open assumptions".

A revision that has not passed a full check is never proposed. No other proposal (an `[EDITOR_REQUEST]` or
`propose_edit`) may write into the construction folder: Foundry's grant for it protects that folder.

After that, the owner reviews the file and moves it into the Codex record. The owner then runs the checker and
`codex construct`, and approves the result in scene truth. Only then does it become a playable constructed scene.

If Foundry's report says the edit was refused or out of scope, tell the owner. Do not retry with a guessed different path.

## 7. The worked examples, and what they are not

Four records in the Codex folder `Environments` show the contract in use. Read them with `codex_record`:

| Record | Shows |
|---|---|
| `Env · compound_1` | `terrain_field`: regions, perimeter walls, buildings and props placed on the yard, a gate portal and a door |
| `Env · command center (former Overseer's quarters)` | `enclosed`: one enclosure with a door cut in it, and pillars |
| `Env · Heartpeak` | `enclosed`: a cavern with a causeway, stairs and an archway cut through a wall |
| `Env · obsidian stairwell` | `open_void`: floating landings and stair flights joined by `from`/`to`, over a void |

Claude prepared them with the owner. **They are not the test of whether you can do this on your own**; that is a new
environment the owner chooses. Do not reuse their numbers or layouts: derive each environment from its own
manuscript lines.
