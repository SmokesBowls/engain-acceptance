# Construction proposal: echo_tower_remission_chambers

- Codex record: `proposed.loc.echo_tower_remission_chambers#environment`
- Draft: `draft_20261222_091652_dc8f5d5f` revision 7, content sha256 `561b5c703f70819704be8e110ce3fc7a5ad6f099cc0db2abbca3c0206a9bde58`
- EngAInOS check `check_38e66daabc87b375`: ok (enclosed, scene `scene.codex_echo_tower_remission_chambers_constructed`), validator `e93ca2c1b3a8c350`
- Status: a proposal for the owner. It is not in the Codex and not built.

## Record (front matter, yaml-render-v1)

```yaml
id: proposed.loc.echo_tower_remission_chambers#environment
category: environment
title: Env · Remission Chambers
location: Echo Tower — Remission Chambers
basis: design
canon_status: design_decision
record_origin: ch037-the-circle-of-progress
spatial:
  bounds_m: {depth: 22, height: 9, width: 26}
  construction: enclosed
  construction_gaps:
  - {consumer: trixel, missing: 'No compiler support for emissive colored lighting, transparent liquid radiance, suspended figures, animated pulsing, chroniton-blue veins, glyph projection, or lattice effects.'}
  - {consumer: assets, missing: No identified kit assets for crystalline containment cylinders or a glyph control plinth; null kit_structure requires generic mesh treatment.}
  construction_limits: {joint_tolerance_m: 0.01, max_riser_m: 0.35, max_walk_slope_deg: 30, min_tread_m: 0.25, wall_thickness_m: 0.5}
  contract: codex.environment_spatial.v1
  conventions: {entrance_at: bottom centre of the opening; facing_deg is the walking-in direction, north: -z, numbers: every number is a proposed design value unless an item's says quotes it, origin: centre of the environment at its reference walking level (y = 0), rotation: 'compass degrees about +y: 0 north (-z), 90 east (+x), 180 south, 270 west', surface_at: 'centre of the start edge, on the walking face; the surface runs depth along rotation_y_deg; rise_m is the height change along that run', units: m, up: +y, volume_at: centre of the box}
  materials:
    obsidian: {fit: substitute, note: No dedicated obsidian recipe is available; dark polished appearance is a presentation requirement., recipe: default.generic}
  measurement_basis: {basis_id: worldfield_fixture_4m, basis_status: provisional, source: design basis for a new Echo Tower interior}
  objects:
  - anchor: bottom_center
    basis: world_fact
    collision: {shape: cylinder}
    dimensions_m: {depth: 2.6, height: 6.2, width: 2.6}
    evidence: [book_07_light_resonance_and_the_function/037_the_circle_of_progress.md@e5882f991f2ecd7c71019bd633564d74eb6e9b0d686ae004a1d0919aceedf61b#L6]
    id: crimson_remission_cylinder
    kit_structure: crimson_remission_cylinder_visual
    note: Dimensions and position are design values; illumination and occupant are presentation requirements.
    placement: {clearance_m: 1.2, ground_snap: true, max_slope_deg: 2, mode: upright, 'on': chamber_floor, rotation_y_deg: 135}
    position_xz: [-9, 4]
    presentation: {type: billboard}
    says: One of five crystalline cylinders radiating intense crimson light, containing a blurred shifting form in liquid radiance.
  - anchor: bottom_center
    basis: world_fact
    collision: {shape: box}
    dimensions_m: {depth: 2.6, height: 6.2, width: 2.6}
    evidence: [book_07_light_resonance_and_the_function/037_the_circle_of_progress.md@e5882f991f2ecd7c71019bd633564d74eb6e9b0d686ae004a1d0919aceedf61b#L6]
    id: emerald_remission_cylinder
    kit_structure: null
    note: Dimensions and position are design values; illumination and occupant are presentation requirements.
    placement: {clearance_m: 1.2, ground_snap: true, max_slope_deg: 2, mode: upright, 'on': chamber_floor, rotation_y_deg: 0}
    position_xz: [-4.5, -2]
    presentation: {type: mesh}
    says: One of five crystalline cylinders radiating intense emerald light, containing a blurred shifting form in liquid radiance.
  - anchor: bottom_center
    basis: world_fact
    collision: {shape: box}
    dimensions_m: {depth: 2.6, height: 6.2, width: 2.6}
    evidence: [book_07_light_resonance_and_the_function/037_the_circle_of_progress.md@e5882f991f2ecd7c71019bd633564d74eb6e9b0d686ae004a1d0919aceedf61b#L6, book_07_light_resonance_and_the_function/037_the_circle_of_progress.md@e5882f991f2ecd7c71019bd633564d74eb6e9b0d686ae004a1d0919aceedf61b#L22]
    id: sapphire_remission_cylinder
    kit_structure: null
    note: Dimensions and position are design values; illumination, occupant, and lattice are presentation requirements.
    placement: {clearance_m: 1.2, ground_snap: true, max_slope_deg: 2, mode: upright, 'on': chamber_floor, rotation_y_deg: 0}
    position_xz: [0, -2]
    presentation: {type: mesh}
    says: One of five crystalline cylinders radiating intense sapphire light; Zypher weaves a complex chroniton lattice around it.
  - anchor: bottom_center
    basis: world_fact
    collision: {shape: box}
    dimensions_m: {depth: 2.6, height: 6.2, width: 2.6}
    evidence: [book_07_light_resonance_and_the_function/037_the_circle_of_progress.md@e5882f991f2ecd7c71019bd633564d74eb6e9b0d686ae004a1d0919aceedf61b#L6]
    id: violet_remission_cylinder
    kit_structure: null
    note: Dimensions and position are design values; illumination and occupant are presentation requirements.
    placement: {clearance_m: 1.2, ground_snap: true, max_slope_deg: 2, mode: upright, 'on': chamber_floor, rotation_y_deg: 0}
    position_xz: [4.5, -2]
    presentation: {type: mesh}
    says: One of five crystalline cylinders radiating intense violet light, containing a blurred shifting form in liquid radiance.
  - anchor: bottom_center
    basis: world_fact
    collision: {shape: box}
    dimensions_m: {depth: 2.6, height: 6.2, width: 2.6}
    evidence: [book_07_light_resonance_and_the_function/037_the_circle_of_progress.md@e5882f991f2ecd7c71019bd633564d74eb6e9b0d686ae004a1d0919aceedf61b#L6, book_07_light_resonance_and_the_function/037_the_circle_of_progress.md@e5882f991f2ecd7c71019bd633564d74eb6e9b0d686ae004a1d0919aceedf61b#L24]
    id: amber_remission_cylinder
    kit_structure: amber_remission_cylinder_visual
    note: Dimensions and position are design values; illumination and occupant are presentation requirements.
    placement: {clearance_m: 1.2, ground_snap: true, max_slope_deg: 2, mode: upright, 'on': chamber_floor, rotation_y_deg: 0}
    position_xz: [9, -2]
    presentation: {type: mesh}
    says: One of five crystalline cylinders radiating intense amber light; its pulsing light contains Oreck's fierce signature.
  - anchor: bottom_center
    basis: world_fact
    collision: {shape: box}
    dimensions_m: {depth: 0.9, height: 1.2, width: 1.5}
    evidence: [book_07_light_resonance_and_the_function/037_the_circle_of_progress.md@e5882f991f2ecd7c71019bd633564d74eb6e9b0d686ae004a1d0919aceedf61b#L4]
    id: zypher_control_plinth
    kit_structure: null
    note: Dimensions and position are design values; glyph projection and glow are presentation requirements.
    placement: {clearance_m: 1.5, ground_snap: true, max_slope_deg: 2, mode: upright, 'on': chamber_floor, rotation_y_deg: 180}
    position_xz: [0, 6]
    presentation: {type: mesh}
    says: A glowing control plinth stands around the spiraling bend before the Remission Chambers.
  relations:
  - {basis: design, object: remission_chamber_room, relation: NTPP, subject: crimson_remission_cylinder}
  - {basis: design, object: remission_chamber_room, relation: NTPP, subject: emerald_remission_cylinder}
  - {basis: design, object: remission_chamber_room, relation: NTPP, subject: sapphire_remission_cylinder}
  - {basis: design, object: remission_chamber_room, relation: NTPP, subject: violet_remission_cylinder}
  - {basis: design, object: remission_chamber_room, relation: NTPP, subject: amber_remission_cylinder}
  - {basis: design, object: remission_chamber_room, relation: NTPP, subject: zypher_control_plinth}
  status: proposed
  surfaces:
  - at: [0, 0, 11]
    basis: design
    id: chamber_floor
    kind: floor
    rotation_y_deg: 0
    size_m: {depth: 22, thickness: 0.4, width: 26}
    support: floating
    surface: obsidian
  volumes:
  - at: [0, 4.5, 0]
    basis: world_fact
    evidence: [book_07_light_resonance_and_the_function/037_the_circle_of_progress.md@e5882f991f2ecd7c71019bd633564d74eb6e9b0d686ae004a1d0919aceedf61b#L4, book_07_light_resonance_and_the_function/037_the_circle_of_progress.md@e5882f991f2ecd7c71019bd633564d74eb6e9b0d686ae004a1d0919aceedf61b#L6]
    id: remission_chamber_room
    kind: enclosure
    says: The Tower core changes to seamless obsidian veined with pulsing chroniton blue; beyond Zypher lies the Remission Chambers.
    size_m: {depth: 22, height: 9, width: 26}
    surface: obsidian
structures:
- asset: temp:characters/tran-zaron/New Folder/crimson_remission_cylinder.aseprite
  at: [-9, 4]
  id: crimson_remission_cylinder_visual
  kind: prop
  region: [0, 0, 84, 84]
  size: [2.6, 6.2]
- asset: trixel:pixel_geometry/courtyard_parts/pillar.obj
  at: [9, -2]
  id: amber_remission_cylinder_visual
  kind: prop
  size: [2.6, 6.2]
tags: [codex/environment, echo-tower, remission]
```

## Open assumptions

- The chamber dimensions, floor placement, cylinder positions, and plinth position are design values rather than measurements stated by the manuscript.
- default.generic is a substitute for the stated seamless obsidian because no dedicated obsidian recipe is available.
- The construction omits emissive colored lighting, liquid radiance, suspended figures, animated pulsing, chroniton-blue veins, glyph projection, and lattice effects because the current compiler cannot build them.
- Only the crimson cylinder has an identified temporary visual asset; the remaining cylinders and plinth use generic mesh treatment until assets are supplied.
- amber_remission_cylinder uses the existing Trixel pillar mesh through amber_remission_cylinder_visual; its position remains [9, -2] and its 2.6 m × 6.2 m provisional envelope is retained because native mesh dimensions were not supplied through the available inspection interface. Any fit adjustment must preserve the mesh aspect rather than stretch it.
