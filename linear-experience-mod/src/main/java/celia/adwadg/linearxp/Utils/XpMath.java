package celia.adwadg.linearxp.Utils;

import java.util.function.IntToDoubleFunction;

/**
 * The arithmetic of a level, with no Minecraft class in it so that it can be tested on its own
 * (tools/test/XpMathTest.java). IridescentCraft patch, 2026-12-28.
 *
 * "Accurate" XP is the mod's unit: 1/1000 of a point on vanilla's own curve.
 */
public final class XpMath {

    /**
     * The most levels one pass converts. Far above anything played; it bounds the time a
     * single XP event or tick can take on the server thread, whatever the numbers are.
     */
    public static final int MAX_LEVELS_PER_PASS = 100_000;

    private XpMath() {
    }

    /**
     * Points vanilla asks for from {@code level} to the next one; never less than 1.
     *
     * Upstream took the difference of two running totals cast from double to int. The cast
     * saturates at 2,147,483,647, reached at level 21,864, so from there on a level cost 0 and
     * the level-up loop never ended: the server thread hung without a word. The per-level need
     * is linear in the level, so it is computed directly, in long.
     */
    public static int need(int level) {
        long l = Math.max(0, level);
        long need;
        if (l < 16) {
            need = 2 * l + 7;
        } else if (l < 31) {
            need = 5 * l - 38;
        } else {
            need = 9 * l - 158;
        }
        return (int) Math.max(1L, Math.min(Integer.MAX_VALUE, need));
    }

    /**
     * What a grant of {@code raw} points adds, in accurate XP, for a player at {@code level}
     * who already holds {@code held} accurate XP of that level.
     *
     * Upstream converted the whole grant at the rate of the starting level, while every level
     * it then paid for costs more on vanilla's curve: a 2,477-point orb at level 0 gave 12.5
     * levels where 75 points a level make 33. The grant is spent level by level here.
     *
     * @param rate accurate points one raw point is worth at a level (vanilla need / configured cost)
     */
    public static long credit(int raw, int level, long held, IntToDoubleFunction rate) {
        double left = raw;
        double credited = 0;
        long inLevel = Math.max(0L, held);
        int at = level;
        for (int i = 0; i < MAX_LEVELS_PER_PASS; i++) {
            long cost = need(at) * 1000L;
            if (inLevel < cost) {
                double perRaw = rate.applyAsDouble(at) * 1000.0;
                double room = cost - inLevel;
                if (!(perRaw > 0) || left * perRaw < room) {
                    break;
                }
                left -= room / perRaw;
                credited += room;
                inLevel = cost;
            }
            // a full level (this grant filled it, or it was waiting to be converted)
            inLevel -= cost;
            if (at == Integer.MAX_VALUE) {
                break;
            }
            at++;
        }
        credited += Math.max(0, left) * rate.applyAsDouble(at) * 1000.0;
        return Math.max(0L, Math.round(credited));
    }
}
