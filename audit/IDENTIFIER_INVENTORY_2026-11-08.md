# EngAIn + Trixel3.2D identifier inventory (read-only, interim identity directive)

Date: 2026-11-08. This is a read-only inventory. No IDs were changed to produce it, and no registry or ID Machine was created.
**Scope inspected:** the code that mints or carries IDs in:
- `tier1/engainos` (authority, bridgeroom)
- `tier2/godotsim`
- `tier3/mettaext` (passroom, scene_identity)
- `tier3/mettaextgen2`
- `tier2/cartographer`, `tier2/topologist`
- `trixel3.2d/trixel`
- the acceptance copy's `Main.gd` and `SimClient.gd`
- the clone's Dragon files

The production Stageroom index (49 chapters, 212 scenes) was checked by script.
**Not inspected in depth:** MrLore claim and entity IDs, Engionality clip IDs, the vault and ZON memory IDs, Topologist node and edge IDs, the AP/ZW engine state keys, and the Foundry workspace layout.

Each block below covers one family of identifiers. For each it gives the format, who mints it, how long it lives, who consumes it, and the known risks.

## 1. Authored and canon identities

**Chapter ID**
- Format: `chapter.book001.003_first_contact`
- Minted by: Chapterroom (the scene packet directory name)
- Lifespan: persistent; follows the manuscript layout
- Consumers: Stageroom resolver, Gen2 (`chapter_id`)
- Risks: none found

**Scene ID (source)**
- Format: `scene.book001.003_first_contact.scene001`
- Minted by: Chapterroom packet header `@scene_id`
- Lifespan: persistent
- Consumers:
  - Passroom file names and `scene_id`
  - the 8765 `/load_scene` request and its `scene_ref.scene_id`
  - the editor authority's scene_ref
  - Gen2 `chapterroom_scene_id`
  - Dragon's scene block
- Risks: 22 of 212 IDs have no book prefix, for example `scene.003_first_contact` and `scene.001_the_garden_genesis`. They would collide across books if another book reused a chapter slug. There are no collisions today.

**Older chapter-splitter scene and stage IDs**
- Format: `scene.{n}_{slug}`, `stage.bookB.chapterC.sliceN`, `source.bookB…`, `scene.bookB.chapterC.stageS`
- Minted by: `tools/chapter_splitter/*`
- Lifespan: persistent wherever they were written
- Consumers: older Stageroom outputs
- Risks: these are a different scene-ID format from the Chapterroom one, and the two must not be equated without a mapping.

**Character name**
- Format: `Senareth`, `Vairis`, …
- Minted by: the manuscript, through `world_rules.json` canonical names
- Lifespan: persistent
- Consumers: Pass 2 and Pass 5 canonicalisation, the runtime, Dragon
- Risks: names are the only character identity. There is no authored character ID; aliases are resolved per pipeline (see section 2).

**Scene meta (location and time)**
- Format: free text, `Earth coastline landing beach`
- Minted by: Chapterroom `@scene_meta_*`
- Lifespan: persistent
- Consumers: Pass 4 `@where`/`@when` (now with `anchor_provenance`), Dragon's block
- Risks: this is text, not a location identity.

## 2. Extracted and derived identities (pipeline-local)

**Passroom entity ID**
- Format: `senareth`
- Minted by: Pass 5 `_slugify(canonical name)`: lowercase, dots removed, spaces become `_`
- Lifespan: one regeneration
- Consumers:
  - runtime `entities` keys
  - the bridge (`strip().lower()`)
  - `Main.gd` `actor.name = entity_id`
- Risks:
  - The ID is derived from the name, so if the name changes or resolves to a different alias, the ID changes.
  - The runtime bridge lowercases the ID but doesn't slugify it. A name with spaces could produce different IDs in Pass 5 and the bridge.

**Passroom location ID**
- Format: `locations[].id`, the lowercased last segment of `where`
- Minted by: Pass 5 `_derive_locations`
- Lifespan: one regeneration
- Consumers: only `TrixelEnvironmentPlanner.gd`, which only counts entries; no ID consumer was found.
- Risks:
  - **The ID changed in the reference scene**: from `unknown` to `earth coastline landing beach`, because `where` is now authored. This was not reported earlier.
  - The new ID contains spaces because it isn't slugified, unlike entity IDs.

**Runtime extractor entity key**
- Format: card key
- Minted by: runtime `SceneExtractor`, from prose
- Lifespan: one runtime process
- Consumers: runtime `entities`
- Risks: a second extraction path, now labelled `entity_source: runtime_scene_extractor`. Names Passroom rejected are no longer re-added.

**Gen2 references**
- Format: `ent_NNN` / `loc_NNN`
- Minted by: Gen2 reconciler
- Lifespan: **one run only**, documented as "refs mean nothing outside this run"
- Consumers: Gen2 artifact
- Risks: they must never be promoted. The design already forbids it.

**Gen2 run ID and alias candidates**
- Format: `gen2run_<sha16>`, `alias_candidate`
- Minted by: Gen2 assembler
- Lifespan: per artifact
- Consumers: review
- Risks: alias candidates are proposals, not merges. This is correct as designed.

**Gen2 runtime_stage_id**
- Format: must be `null`
- Minted by: reserved for EngAInOS promotion
- Lifespan: not applicable
- Consumers: not applicable
- Risks: the slot that marks where the future ID Machine connects. It is unimplemented, deliberately.

**Cartographer artifact ID**
- Format: `metric_layout.{source_artifact_id}`
- Minted by: Cartographer layout solver
- Lifespan: per artifact
- Consumers: Cartographer and Topologist
- Risks: derived from Topologist's `artifact_id`. Node and place IDs were not inspected.

## 3. Runtime instance identities (process-local, not canonical)

**Runtime scene ID (canonical form)**
- Format: `scene.book001_003_first_contact_scene001`
- Minted by: `tier3/mettaext/scene_identity.canonical_scene_id`: lowercase, every non-alphanumeric character becomes `_`, plus a numeric pad
- Lifespan: one runtime load
- Consumers:
  - the runtime snapshot `scene_id`
  - the `scene_activation` stamp
  - Trixel apply testimony
- Risks:
  - The rewrite is many-to-one: `scene.book001.003_first_contact.scene001` and `scene.book001_003.first_contact_scene001` both map to the same canonical ID.
  - `scene_id_aliases` widens matching further.
  - There are no collisions in today's 212 scenes.
  - **The mapping is now recorded:** `snapshot.scene.source_scene_id` keeps the original ID.

**runtime_instance_id**
- Format: `uuid4().hex`
- Minted by: `EngAInRuntime.__init__`
- Lifespan: one process
- Consumers: the `scene_activation` stamp, presentation observation
- Risks: none; process-local by design.

**scene_activation stamp**
- Format: `{runtime_instance_id, load_seq, scene_id}`
- Minted by: `SceneManager.load_scene`
- Lifespan: one load
- Consumers: presentation observation, Trixel live apply, Godot testimony
- Risks: a contracted three-field identity. Adding `source_scene_id` to it broke 7 tests, so it was kept out.

**Delta, intent and history counters**
- Formats: `spatial_N`, `intent_N`, `history_N`, `world_<hex8>` (epoch)
- Minted by: adapters, Intent Shadow, history log, protocol envelope
- Lifespan: one process
- Consumers: logs and replay
- Risks: the counters restart at each process start, so the IDs repeat across restarts. Never treat them as persistent.

**Godot node name**
- Format: `actor.name = entity_id`, `marker.name = eid`
- Minted by: `Main.gd`
- Lifespan: one scene instance
- Consumers: Godot scene tree
- Risks: an implementation handle, not identity. Godot renames siblings with the same name.

## 4. Authorization and session identities (credential plane, kept separate from identity)

**Scene-load operator ID**
- Format: free string, from `ENGAIN_OPERATOR_ID`
- Minted by: launch environment only. SimClient sends it as `actor_id` with `actor_authority_tier: 2`.
- Lifespan: per launch
- Consumers: 8080 runtime gateway, which reads `actor_id` and the tier **from the request without verification** (D18)
- Risks:
  - No registry exists to resolve this ID against. It is self-declared.
  - Picking one counts as inventing an actor ID or tier, which the standing constraints forbid, so it needs your choice.
  - It does **not** need a global identity authority.

**Editor actor, client and installation IDs**
- Formats:
  - `actor_id`: a lowercase UUID
  - `installation_id`: `uuid5(proposer actor_id, project_id)`
  - `client_id`: a pattern-checked string
- Minted by: `EDITOR_EDIT_POLICY_V1` (currently `installations: {}`)
- Lifespan: policy-lifetime
- Consumers: editor edit authority, signed transport
- Risks: deterministic and verified. This is the only verified actor scheme found.

**Mandate, grant, authorization and promotion IDs**
- Formats: `mandate_<hex16>`, `grant_id`, `authorization_id`, `promotion_<hex16>`
- Minted by: editor edit authority (`secrets.token_hex`)
- Lifespan: TTL-bounded
- Consumers: Foundry executor, receipts
- Risks: random, so they have no collision risk.

**scene_ref**
- Format: `{scene_id: source ID, packet_sha256}`
- Minted by: scene server (8765), recomputed by the authority's verifier
- Lifespan: one packet version
- Consumers: mandate, report, Dragon's block
- Risks: content-addressed. It changes whenever the packet changes, which is intended.

**Trixel live-authority IDs**
- Formats: `engain-session-<hex32>`, `engain-activation-<hex>`, `grant_id`, token
- Minted by: `trixel32d_live_authority_state`
- Lifespan: one session
- Consumers: Trixel live route
- Risks: none found

**Presence claim owner and session claim token**
- Format: `uuid4().hex`
- Minted by: presence authority server, session claim registry
- Lifespan: one claim
- Consumers: presence and continuity
- Risks: none found

**Dragon profile and session IDs**
- Formats:
  - `profile_id: sol56…`
  - `persisted_session_id: 20260731_065008_63a62d` (genesis; must never be resumed)
  - binding file `provider_session_id`
- Minted by: Hermes, recorded in `dragon_identity.json` and the binding file
- Lifespan: persistent
- Consumers: Hermes adapter
- Risks: provider-issued, so EngAIn must not rewrite them.

**Shared session journal**
- Format: `sha256(shared_session_id)`, used as the `runtime/sessions/*.journal` file name
- Minted by: `session_journal.py`
- Lifespan: persistent
- Consumers: continuity
- Risks: none found

## 5. Trixel3.2D

**Request ID**
- Format: `t32dreq_<sha16 of body+provenance>`
- Minted by: EngAIn `assemble_surface_request`
- Lifespan: content-addressed
- Consumers: Trixel consumer, emitter, gates
- Risks: Trixel's own evidence tools hand-name IDs with the same prefix, such as `t32dreq_courtyard_hub`. These test fixtures are not hashes, so the prefix alone does not prove a request came from EngAIn.

**Drop ID**
- Format: `t32ddrop_<sha16 of payload>`
- Minted by: EngAIn dispatch and built-drop intake, and the Trixel consumer and emitter
- Lifespan: content-addressed
- Consumers: both sides; checked on intake
- Risks: none found

**Live-route slot directory**
- Format: `t32ddrop_<sha16(session, activation, request)>`
- Minted by: EngAIn `trixel32d_live_route`
- Lifespan: one session and activation
- Consumers: the runtime directories for requests and built drops
- Risks: **the same prefix as drop_id but a different derivation.** A slot name looks like a drop ID but is not one, so don't cross-match them.

**Surface ID**
- Format: `t32dsurface_<sha16(request_id:policy)>`
- Minted by: Trixel emitter (EngAIn's handshake gate recomputes it)
- Lifespan: content-addressed
- Consumers: built drop, apply executor
- Risks: none found

**Recipe ID**
- Format: `beach.tidal_flats`, `ocean.deep_current`, …
- Minted by: Trixel recipe file names
- Lifespan: persistent within Trixel
- Consumers: Trixel builder
- Risks: Trixel's own namespace. It must not be equated with Passroom's `terrain_family` or `environment` labels; that mapping would be a recorded conversion.

## 6. Conversions currently happening (to be logged, not made permanent)

**Recorded:**
1. `source_scene_id` becomes the runtime `scene_id` through `canonical_scene_id`. The original is kept in the snapshot.
2. The packet becomes `scene_ref.packet_sha256`. The scene server and the authority compute it with the same rule.

**Not recorded anywhere:**
1. A character name becomes a Pass 5 slug, then a runtime key, then a Godot node name.
2. `where` becomes a location ID.
3. Passroom `terrain_family` becomes a WorldField `terrain_profile`. WorldField reads different field names, so this conversion is currently broken.
4. A WorldField profile becomes a Trixel recipe.

## 7. Conflicts and blockers found (reported, not rewritten)

1. **Location ID changed:** in the reference scene, `locations[0].id` went from `unknown` to `earth coastline landing beach`. It is a side effect of the authored-location repair. The ID is unslugified and has no consumer by ID.
2. **Book-less scene IDs:** 22 scene IDs carry no book number. The cross-book collision risk is latent.
3. **Canonical rewrite is many-to-one:** the runtime's scene-ID rewrite can map two different IDs to the same one. It is safe today because the original is now kept beside it.
4. **Shared `t32ddrop_` prefix:** the same prefix is used for content-addressed drop IDs and session-scoped slot directories.
5. **Operator ID:** it is self-declared and unverified, which is the D18 finding. Live scene load stays blocked until you choose an existing operator ID and tier. That choice does not require the ID Machine.
6. **No authored character ID:** character identity is the name throughout. Alias resolution (Gen2 alias candidates, `world_rules` canonical names) is per pipeline, and no cross-system reconciliation exists, by design, until the ID Machine.

---

# Addendum (2026-11-08, second pass)

**Status:** accepted as an interim diagnostic, not as an identity specification. Nothing below migrates, renames or re-mints any ID.

## A. The 22 scene IDs without a book number (production Stageroom, read-only)

The table lists each ID as authored in the packet, its packet directory, and the form the runtime rewrites it to (`canonical_scene_id`).

| Packet `@scene_id` | Chapter directory | Runtime form |
|---|---|---|
| `scene.001_the_garden_genesis.scene001` | `chapter.001_the_garden_genesis` | `scene.001_the_garden_genesis_scene001` |
| `scene.001_the_garden_genesis.scene002` | `chapter.001_the_garden_genesis` | `scene.001_the_garden_genesis_scene002` |
| `scene.002_book_01_book_of_genesis_002_molten_descent.scene001` | `chapter.002_book_01_book_of_genesis_002_molten_descent` | `scene.002_book_01_book_of_genesis_002_molten_descent_scene001` |
| `scene.002_book_01_book_of_genesis_002_molten_descent.scene002` | `chapter.002_book_01_book_of_genesis_002_molten_descent` | `scene.002_book_01_book_of_genesis_002_molten_descent_scene002` |
| `scene.003_first_contact.scene001` | `chapter.003_first_contact` | `scene.003_first_contact_scene001` |
| `scene.003_first_contact.scene002` | `chapter.003_first_contact` | `scene.003_first_contact_scene002` |
| `scene.003_first_contact.scene003` | `chapter.003_first_contact` | `scene.003_first_contact_scene003` |
| `scene.004_the_convergence.scene001` | `chapter.004_the_convergence` | `scene.004_the_convergence_scene001` |
| `scene.004_the_convergence.scene002` | `chapter.004_the_convergence` | `scene.004_the_convergence_scene002` |
| `scene.045_the_homecoming.scene001` | `chapter.045_the_homecoming` | `scene.045_the_homecoming_scene001` |
| `scene.045_the_homecoming.scene002` | `chapter.045_the_homecoming` | `scene.045_the_homecoming_scene002` |
| `scene.045_the_homecoming.scene003` | `chapter.045_the_homecoming` | `scene.045_the_homecoming_scene003` |
| `scene.045_the_homecoming.scene004` | `chapter.045_the_homecoming` | `scene.045_the_homecoming_scene004` |
| `scene.088_the_silent_tower.scene001` | `chapter.088_the_silent_tower` | `scene.088_the_silent_tower_scene001` |
| `scene.101_orchestration_test.scene001` | `chapter.101_orchestration_test` | `scene.101_orchestration_test_scene001` |
| `scene.102_delegation_test.scene001` | `chapter.102_delegation_test` | `scene.102_delegation_test_scene001` |
| `scene.103_n2g_test.scene001` | `chapter.103_n2g_test` | `scene.103_n2g_test_scene001` |
| `scene.104_master_pipeline_test.scene001` | `chapter.104_master_pipeline_test` | `scene.104_master_pipeline_test_scene001` |
| `scene.999_abc_smoke.scene001` | `chapter.999_abc_smoke` | `scene.999_abc_smoke_scene001` |
| `scene.999_abc_smoke.scene002` | `chapter.999_abc_smoke` | `scene.999_abc_smoke_scene002` |
| `scene.999_abc_smoke.scene003` | `chapter.999_abc_smoke` | `scene.999_abc_smoke_scene003` |
| `scene.engain_spatial_smoke_chapter.scene001` | `chapter.engain_spatial_smoke_chapter` | `scene.engain_spatial_smoke_chapter_scene001` |

**Findings:**
- **Two ID families exist for the same chapter.** `chapter.003_first_contact` and `chapter.book001.003_first_contact` are both present, and so are `chapter.004_the_convergence` and `chapter.book001.004_the_convergence`.
  - The packets are **not** duplicates. Their scene boundaries differ: scene001 has 68 lines against 63, and scene002 has 67 against 35, with between 40 and 80 differing lines per scene.
  - They are the same narrative under two independent segmentations.
  - Under the directive this is an **unreconciled identity conflict**: it is flagged here and not merged. The `book001.*` family is the one used for the reference scene.
- **Some IDs are test or smoke fixtures:** 101 to 104, `999_abc_smoke` and `engain_spatial_smoke_chapter`. They share the production Stageroom namespace.
- **No collisions today.** Among the 212 IDs, no two rewrite to the same runtime form. The risk is latent: another book reusing a chapter slug, such as `003_first_contact`, would collide with these book-less IDs.

## B. The runtime's scene-ID rewrite can collide

The rule is `tier3/mettaext/scene_identity.canonical_scene_id`. It lowercases the ID and turns every character outside `[a-z0-9_]` into `_`. A leading chapter number is padded to 3 digits.
- **Many-to-one.** For example, `scene.book001.003_first_contact.scene001` and `scene.book001_003.first_contact_scene001` both become `scene.book001_003_first_contact_scene001`. Dots, spaces, hyphens and colons all collapse into `_`.
- **`scene_id_aliases()` widens matching further.** It accepts the forms without the prefix, the stripped forms and the slug forms.
- **The original is kept.** Since 2026-11-08, `snapshot.scene.source_scene_id` records the packet's own ID. `scene_ref` and Dragon's block use that original, never the runtime form.
- **Current state:** 0 collisions across the 212 production IDs. Nothing was migrated.
- **Remaining exposure:**
  - `scene_activation.scene_id` and Trixel's apply testimony carry only the runtime form. That three-field stamp is a contract, and adding the original ID to it broke 7 tests.
  - Any consumer that looks a scene up by its runtime form cannot tell two colliding sources apart.

## C. The two meanings of `t32ddrop_`

1. **Content-addressed drop ID:** `t32ddrop_` + the first 16 hex characters of the sha256 of the payload.
   - Minted by EngAIn in `trixel32d_request_dispatch.py:78` and `trixel32d_built_drop_intake.py:88`, and by Trixel in `trixel32d_request_drop_consumer.py:180`.
   - Checked by EngAIn in `trixel32d_built_drop_intake.py:159` and by Trixel in `trixel32d_request_drop_consumer.py:132`.
2. **Live-route slot directory:** `t32ddrop_` + the first 16 hex characters of a sha256 over the runtime session ID, the scene-load activation ID and the request bytes.
   - Minted at `tier1/engainos/bridgeroom/trixel32d_live_route.py:528`.
   - Used only as the folder name under `runtime/trixel32d_requests/` and `runtime/trixel32d_built_drops/`.
   - It is never written into an envelope.

Same prefix, different derivation, different lifespan. A slot folder name is not a valid drop ID for its own contents. Nothing was renamed. Never cross-match the two.

## D. Location ID side effect: now labelled (code change, uncommitted)

- **Change:** Pass 5 `_create_locations` now also emits `id_source: "derived:where_last_segment"` and `identity: "unresolved"`. The `id` value itself is unchanged.
- **Regression test:** `tier3/mettaext/tests/test_authored_scene_anchors.py::test_fixing_the_descriptive_location_assigns_no_persistent_identity`. It checks that:
  - both the default and the authored `where` produce a location marked derived and unresolved;
  - the scene ID and entity IDs stay identical when only the location changes.

## E. Notes on the proposed system prefixes (proposal only; nothing adopted in code)

The proposal is to prefix IDs by issuing system: `eng`, `topo`, `sim`, `cart`, `para`, `trix`, `world`, `mech`, with Gen2, Dragon and Foundry reserved.

Compatibility hazards were found against **current code**. Each would silently rewrite a `prefix:number` ID, which is exactly what the directive forbids:
- **Godot node names:** Godot replaces `:` (and `.`, `@`, `/`, `"`, `%`) in node names. `Main.gd` sets `actor.name = entity_id` and `marker.name = eid`, so `sim:234876` would become `sim_234876` in the scene tree.
- **Scene-ID rewrite:** `canonical_scene_id` and its slugify step turn `:` into `_`.
- **Pass 5 IDs:** Pass 5 `_slugify` keeps `:`, but the runtime bridge only lowercases. That part is consistent, but the IDs were not tested end to end.
- **Signed-transport client IDs** must match `^[a-z0-9][a-z0-9-]{2,63}$`, so `:` is rejected. These are client bindings, not object identities, so they arguably stay outside the scheme.
- **Prefixes already in use that look similar:**
  - Trixel already uses `t32dreq_`, `t32ddrop_` and `t32dsurface_`, against the proposed `trix`.
  - `protocol_envelope.py:236` mints epoch IDs as `world_<hex8>`. Those are EngAIn epochs, not WorldField, so they would be confusable with `world:`.
  - Cartographer already uses `metric_layout.<id>`.
- **Unassigned issuers found so far:**
  - Chapterroom and Mettaext: `scene.*`, `chapter.*`, Pass 5 slugs
  - MrLore
  - Engionality (`dlg_`, `anim_`, `vis_` clip IDs)
  - the editor authority (`mandate_`, `promotion_`)
  - Hermes/Dragon (provider session IDs)
  - Gen2 (`gen2run_`, run-local `ent_NNN`/`loc_NNN`)
- **`eng` and `sim` blur.** `history_N` and `intent_N` (EngAInOS core) and `spatial_N` (godotsim adapters) are process-local counters that restart at each process start. They would need to be either excluded from the scheme or given a process or instance qualifier.
