import celia.adwadg.linearxp.Utils.XpMath;

/**
 * The level arithmetic, checked without a game. From linear-experience-mod/:
 *   javac -d build/xptest src/main/java/celia/adwadg/linearxp/Utils/XpMath.java tools/test/XpMathTest.java
 *   java -cp build/xptest XpMathTest
 */
public class XpMathTest {
    static int failed = 0;

    static void check(String what, boolean ok) {
        if (!ok) failed++;
        System.out.println((ok ? "ok   " : "FAIL ") + what);
    }

    /** vanilla's Player.getXpNeededForNextLevel */
    static int vanilla(int l) {
        return l >= 30 ? 112 + (l - 30) * 9 : (l >= 15 ? 37 + (l - 15) * 5 : 7 + l * 2);
    }

    /** levels held after a grant, as the mod's own level-up pass converts it */
    static double levels(int raw, int level, long held, int perLevel) {
        long acc = held + XpMath.credit(raw, level, held, at -> (double) XpMath.need(at) / perLevel);
        int at = level;
        while (acc >= XpMath.need(at) * 1000L) {
            acc -= XpMath.need(at) * 1000L;
            at++;
        }
        return at + (double) acc / (XpMath.need(at) * 1000L);
    }

    static boolean near(double a, double b) {
        return Math.abs(a - b) < 0.001;
    }

    public static void main(String[] args) {
        boolean same = true;
        for (int l = 0; l <= 21000; l++) same &= XpMath.need(l) == vanilla(l);
        check("need() is vanilla's for levels 0 to 21000", same);
        check("need(21862..21865) keeps rising", XpMath.need(21862) == 196600 && XpMath.need(21863) == 196609
                && XpMath.need(21864) == 196618 && XpMath.need(21865) == 196627);
        check("need() is positive for -1, 2,000,000,000 and the largest int",
                XpMath.need(-1) > 0 && XpMath.need(2_000_000_000) > 0 && XpMath.need(Integer.MAX_VALUE) > 0);
        check("617 points at level 0 = 8.227 levels", near(levels(617, 0, 0, 75), 617 / 75.0));
        check("2477 points at level 0 = 33.027 levels", near(levels(2477, 0, 0, 75), 2477 / 75.0));
        check("2477 points at level 1000 = 1033.027 levels", near(levels(2477, 1000, 0, 75), 1000 + 2477 / 75.0));
        check("75 points = exactly one level", levels(75, 0, 0, 75) == 1.0 && levels(75, 29, 0, 75) == 30.0);
        check("half a level held + 75 points = 1.5 levels", near(levels(75, 40, XpMath.need(40) * 500L, 75), 41.5));
        double split = 0;
        long held = 0;
        int at = 0;
        for (int i = 0; i < 100; i++) {
            held += XpMath.credit(10, at, held, l -> XpMath.need(l) / 75.0);
            while (held >= XpMath.need(at) * 1000L) { held -= XpMath.need(at) * 1000L; at++; }
        }
        split = at + (double) held / (XpMath.need(at) * 1000L);
        check("100 orbs of 10 give what one of 1000 gives (" + split + ")", Math.abs(split - levels(1000, 0, 0, 75)) < 0.01);
        check("a rate of 0 credits nothing and ends", XpMath.credit(1000, 5, 0, l -> 0) == 0);
        long t = System.nanoTime();
        long all = XpMath.credit(Integer.MAX_VALUE, 21863, 0, l -> XpMath.need(l) / 75.0);
        long ms = (System.nanoTime() - t) / 1_000_000;
        check("the largest grant ends (" + ms + " ms) and is positive", all > 0 && ms < 2000);
        System.out.println(failed == 0 ? "PASS" : failed + " FAILED");
        System.exit(failed == 0 ? 0 : 1);
    }
}
