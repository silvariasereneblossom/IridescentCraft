# Walkable Mekanism Cables

One coremod script: Mekanism's cables, pipes, tubes, transporters and conductors have no collision, so players and mobs
walk through them. Their outline stays, so they can be targeted, configured and broken. It runs on the client and the
server; with it on one side only, the server and the client disagree about where a player can stand.

- Build and deploy to the three distros: `python mek-walkable-cables-mod/build.py`, then the custom-jar-release skill.
- The version is in `src/META-INF/mods.toml`.
- 1.0.0 and 1.0.1 patched the outline (`m_5940_`) instead of the collision (`m_5939_`). See the comment in the script.
