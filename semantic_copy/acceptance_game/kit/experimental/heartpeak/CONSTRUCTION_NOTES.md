# Provisional Heartpeak Study — Construction Notes

Status: exploratory manuscript study, self-contained in this folder, and not a declaration of canon.

## Files created

Only these two files comprise this construction:

1. `res://acceptance_game/kit/experimental/heartpeak/heartpeak.tscn`
2. `res://acceptance_game/kit/experimental/heartpeak/CONSTRUCTION_NOTES.md`

No GDScript, shader code, tool script, inline script, embedded executable code, or other project file was created, modified, referenced as new code, or attached to `heartpeak.tscn`. The scene instances the pre-existing `res://acceptance_game/kit/codex_player.tscn` unchanged, as required; that existing kit scene retains its existing movement implementation.

## Codex identity and review basis

- Scene: `scene.codex_heartpeak`
- Codex record: `proposed.loc.heartpeak#environment`
- Export SHA-256: `ca97c7e201c7e8b4fdb1bbc76c86bcef4ca79ec160123eeb15ef1f3f39d61b72`
- Authoritative evidence reviewed independently: manuscript lines [74], [76], [78], [80], [82], [84], and [86] in `res://acceptance_game/discovery/scene.codex_heartpeak.discovery.json`.

The discovery packet explicitly states that its inventory/readings are unreviewed and that a Stage 2 `no` verdict can be wrong. Construction decisions therefore follow the manuscript text, not Stage 2 classifications.

## Declarative scene and traversal

`heartpeak.tscn` contains only declarative Godot nodes and resources: primitive meshes, `StandardMaterial3D` resources, static collision, lights, labels, an environment, the existing packed player scene, and an `AnimationPlayer`. There are no attached or inline scripts in this scene.

The existing `codex_player.tscn` is instanced as `char__jorik` at the cloud-plaza approach. Its existing `CharacterBody3D`, capsule collision, camera, gravity, and physical-key movement are left untouched. The entire route is built as connected walkable geometry so F6 traversal requires no triggers, teleports, interactions, or shared-input changes.

The carried-over node names are used exactly:

- `heartpeak__ground`
- `heartpeak__cavern_wall_north`
- `heartpeak__heartpeak_spire`
- `heartpeak__glacial_arch`
- `heartpeak__spire_fold`
- `char__jorik`

## Construction decisions with manuscript evidence

### 1. Cloud plaza, dais, sigils, plinth, and captured storm-light

A narrow cloud-stone approach leads onto a vast circular dais. Two luminous rings and twenty radial rune-like marks provide a provisional visual treatment for harmonic sigils that pulse faintly with inner light. A blue-ice cylinder at the center represents the flawless blue-ice plinth. [74]

Above the plinth, three translucent emissive rings surround a contained luminous core. This is a placeholder reading of the sphere of swirling, captured storm-light and raw chaotic chroniton energy. [74]

The environmental-only `AnimationPlayer` rotates two storm-light rings, pulses the core scale, and varies local light intensity. It juxtaposes energetic motion with a contained center to suggest the progression toward a pulsing ordered sphere and calm humming orb. It is not a playable harmonization mechanic and claims no player agency. [74] [76]

### 2. Glacial arch

A tall pair of blue-ice piers and a faceted crown form the towering archway carved from glacial ice that leads away from the dais toward Heartpeak. [76]

### 3. Transparent-ice causeway, chasm, frozen air, and distant Spire

Beyond the arch is a narrow transparent-ice causeway crossing open depth. Dark mountain-core masses, a near-black background, blue height fog, cold ambient illumination, and directional frozen light make the chasm read as visually fathomless and the atmosphere as frozen. [78]

Invisible collision strips run along the causeway edges. They provide test-safe traversal without rendering or inventing railings. [78]

The single dark-metal Spire apex is staged far below and ahead of the causeway, embedded among mountain-core masses and the lower cavern floor. This establishes the manuscript's bridge-level view before the same geometry is approached below. [78]

### 4. Non-canonical walkable descent

The manuscript states that Geralt steps onto the elevated ice bridge [78] and subsequently kneels before the Spire apex embedded in the cavern floor [80], but it does not describe the spatial connection between those locations.

For F6 traversal, the scene therefore uses a continuous, gently sloped frozen-light ramp from the causeway to the lower cavern. It has invisible side collision and decorative shimmering layers. The node is explicitly named `ProvisionalFrozenLightDescent_NON_CANON`, and a world-space label identifies it as a non-canonical traversal assumption.

The ramp is deliberately non-mechanical: it is not a lift, teleporter, portal, canonical stair, or claimed Heartpeak structure. Its length, slope, and location are staging choices made only to keep the study walkable.

### 5. Lower cavern and Needle Spire apex

The lower Heartpeak destination has an icy walkable floor enclosed by dark mountain-core placeholder masses. The north cavern mass carries the exact node name `heartpeak__cavern_wall_north`. [80]

The `heartpeak__heartpeak_spire` apex is a large, tapered, cold dark-metal primitive embedded through the icy floor. Its broad lower portion disappears beneath the floor to imply colossal buried scale rather than presenting the visible apex as the whole structure. [78] [80]

Five emissive rings and eight vertical strands provide lattice-like placeholder detail for the complex chroniton pathways and foundational chroniton lattice. These details are visual only. They do not implement or imply functioning primary vrill collectors. [80] [82]

A low blue internal light and a thin floor readability ring represent dormant power settling into deep, contained internal resonance. There is no archive activation, beacon, Akashic access, vrill harvesting, gate, or teleportation functionality. [78] [82] [84]

The far-below bridge view and the cavern encounter deliberately use the same Spire geometry. Its exact dimensions and buried proportion remain provisional.

### 6. Shimmering fold and physically connected obsidian stairwell

Beside the Spire, `heartpeak__spire_fold` consists of close, overlapping translucent planes. Their subtle environmental animation compresses and shifts the visual field without a torn rim, threshold trigger, or portal interaction. This represents reality folding rather than tearing. [86]

A walkable icy connector passes through the non-interactive fold visual into an obsidian staircase that physically descends toward a matte-black terminus. The stairwell has ordinary static collision and requires no trigger or teleport. [86]

The manuscript transitions instantaneously from the Spire to the stairwell, but does not establish that both spaces are physically adjacent or walkably connected. Making the fold and stairwell a continuous path is an explicit exploratory traversal assumption made to satisfy F6 walkability. It is not manuscript canon. The stairwell's visible length, width, orientation, walls, and dark terminus are provisional staging choices. [86]

## Placeholder and asset accounting

Existing asset used:

- `res://acceptance_game/kit/codex_player.tscn`, instanced unchanged for its existing movement, camera, and collision.

Primitive placeholders used:

- `BoxMesh`: cloud approach, causeway, ramp, cavern floor/walls, mountain core, fold layers, lattice strands, and stairs.
- `CylinderMesh`: dais, blue-ice plinth, and tapered Spire apex.
- `TorusMesh`: harmonic sigils, storm-light swirls, lattice rings, and resonance/readability rings.
- `SphereMesh`: contained storm-light core.
- `StandardMaterial3D`: cloud stone, transparent ice, blue ice, emissive sigils, storm-light, mountain core, cold dark metal, contained resonance, shimmering fold, obsidian, and darkness.
- `DirectionalLight3D`, `OmniLight3D`, and fogged `WorldEnvironment`: frozen atmosphere and manuscript-driven readability.
- `Label3D`: provisional-study and non-canon-assumption notices.

These placeholders do not assert exact color, material finish, dimensions, architecture, or technology beyond the cited manuscript descriptions.

No unrelated Mainline brick ground, boundary-wall test enclosure, red sphere, or other Mainline test geometry is included.

## Excluded references and mechanics

No local explorable geometry was created for the Whispering Stone, Nexus, Grand Spire, Akashic Records, deep skein, primary vrill collectors, or other remote/contextual references. [74] [78] [80] [82]

No harmonization game, vrill collection, harvester, archive activation, Akashic access, beacon, interaction point, triggered transition, teleportation, or portal mechanic was implemented. The `AnimationPlayer` affects environmental visuals and light only. [74] [76] [80] [82] [84] [86]

## Independent disagreements with Stage 2

The following Stage 2 negative verdicts conflict with direct manuscript statements and were rejected:

- Ice bridge/causeway: Stage 2 repeatedly says `no`, while [78] explicitly states “a narrow causeway of pure, transparent ice.”
- Chasm: Stage 2 says `no`, while [78] explicitly states the causeway spans “a fathomless chasm.”
- Frozen air: Stage 2 says `no`, while [78] explicitly describes Geralt's voice echoing “in the frozen air.”
- Glacial arch: a Stage 2 reading says `no`, while [76] explicitly states “a towering archway carved from glacial ice.”
- Storm-light: several Stage 2 readings say `no`, while [74] explicitly states “a sphere of swirling, captured storm-light” and raw chaotic chroniton energy; [76] explicitly supplies the contained ordered and calm state.
- Icy floor: Stage 2 says `no` in relevant readings, while [80] explicitly places the apex “in the icy floor of the Heartpeak cavern.”
- Dark-metal Spire: some Stage 2 readings say `no`, while [78] explicitly states “a colossal spike of dark Annunaki metal,” and [80] calls it cold metal.
- Obsidian stairwell: one Heartpeak-Spire reading says `no`, while [86] explicitly places Geralt and Jorik on “an obsidian stairwell descending into infinite darkness.”

These verdicts appear to reflect narrow or mismatched reading subjects rather than absence from the scene manuscript. They cannot override the authoritative text.

## Remaining unresolved assumptions

- Exact plaza, dais, arch, causeway, cavern, and stairwell dimensions are not supplied.
- Exact compass directions and distances are not supplied.
- The bridge-to-cavern connection is absent and is represented only by the explicitly non-canonical walkable frozen-light ramp.
- The fold-to-stairwell physical adjacency is not established; physical continuity is a test-traversal assumption.
- The Spire's exact visible-to-buried proportion and mountain-core topology are not supplied.
- The storm-light's energetic and contained cues are presented simultaneously for environmental readability, not as a canonical simultaneous state.
- Invisible path-safety collision is a testing accommodation, not an in-world structure.

## F6 instructions

1. Open `res://acceptance_game/kit/experimental/heartpeak/heartpeak.tscn` in Godot.
2. Press F6 to run the current scene.
3. Use the existing Codex player's physical-key controls: `W`, `A`, `S`, and `D`.
4. Walk north from the cloud-plaza approach onto the circular dais.
5. Continue through `heartpeak__glacial_arch` and cross the narrow transparent causeway. Invisible test collision protects both edges.
6. Follow the clearly labeled non-canonical frozen-light ramp down into the lower cavern.
7. Walk around the embedded Spire apex and through the non-interactive shimmering fold visual.
8. Continue directly onto the connected obsidian staircase and descend toward darkness.

No input-map setup, interaction key, trigger, scene transition, or main-scene modification is required.

## Validation

Static validation passed for the two-file scope, sole external packed-scene reference, absence of script/code resources, resource-reference integrity, load-step count, unique node paths, parent ordering, all required node names, environmental-animation autoplay, absence of trigger/area nodes, collision presence, manuscript citations, and documented Stage 2 disagreements.

A Godot runtime/F6 validation could not be executed in the authorized sandbox. The configured `/home/mytruelove/.local/bin/godot` symlink targets `/home/mytruelove/applications/Godot_v4.6.1-stable_linux.x86_64`, but that target is outside the mounted filesystem and is unavailable here. No unrelated scene was run, and no external access, tool installation, dependency download, or authority expansion was attempted.

## Protection and scope confirmation

Only `heartpeak.tscn` and `CONSTRUCTION_NOTES.md` in `res://acceptance_game/kit/experimental/heartpeak/` were created or modified for this construction. No Codex record, discovery packet, existing kit piece, human asset, shared input setting, project setting, autoload, engine architecture, protected file, or file outside this folder was modified.

The scene contains no attached scripts, no inline scripts, no new executable resource, and no reference to any newly created code. Its sole external resource is the required pre-existing `codex_player.tscn` packed scene.
