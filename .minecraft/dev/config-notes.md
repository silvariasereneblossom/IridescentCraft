# Config notes

The pack's own notes on mod config files. A Forge config (`*.toml` built from a mod's `ForgeConfigSpec`) keeps
only the comments the mod's spec carries: at every load Forge compares each comment with the spec, and when one
differs it logs `Configuration file ... is not correct. Correcting` and writes the file again, comments from the
spec, values kept. On the server that happens at every deploy, since the sync puts the repo copy back. So a note
of the pack's own goes here, never into the `.toml`, and the three repo copies of such a file (`config/`,
`server_distribution/config/`, `distribution/client/config/`) are kept byte for byte as Forge writes them.

To see what Forge writes: boot the pack on the rig with `-Keep`
(`powershell -ExecutionPolicy Bypass -File .minecraft\dev\boot\boot.ps1 -Ref <commit> -Keep`) and read the file under
`/dev/shm/icraft-boot-<user>/run/config/` (WSL); `logs/debug.log` there names each key whose comment did not
match ("The comment on key ... does not match the spec").

## `config/everydayxp/rpgseteffects/rpgseteffects.toml` (RPG Set Effects, inside Class Artifacts)

`[gui] showInventoryButton = true` stays on. Class Artifacts builds its "Sets" button at (guiLeft+90, guiTop+60),
on top of the recipe-book button; `iridescent_tetra_expansion` (`SetsButtonAnchor`) re-anchors it every frame to
(guiLeft+126, guiTop+64), just right of the recipe-book button. It is the only GUI entry point to the Set Equipment
screen, where the artifact and relic slots live (keybind: Alt+Y; also `/icraftsets`).

This note stood in the `.toml` above `showInventoryButton` until 2026-10-15; Forge stripped it at every boot.

## `config/iridescent_difficulty-common.toml` (the pack's own difficulty mod)

The comments of this file are the mod's (`iridescent-difficulty-mod`, `DifficultyConfig.java`): to change one,
change the spec and release the jar (`custom-jar-release`), then copy what Forge writes into the three repo copies.
Until 2026-10-15 the repo copies carried a shortened `damageMultiplierPct` comment and Forge rewrote the file at
every boot.

## `config/adaptive_performance_tweaks/spawn.toml` and `spawn/*.toml` (APTweaks: Spawn 11.6.1)

Operator ruling 6 of 2026-12-28: the spawn limiter is off. The module must not be able to cancel an entity join,
because it cancels `EntityJoinLevelEvent` for entities loading back in with their chunk as well, and a cancelled
entity is not saved again (unnamed vanilla animals, tamed horses, donkeys and llamas, leashed animals, iron golems).

What is set, and what each value does (read from the jar's bytecode, `SpawnManager.handleSpawnEvent`):

- `spawnLimitationLimiter = 0`: was 16, which cancelled every 17th spawn or join event of any type. `> 0` is the test.
- `spawnLimitationMaxMobsPerWorld = 0` and `spawnLimitationMaxMobsPerServer = 0`: were 128 and 512 entities of one
  type; at the cap every further spawn or join of that type was cancelled. `> 0` is the test for both.
- `Enabled = false` in all 17 files under `spawn/`: each list gives its mobs a per-world and per-server limit that
  cancels spawns and joins while the server is under high load. The limits have a minimum of 1, so the lists can
  only be switched off. A mob on no list falls back to the two global caps above, which are now 0 (off).
  `NetherSpawn.toml`'s own `Enabled` is never read: its lists follow `MinecraftSpawn.toml`.

Traps:

- `spawnLimitationEnabled` only chooses whether four lines are logged at server start. Setting it to `false` turns
  nothing off.
- Do not set a cap back above 0 or re-enable a list to "tune" spawns: every one of them cancels chunk-load joins.

Still on, and limited to new spawns (`MobSpawnEvent.FinalizeSpawn`; a chunk-load join never reaches them):
`viewAreaEnabled = true` (no spawn where no player is in view range), `spawnLimitationMaxMobsPerPlayer = 32`
(no further spawn of a type that already has 32 around a player), `friendlyChunkSpawnRate = 9`.

## `config/mca.json` (Minecraft Comes Alive): `villagerTagsHacks = false`

`false` in all three trees since 2026-12-28. The operator set it to `false` on 2026-04-09 (`246aa804`, "Fix NPC
debug text": with the hack on, Jade showed debug text on MCA villagers), in the root tree and the server tree. Four
days later a commit of the dev instance's own files (`512ff884`, "New Logs") put the root copy back to `true`, and
the client distro's copy was `true` as well, so single player ran `true` and the server `false` (audit 2026-12-28,
CFG-05: the only gameplay key on which the server and client trees disagreed). The server has run `false` since
April; this makes single player the same. The key is read by MCA's `MixinEntityType` (how entity-type tag checks
answer for MCA villagers), on the logical server.

MCA rewrites this file when it loads: keep the three copies as it writes them, change values only.
