package droidbar;

import android.content.ClipData;
import android.os.IBinder;
import java.lang.reflect.Method;
import android.content.Context;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.drawable.Drawable;
import android.os.Looper;
import android.util.Base64;
import java.io.ByteArrayOutputStream;
import java.io.PrintStream;

/**
 * Prints the launcher icons of installed apps, for droidbar's "Open App" menu and All Apps window.
 *
 * Run on the Device as the shell user:
 *   CLASSPATH=/data/local/tmp/droidbar-icons.dex app_process / droidbar.AppIcons <size> <package>...
 *
 * One line per package on stdout: "droidbar-icon\t<package>\t<base64 PNG>", with nothing after the
 * second tab when the icon could not be read. Other lines are the system's own noise. Nothing is installed on the Device and nothing is kept running.
 */
public final class AppIcons {
    public static void main(String[] args) throws Exception {
        if ("clipboard".equals(args[0])) {
            ByteArrayOutputStream bytes = new ByteArrayOutputStream();
            byte[] buffer = new byte[8192];
            int count;
            while ((count = System.in.read(buffer)) != -1) bytes.write(buffer, 0, count);
            try {
                setClipboard(ClipData.newPlainText("", bytes.toString("UTF-8")));
            } catch (Throwable unavailable) {
                System.exit(1);
            }
            System.exit(0);
            return;
        }
        int size = Integer.parseInt(args[0]);
        PackageManager packages = context().getPackageManager();
        PrintStream out = new PrintStream(System.out, false, "UTF-8");
        for (int i = 1; i < args.length; i++) {
            String encoded = "";
            try {
                encoded = Base64.encodeToString(png(icon(packages, args[i]), size), Base64.NO_WRAP);
            } catch (Throwable ignored) {
                // An app that is gone, or whose icon cannot be drawn: an empty line.
            }
            out.print("\ndroidbar-icon\t" + args[i] + "\t" + encoded + "\n");
        }
        out.flush();
        System.exit(0);
    }

    /**
     * The app's icon as the Device shows it. Some systems (MIUI) restyle icons through a settings
     * lookup the shell user is refused; the app's own icon resource is the fallback.
     */
    private static Drawable icon(PackageManager packages, String name) throws Exception {
        try {
            return packages.getApplicationIcon(name);
        } catch (PackageManager.NameNotFoundException gone) {
            throw gone;
        } catch (Throwable refused) {
            ApplicationInfo info = packages.getApplicationInfo(name, 0);
            if (info.icon == 0) return packages.getDefaultActivityIcon();
            Drawable icon = packages.getResourcesForApplication(info).getDrawableForDensity(info.icon, 480, null);
            return icon != null ? icon : packages.getDefaultActivityIcon();
        }
    }

    private static byte[] png(Drawable icon, int size) {
        Bitmap bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888);
        icon.setBounds(0, 0, size, size);
        icon.draw(new Canvas(bitmap));
        ByteArrayOutputStream png = new ByteArrayOutputStream();
        bitmap.compress(Bitmap.CompressFormat.PNG, 100, png);
        bitmap.recycle();
        return png.toByteArray();
    }

    // Some ROMs attribute ClipboardManager calls to "android" even with a shell Context.
    // Use the binder API with the shell package, current user and default display device.
    private static void setClipboard(ClipData clip) throws Exception {
        Object binder = Class.forName("android.os.ServiceManager")
                .getMethod("getService", String.class).invoke(null, "clipboard");
        Object service = Class.forName("android.content.IClipboard$Stub")
                .getMethod("asInterface", IBinder.class).invoke(null, binder);
        for (Method method : Class.forName("android.content.IClipboard").getMethods()) {
            if (!method.getName().equals("setPrimaryClip")) continue;
            Class<?>[] types = method.getParameterTypes();
            Object[] args = new Object[types.length];
            args[0] = clip;
            args[1] = "com.android.shell";
            int index = 2;
            if (index < types.length && types[index] == String.class) index++; // attribution tag
            if (index < types.length) {
                args[index++] = Class.forName("android.app.ActivityManager").getMethod("getCurrentUser").invoke(null);
            }
            if (index < types.length) args[index++] = 0; // default device
            if (index != types.length) continue;
            method.invoke(service, args);
            return;
        }
        throw new NoSuchMethodException();
    }

    /** A system Context, the way a shell-run tool gets one: there is no app to take it from. */
    private static Context context() throws Exception {
        Looper.prepareMainLooper();
        Class<?> activityThread = Class.forName("android.app.ActivityThread");
        Object thread = activityThread.getMethod("systemMain").invoke(null);
        Context system = (Context) activityThread.getMethod("getSystemContext").invoke(thread);
        try {
            // The system Context calls itself "android", which some lookups refuse from the shell
            // user. The shell's own package matches who is asking.
            return system.createPackageContext("com.android.shell", 0);
        } catch (Throwable unavailable) {
            return system;
        }
    }
}
