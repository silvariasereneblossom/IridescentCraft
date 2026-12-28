package celia.adwadg.linearxp.Utils;

import celia.adwadg.linearxp.ExperienceManager;

public class ExperienceCalculator {

    /**
     * 计算从指定等级升到下一级所需的经验值
     * @param level 当前等级
     * @return 升级到下一级所需的经验值
     */
    public static int calculateExperience(int level) {
        // IridescentCraft patch: computed directly, never 0 (see XpMath.need)
        return XpMath.need(level);
    }

    public static double calculateFormula(String formula, int base, int level) {
        // 替换变量
        String expression = formula
                .replace("base", String.valueOf(base))
                .replace("level", String.valueOf(level));

        // 简单的递归下降解析器
        return evaluateExpression(expression);
    }

    private static double evaluateExpression(String expr) {
        expr = expr.replaceAll("\\s+", ""); // 移除空格

        // 处理括号
        int bracketStart = expr.lastIndexOf('(');
        if (bracketStart != -1) {
            int bracketEnd = expr.indexOf(')', bracketStart);
            if (bracketEnd == -1) throw new RuntimeException("括号不匹配");

            double innerResult = evaluateExpression(expr.substring(bracketStart + 1, bracketEnd));
            String newExpr = expr.substring(0, bracketStart) + innerResult + expr.substring(bracketEnd + 1);
            return evaluateExpression(newExpr);
        }

        // 处理乘法和除法
        for (int i = expr.length() - 1; i >= 0; i--) {
            char c = expr.charAt(i);
            if (c == '*' || c == '/') {
                double left = evaluateExpression(expr.substring(0, i));
                double right = evaluateExpression(expr.substring(i + 1));
                return c == '*' ? left * right : left / right;
            }
        }

        // 处理加法和减法
        for (int i = expr.length() - 1; i >= 0; i--) {
            char c = expr.charAt(i);
            if (c == '+' || c == '-') {
                // 避免将负号误判为运算符
                if (i > 0 && ("+-*/".indexOf(expr.charAt(i - 1)) == -1)) {
                    double left = evaluateExpression(expr.substring(0, i));
                    double right = evaluateExpression(expr.substring(i + 1));
                    return c == '+' ? left + right : left - right;
                }
            }
        }

        // 如果是数字
        try {
            return Double.parseDouble(expr);
        } catch (NumberFormatException e) {
            throw new RuntimeException("无效的表达式: " + expr);
        }
    }

    /**
     * 计算经验倍率调整（返回浮点数结果）
     * @param original 原始经验值
     * @param level 当前等级
     * @return 调整后的经验值（浮点数）
     */
    public static double MultiplyXpDouble(int original, int level) {
        return original * ratio(level);
    }

    /**
     * Vanilla points one raw point is worth at a level: vanilla's need over the configured cost.
     *
     * IridescentCraft patch: settings are read live from the config spec (see ExperienceManager)
     * so linear-xp.toml edits apply without a restart. No debug lines here (upstream wrote three
     * per call): a grant now asks for the ratio once per level it pays for.
     */
    private static double ratio(int level) {
        double levelNeed = calculateExperience(level);
        double cost = switch (ExperienceManager.xpMode()) {
            case STATIC -> ExperienceManager.staticXp();
            // 线性升级难度：基础 + 等级 × 加成
            case LINEAR -> ExperienceManager.linearBase() + (double) ExperienceManager.linearAddition() * level;
            case FORMULA -> calculateFormula(ExperienceManager.formula(), ExperienceManager.formulaBase(), level);
        };
        return (cost == 0) ? 1.0 : levelNeed / cost; // 避免除零
    }
    /**
     * IridescentCraft patch: what a grant adds in accurate XP, converted level by level
     * (see XpMath.credit). MultiplyXpDouble stays the rate of ONE level.
     * @param original raw points of the grant
     * @param level the player's level
     * @param held accurate XP the player holds in that level
     */
    public static long creditAccurated(int original, int level, long held) {
        return XpMath.credit(original, level, held, at -> MultiplyXpDouble(1, at));
    }
    /**
     * 计算经验倍率调整并转为精确经验值（乘以1000）
     * @param original 原始经验值
     * @param level 当前等级
     * @return 精确经验值（乘以1000后的整数）
     */
    public static long MultiplyXpToAccurated(int original, int level) {
        double result = MultiplyXpDouble(original, level);
        // 将浮点数结果乘以1000转为long类型
        return (long) (result * 1000.0);
    }
    /**
     * 计算经验倍率调整（返回整数，向下取整，兼容旧代码）
     * @param original 原始经验值
     * @param level 当前等级
     * @return 调整后的经验值（向下取整）
     */
    public static int MultiplyXp(int original, int level) {
        double result = MultiplyXpDouble(original, level);
        return (int) Math.floor(result);
    }
    /**
     * 计算升级所需的精确经验值（乘以1000）
     * @param level 当前等级
     * @return 升级所需的精确经验值
     */
    public static long calculateAccuratedExperience(int level) {
        int original = calculateExperience(level);
        return (long) original * 1000L;
    }
    /**
     * 检查玩家是否可以升级
     * @param playerAccuratedExp 玩家的精确经验值
     * @param currentLevel 当前等级
     * @return 是否可以升级
     */
    public static boolean canLevelUp(long playerAccuratedExp, int currentLevel) {
        long requiredExp = calculateAccuratedExperience(currentLevel);
        return playerAccuratedExp >= requiredExp;
    }
    /**
     * 计算升级后剩余的经验值
     * @param playerAccuratedExp 玩家的精确经验值
     * @param currentLevel 当前等级
     * @return 升级后剩余的精确经验值
     */
    public static long getRemainingExpAfterLevelUp(long playerAccuratedExp, int currentLevel) {
        long requiredExp = calculateAccuratedExperience(currentLevel);
        return playerAccuratedExp - requiredExp;
    }
    /**
     * 计算当前等级的经验进度（0.0 - 1.0）
     * @param playerAccuratedExp 玩家的精确经验值
     * @param currentLevel 当前等级
     * @return 经验进度
     */
    public static float getExpProgress(long playerAccuratedExp, int currentLevel) {
        long requiredExp = calculateAccuratedExperience(currentLevel);
        if (requiredExp <= 0) return 1.0f;

        return Math.min(1.0f, (float) playerAccuratedExp / requiredExp);
    }
}
