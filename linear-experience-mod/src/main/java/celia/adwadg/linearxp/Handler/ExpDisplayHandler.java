package celia.adwadg.linearxp.Handler;

import celia.adwadg.linearxp.LinearXp;
import celia.adwadg.linearxp.Utils.ExpUtils;
import celia.adwadg.linearxp.Utils.ExperienceCalculator;
import celia.adwadg.linearxp.Utils.XpMath;
import net.minecraft.world.entity.player.Player;
import net.minecraftforge.event.TickEvent;
import net.minecraftforge.eventbus.api.SubscribeEvent;
import net.minecraftforge.fml.common.Mod;

@Mod.EventBusSubscriber(modid = LinearXp.MODID)
public class ExpDisplayHandler {

    private static final long CHECK_INTERVAL = 10; // 每10tick检查一次

    @SubscribeEvent
    public static void onPlayerTick(TickEvent.PlayerTickEvent event) {
        if (event.phase != TickEvent.Phase.END) return;

        Player player = event.player;
        if (player.level().isClientSide()) return;

        // IridescentCraft patch: per-player cadence. Upstream used ONE static counter
        // bumped on every player's tick, so with N players online only the player whose
        // turn landed on a multiple of 10 was ever checked (with 2 online: always the same one).
        if (player.tickCount % CHECK_INTERVAL != 0) return;

        // 获取玩家的精确经验值
        long accuratedExp = ExpUtils.getAccuratedExpValue(player);
        int currentLevel = player.experienceLevel;

        // 检查是否可以升级
        checkLevelUp(player, accuratedExp, currentLevel);

        // 更新玩家的经验条显示
        // IridescentCraft patch: read again, a level-up above has moved both
        updateExperienceBar(player, ExpUtils.getAccuratedExpValue(player), player.experienceLevel);
    }

    public static void updatePlayerExpBar(Player player){
        long accuratedExp = ExpUtils.getAccuratedExpValue(player);
        int currentLevel = player.experienceLevel;

        // 检查是否可以升级
        checkLevelUp(player, accuratedExp, currentLevel);

        // 更新玩家的经验条显示
        // IridescentCraft patch: read again, a level-up above has moved both
        updateExperienceBar(player, ExpUtils.getAccuratedExpValue(player), player.experienceLevel);
    }

    private static void checkLevelUp(Player player, long accuratedExp, int currentLevel) {
        // 计算当前等级升级所需的精确经验值（原版值乘以1000）
        long requiredExpAccurated = ExperienceCalculator.calculateAccuratedExperience(currentLevel);

        boolean leveled = false; // IridescentCraft patch (#91): see resync note below
        // IridescentCraft patch: bounded. A need of 0 (level 21,864 and up, before XpMath) made
        // this loop endless on the server thread. What is left over converts on the next pass.
        for (int i = 0; i < XpMath.MAX_LEVELS_PER_PASS
                && requiredExpAccurated > 0
                && accuratedExp >= requiredExpAccurated
                && player.experienceLevel < Integer.MAX_VALUE; i++) {
            // 升级
            accuratedExp -= requiredExpAccurated;
            // IridescentCraft patch (#77): upstream shipped this level-up increment commented out,
            // which froze leveling (XP was intercepted + zeroed but experienceLevel never rose).
            // Increment unconditionally so consumed accurated-exp converts into real vanilla levels.
            player.experienceLevel++;

            // 计算下一等级所需的经验值
            requiredExpAccurated = ExperienceCalculator.calculateAccuratedExperience(player.experienceLevel);
            leveled = true;
        }
        if (leveled) {
            // 更新存储的精确经验值
            long finalAccuratedExp = accuratedExp;
            ExpUtils.getAccuratedExp(player).ifPresent(data -> {
                data.setAccuratedExp(finalAccuratedExp);
            });
            // IridescentCraft patch (#91): level-ups reached via the 10-tick path
            // (capability credited outside an XpChange, e.g. backport credits) also
            // need the client resync; nudge totalExperience to trip the dirty-check.
            player.totalExperience += 1;
        }
    }
    private static void updateExperienceBar(Player player, long accuratedExp, int currentLevel) {
        if (currentLevel < 0) return;

        // 使用新的精确经验进度计算方法
        float progress = ExperienceCalculator.getExpProgress(accuratedExp, currentLevel);

        // 更新玩家的经验进度
        player.experienceProgress = progress;
        /*LinearXp.LOGGER.debug("Player Progress Updated:{}",progress);*/
    }
}
