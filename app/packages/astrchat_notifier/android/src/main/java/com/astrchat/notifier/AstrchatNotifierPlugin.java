package com.astrchat.notifier;

import android.Manifest;
import android.app.Activity;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.hardware.Sensor;
import android.hardware.SensorEvent;
import android.hardware.SensorEventListener;
import android.hardware.SensorManager;
import android.media.AudioAttributes;
import android.media.AudioManager;
import android.net.Uri;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.PowerManager;
import android.os.VibrationAttributes;
import android.os.VibrationEffect;
import android.os.Vibrator;
import android.os.VibratorManager;
import android.provider.Settings;

import java.util.HashMap;
import java.util.Map;

import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.embedding.engine.plugins.activity.ActivityAware;
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.PluginRegistry;

public class AstrchatNotifierPlugin implements
        FlutterPlugin,
        MethodChannel.MethodCallHandler,
        ActivityAware,
        PluginRegistry.RequestPermissionsResultListener {

    private static final String CHANNEL_NAME = "com.astrchat/notifier";
    private static final String PREFS_NAME = "astrchat_notifier_prefs";
    private static final String KEY_ANDROID_KEEP_ALIVE = "android_keep_alive_enabled";
    private static final long[] VIBRATION_PATTERN = new long[]{0L, 220L, 120L, 260L};
    private static final int[] VIBRATION_AMPLITUDES = new int[]{0, 220, 0, 255};
    private static final int REQ_CODE_NOTIFICATIONS = 42091;
    private static final int REQ_CODE_ACTIVITY = 42092;

    private MethodChannel channel;
    private Context appContext;
    private Activity activity;
    private ActivityPluginBinding activityBinding;
    private MethodChannel.Result pendingPermissionResult;
    private MethodChannel.Result pendingActivityResult;

    @Override
    public void onAttachedToEngine(FlutterPluginBinding binding) {
        appContext = binding.getApplicationContext();
        channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
        channel.setMethodCallHandler(this);
    }

    @Override
    public void onDetachedFromEngine(FlutterPluginBinding binding) {
        if (channel != null) {
            channel.setMethodCallHandler(null);
            channel = null;
        }
        appContext = null;
    }

    @Override
    public void onAttachedToActivity(ActivityPluginBinding binding) {
        activity = binding.getActivity();
        activityBinding = binding;
        binding.addRequestPermissionsResultListener(this);
        if (appContext != null && isKeepAlivePrefEnabled() && !AstrchatKeepAliveService.isRunning()) {
            AstrchatKeepAliveService.start(appContext);
        }
    }

    @Override
    public void onDetachedFromActivityForConfigChanges() {
        detachActivity();
    }

    @Override
    public void onReattachedToActivityForConfigChanges(ActivityPluginBinding binding) {
        onAttachedToActivity(binding);
    }

    @Override
    public void onDetachedFromActivity() {
        detachActivity();
    }

    private void detachActivity() {
        if (activityBinding != null) {
            activityBinding.removeRequestPermissionsResultListener(this);
            activityBinding = null;
        }
        activity = null;
    }

    private boolean hasNotificationPermission() {
        if (appContext == null) {
            return false;
        }
        NotificationManager nm = (NotificationManager) appContext.getSystemService(Context.NOTIFICATION_SERVICE);
        if (nm != null && !nm.areNotificationsEnabled()) {
            return false;
        }
        if (Build.VERSION.SDK_INT >= 33) {
            return appContext.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)
                    == PackageManager.PERMISSION_GRANTED;
        }
        return true;
    }

    @Override
    public void onMethodCall(MethodCall call, MethodChannel.Result result) {
        if ("isPermissionGranted".equals(call.method)) {
            result.success(hasNotificationPermission());
            return;
        }

        if ("requestPermission".equals(call.method)) {
            if (Build.VERSION.SDK_INT < 33) {
                result.success(hasNotificationPermission());
                return;
            }
            if (hasNotificationPermission()) {
                result.success(true);
                return;
            }
            if (activity == null) {
                result.success(false);
                return;
            }
            if (pendingPermissionResult != null) {
                pendingPermissionResult.success(false);
            }
            pendingPermissionResult = result;
            activity.requestPermissions(
                    new String[]{Manifest.permission.POST_NOTIFICATIONS},
                    REQ_CODE_NOTIFICATIONS
            );
            return;
        }

        if ("showNotification".equals(call.method)) {
            if (appContext == null) {
                result.success(false);
                return;
            }
            int id = 1001;
            Object rawId = call.argument("id");
            if (rawId instanceof Number) {
                id = ((Number) rawId).intValue();
            }
            String title = call.argument("title");
            String body = call.argument("body");
            String channelId = call.argument("channelId");
            String channelName = call.argument("channelName");
            String sound = call.argument("sound");
            if (title == null || title.isEmpty()) {
                title = "AstrChat";
            }
            if (body == null) {
                body = "";
            }
            if (channelId == null || channelId.isEmpty()) {
                channelId = "astrchat_messages";
            }
            if (channelName == null || channelName.isEmpty()) {
                channelName = "消息通知";
            }
            boolean ok = dispatchNotification(id, title, body, channelId, channelName, sound);
            result.success(ok);
            return;
        }

        if ("beginBackgroundKeepAlive".equals(call.method)) {
            boolean keepAliveEnabled = isKeepAlivePrefEnabled();
            boolean started = keepAliveEnabled && AstrchatKeepAliveService.start(appContext);
            result.success(started);
            return;
        }

        if ("endBackgroundKeepAlive".equals(call.method)) {
            result.success(null);
            return;
        }

        if ("setPersistentBackgroundKeepAlive".equals(call.method)) {
            result.success(true);
            return;
        }

        if ("isPersistentBackgroundKeepAliveActive".equals(call.method)) {
            result.success(false);
            return;
        }

        if ("setAndroidBackgroundKeepAlive".equals(call.method)) {
            Boolean rawEnabled = call.argument("enabled");
            boolean enabled = rawEnabled != null && rawEnabled;
            saveKeepAlivePref(enabled);
            if (enabled) {
                boolean started = AstrchatKeepAliveService.start(appContext);
                result.success(started);
            } else {
                AstrchatKeepAliveService.stop(appContext);
                result.success(true);
            }
            return;
        }

        if ("isAndroidBackgroundKeepAliveActive".equals(call.method)) {
            result.success(AstrchatKeepAliveService.isRunning());
            return;
        }

        if ("isAndroidBatteryOptimizationIgnored".equals(call.method)) {
            result.success(isBatteryOptimizationIgnored());
            return;
        }

        if ("requestIgnoreAndroidBatteryOptimization".equals(call.method)) {
            result.success(openIgnoreBatteryOptimizationSettings());
            return;
        }

        if ("getAndroidNotificationDiagnostics".equals(call.method)) {
            String sound = call.argument("sound");
            result.success(buildNotificationDiagnostics(sound));
            return;
        }

        if ("openAndroidNotificationSettings".equals(call.method)) {
            String channelId = call.argument("channelId");
            String sound = call.argument("sound");
            result.success(openChannelOrAppNotificationSettings(channelId, sound));
            return;
        }

        if ("openAndroidAutoStartSettings".equals(call.method)) {
            result.success(openAutoStartSettings());
            return;
        }

        if ("openAndroidBatterySettings".equals(call.method)) {
            result.success(openPowerKeeperOrBatterySettings());
            return;
        }

        if ("getAndroidHealthEnv".equals(call.method)) {
            result.success(buildAndroidHealthEnv());
            return;
        }

        if ("openAndroidApp".equals(call.method)) {
            String pkg = call.argument("packageName");
            result.success(openExternalPackage(pkg));
            return;
        }

        if ("readAndroidStepCounter".equals(call.method)) {
            handleReadStepCounter(result);
            return;
        }

        if ("cancelAll".equals(call.method)) {
            if (appContext != null) {
                NotificationManager nm = (NotificationManager) appContext.getSystemService(Context.NOTIFICATION_SERVICE);
                if (nm != null) {
                    nm.cancelAll();
                }
            }
            result.success(null);
            return;
        }

        result.notImplemented();
    }

    private String resolveNotificationChannelId(String channelId, String sound) {
        String base = (channelId == null || channelId.isEmpty()) ? "astrchat_messages" : channelId;
        if (sound != null && !sound.isEmpty() && !"default".equalsIgnoreCase(sound)) {
            String rawName = sound.replaceAll("\\.[^.]+$", "").toLowerCase();
            int resId = appContext != null
                    ? appContext.getResources().getIdentifier(rawName, "raw", appContext.getPackageName())
                    : 0;
            if (resId == 0 && "calypso".equals(rawName)) {
                resId = R.raw.calypso;
            }
            if (resId != 0) {
                base = base + "_" + rawName;
            }
        }
        // Use a _v3 channel id so upgraded installs recreate channels with high importance,
        // vibration waveform, and public lock-screen visibility.
        return base + "_v3";
    }

    private Uri resolveCustomSoundUri(String sound) {
        if (appContext == null || sound == null || sound.isEmpty() || "default".equalsIgnoreCase(sound)) {
            return null;
        }
        String rawName = sound.replaceAll("\\.[^.]+$", "").toLowerCase();
        int resId = appContext.getResources().getIdentifier(rawName, "raw", appContext.getPackageName());
        if (resId == 0 && "calypso".equals(rawName)) {
            resId = R.raw.calypso;
        }
        return resId != 0
                ? Uri.parse("android.resource://" + appContext.getPackageName() + "/" + resId)
                : null;
    }

    private boolean dispatchNotification(
            int id,
            String title,
            String body,
            String channelId,
            String channelName,
            String sound
    ) {
        try {
            NotificationManager nm = (NotificationManager) appContext.getSystemService(Context.NOTIFICATION_SERVICE);
            if (nm == null) {
                return false;
            }
            if (Build.VERSION.SDK_INT >= 33
                    && appContext.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)
                    != PackageManager.PERMISSION_GRANTED) {
                return false;
            }

            Uri customSoundUri = resolveCustomSoundUri(sound);
            String resolvedChannelId = resolveNotificationChannelId(channelId, sound);

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                NotificationChannel ch = new NotificationChannel(
                        resolvedChannelId,
                        channelName,
                        NotificationManager.IMPORTANCE_HIGH
                );
                ch.setDescription("即时消息推送与锁屏提醒");
                ch.enableVibration(true);
                ch.setVibrationPattern(VIBRATION_PATTERN);
                ch.enableLights(true);
                ch.setShowBadge(true);
                ch.setLockscreenVisibility(Notification.VISIBILITY_PUBLIC);
                if (customSoundUri != null) {
                    AudioAttributes attrs = new AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                            .build();
                    ch.setSound(customSoundUri, attrs);
                }
                nm.createNotificationChannel(ch);
            }

            Intent launchIntent = appContext.getPackageManager()
                    .getLaunchIntentForPackage(appContext.getPackageName());
            PendingIntent contentIntent = null;
            if (launchIntent != null) {
                launchIntent.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_CLEAR_TOP);
                int flags = PendingIntent.FLAG_UPDATE_CURRENT;
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    flags |= PendingIntent.FLAG_IMMUTABLE;
                }
                contentIntent = PendingIntent.getActivity(appContext, id, launchIntent, flags);
            }

            int smallIcon = appContext.getApplicationInfo().icon;
            if (smallIcon == 0) {
                smallIcon = android.R.drawable.ic_dialog_info;
            }

            Notification.Builder builder;
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                builder = new Notification.Builder(appContext, resolvedChannelId);
            } else {
                builder = new Notification.Builder(appContext)
                        .setPriority(Notification.PRIORITY_HIGH)
                        .setVibrate(VIBRATION_PATTERN);
                if (customSoundUri != null) {
                    builder.setSound(customSoundUri)
                            .setDefaults(Notification.DEFAULT_VIBRATE | Notification.DEFAULT_LIGHTS);
                } else {
                    builder.setDefaults(Notification.DEFAULT_ALL);
                }
            }

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
                builder.setCategory(Notification.CATEGORY_MESSAGE)
                        .setVisibility(Notification.VISIBILITY_PUBLIC);
            }

            builder.setSmallIcon(smallIcon)
                    .setContentTitle(title)
                    .setContentText(body)
                    .setStyle(new Notification.BigTextStyle().bigText(body))
                    .setOnlyAlertOnce(false)
                    .setShowWhen(true)
                    .setAutoCancel(true)
                    .setWhen(System.currentTimeMillis());

            if (contentIntent != null) {
                builder.setContentIntent(contentIntent);
            }

            wakeScreenBriefly();
            nm.notify(id, builder.build());
            vibrateForNotification(nm);
            return true;
        } catch (Exception ignored) {
            return false;
        }
    }

    private boolean isKeepAlivePrefEnabled() {
        if (appContext == null) {
            return true;
        }
        SharedPreferences prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE);
        return prefs.getBoolean(KEY_ANDROID_KEEP_ALIVE, true);
    }

    private void saveKeepAlivePref(boolean enabled) {
        if (appContext == null) {
            return;
        }
        SharedPreferences prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE);
        prefs.edit().putBoolean(KEY_ANDROID_KEEP_ALIVE, enabled).apply();
    }

    private boolean isBatteryOptimizationIgnored() {
        if (appContext == null || Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            return true;
        }
        try {
            PowerManager pm = (PowerManager) appContext.getSystemService(Context.POWER_SERVICE);
            return pm != null && pm.isIgnoringBatteryOptimizations(appContext.getPackageName());
        } catch (Exception ignored) {
            return false;
        }
    }

    private boolean openIgnoreBatteryOptimizationSettings() {
        if (appContext == null || Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            return false;
        }
        try {
            Intent intent = new Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS);
            intent.setData(Uri.parse("package:" + appContext.getPackageName()));
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            appContext.startActivity(intent);
            return true;
        } catch (Exception ignored) {
            try {
                Intent fallback = new Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS);
                fallback.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                appContext.startActivity(fallback);
                return true;
            } catch (Exception ignored2) {
                return false;
            }
        }
    }

    @SuppressWarnings("deprecation")
    private void vibrateForNotification(NotificationManager nm) {
        if (appContext == null) {
            return;
        }
        try {
            AudioManager am = (AudioManager) appContext.getSystemService(Context.AUDIO_SERVICE);
            if (am != null && am.getRingerMode() == AudioManager.RINGER_MODE_SILENT) {
                return;
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && nm != null) {
                if (nm.getCurrentInterruptionFilter() == NotificationManager.INTERRUPTION_FILTER_NONE) {
                    return;
                }
            }
            Vibrator vibrator = null;
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                VibratorManager vm = (VibratorManager) appContext.getSystemService(Context.VIBRATOR_MANAGER_SERVICE);
                if (vm != null) {
                    vibrator = vm.getDefaultVibrator();
                }
            }
            if (vibrator == null) {
                vibrator = (Vibrator) appContext.getSystemService(Context.VIBRATOR_SERVICE);
            }
            if (vibrator == null || !vibrator.hasVibrator()) {
                return;
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                VibrationEffect effect = vibrator.hasAmplitudeControl()
                        ? VibrationEffect.createWaveform(VIBRATION_PATTERN, VIBRATION_AMPLITUDES, -1)
                        : VibrationEffect.createWaveform(VIBRATION_PATTERN, -1);
                if (Build.VERSION.SDK_INT >= 33) {
                    VibrationAttributes attrs = new VibrationAttributes.Builder()
                            .setUsage(VibrationAttributes.USAGE_NOTIFICATION)
                            .build();
                    vibrator.vibrate(effect, attrs);
                } else {
                    AudioAttributes attrs = new AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                            .build();
                    vibrator.vibrate(effect, attrs);
                }
            } else {
                vibrator.vibrate(VIBRATION_PATTERN, -1);
            }
        } catch (Exception ignored) {
        }
    }

    private boolean isXiaomiDevice() {
        String m = Build.MANUFACTURER != null ? Build.MANUFACTURER.toLowerCase() : "";
        String b = Build.BRAND != null ? Build.BRAND.toLowerCase() : "";
        return m.contains("xiaomi") || m.contains("redmi") || b.contains("xiaomi") || b.contains("redmi") || b.contains("poco");
    }

    private String readSystemProp(String key) {
        try {
            Class<?> sp = Class.forName("android.os.SystemProperties");
            Object val = sp.getMethod("get", String.class, String.class).invoke(null, key, "");
            return val != null ? val.toString().trim() : "";
        } catch (Exception ignored) {
            return "";
        }
    }

    private Map<String, Object> buildNotificationDiagnostics(String sound) {
        Map<String, Object> map = new HashMap<>();
        boolean isXiaomi = isXiaomiDevice();
        String hyperOs = readSystemProp("ro.mi.os.version.incremental");
        String miuiVer = readSystemProp("ro.miui.ui.version.name");
        String romInfo = !hyperOs.isEmpty()
                ? "HyperOS " + hyperOs
                : (!miuiVer.isEmpty() ? miuiVer : Build.DISPLAY);

        map.put("isXiaomi", isXiaomi);
        map.put("manufacturer", Build.MANUFACTURER != null ? Build.MANUFACTURER : "");
        map.put("brand", Build.BRAND != null ? Build.BRAND : "");
        map.put("model", Build.MODEL != null ? Build.MODEL : "");
        map.put("romInfo", romInfo != null ? romInfo : "");
        map.put("notificationsEnabled", hasNotificationPermission());
        map.put("keepAliveRunning", AstrchatKeepAliveService.isRunning());
        map.put("batteryOptimizationIgnored", isBatteryOptimizationIgnored());

        int importance = -1;
        boolean vibEnabled = false;
        int lockVis = -999;
        if (appContext != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            NotificationManager nm = (NotificationManager) appContext.getSystemService(Context.NOTIFICATION_SERVICE);
            if (nm != null) {
                String resolvedId = resolveNotificationChannelId("astrchat_messages", sound);
                NotificationChannel ch = nm.getNotificationChannel(resolvedId);
                if (ch != null) {
                    importance = ch.getImportance();
                    vibEnabled = ch.shouldVibrate();
                    lockVis = ch.getLockscreenVisibility();
                }
            }
        }
        map.put("channelImportance", importance);
        map.put("channelVibrationEnabled", vibEnabled);
        map.put("channelLockscreenVisibility", lockVis);
        return map;
    }

    private boolean openChannelOrAppNotificationSettings(String channelId, String sound) {
        if (appContext == null) {
            return false;
        }
        String resolvedId = resolveNotificationChannelId(channelId, sound);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            try {
                NotificationManager nm = (NotificationManager) appContext.getSystemService(Context.NOTIFICATION_SERVICE);
                if (nm != null && nm.getNotificationChannel(resolvedId) == null) {
                    NotificationChannel ch = new NotificationChannel(
                            resolvedId,
                            "聊天消息通知",
                            NotificationManager.IMPORTANCE_HIGH
                    );
                    ch.enableVibration(true);
                    ch.setVibrationPattern(VIBRATION_PATTERN);
                    ch.enableLights(true);
                    ch.setShowBadge(true);
                    ch.setLockscreenVisibility(Notification.VISIBILITY_PUBLIC);
                    Uri soundUri = resolveCustomSoundUri(sound);
                    if (soundUri != null) {
                        AudioAttributes attrs = new AudioAttributes.Builder()
                                .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                                .build();
                        ch.setSound(soundUri, attrs);
                    }
                    nm.createNotificationChannel(ch);
                }
                Intent intent = new Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS);
                intent.putExtra(Settings.EXTRA_APP_PACKAGE, appContext.getPackageName());
                intent.putExtra(Settings.EXTRA_CHANNEL_ID, resolvedId);
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                appContext.startActivity(intent);
                return true;
            } catch (Exception ignored) {
            }
            try {
                Intent appNotif = new Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS);
                appNotif.putExtra(Settings.EXTRA_APP_PACKAGE, appContext.getPackageName());
                appNotif.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                appContext.startActivity(appNotif);
                return true;
            } catch (Exception ignored) {
            }
        }
        return openAppDetailsSettings();
    }

    private boolean openAutoStartSettings() {
        if (appContext == null) {
            return false;
        }
        if (isXiaomiDevice()) {
            try {
                Intent intent = new Intent();
                intent.setComponent(new ComponentName(
                        "com.miui.securitycenter",
                        "com.miui.permcenter.autostart.AutoStartManagementActivity"
                ));
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                appContext.startActivity(intent);
                return true;
            } catch (Exception ignored) {
            }
            try {
                Intent permIntent = new Intent("miui.intent.action.APP_PERM_EDITOR");
                permIntent.putExtra("extra_pkgname", appContext.getPackageName());
                permIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                appContext.startActivity(permIntent);
                return true;
            } catch (Exception ignored) {
            }
        }
        return openAppDetailsSettings();
    }

    private boolean openPowerKeeperOrBatterySettings() {
        if (appContext == null) {
            return false;
        }
        if (isXiaomiDevice()) {
            try {
                Intent intent = new Intent();
                intent.setComponent(new ComponentName(
                        "com.miui.powerkeeper",
                        "com.miui.powerkeeper.ui.HiddenAppsConfigActivity"
                ));
                intent.putExtra("package_name", appContext.getPackageName());
                intent.putExtra("package_label", "AstrChat");
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                appContext.startActivity(intent);
                return true;
            } catch (Exception ignored) {
            }
        }
        return openIgnoreBatteryOptimizationSettings();
    }

    private boolean openAppDetailsSettings() {
        if (appContext == null) {
            return false;
        }
        try {
            Intent intent = new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS);
            intent.setData(Uri.parse("package:" + appContext.getPackageName()));
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            appContext.startActivity(intent);
            return true;
        } catch (Exception ignored) {
            return false;
        }
    }

    @SuppressWarnings("deprecation")
    private void wakeScreenBriefly() {
        if (appContext == null) {
            return;
        }
        try {
            PowerManager pm = (PowerManager) appContext.getSystemService(Context.POWER_SERVICE);
            if (pm == null || pm.isInteractive()) {
                return;
            }
            PowerManager.WakeLock wl;
            try {
                wl = pm.newWakeLock(
                        PowerManager.FULL_WAKE_LOCK
                                | PowerManager.ACQUIRE_CAUSES_WAKEUP
                                | PowerManager.ON_AFTER_RELEASE,
                        "astrchat:notify_wake"
                );
            } catch (Exception ignored) {
                wl = pm.newWakeLock(
                        PowerManager.SCREEN_DIM_WAKE_LOCK | PowerManager.ACQUIRE_CAUSES_WAKEUP,
                        "astrchat:notify_wake"
                );
            }
            if (wl != null) {
                wl.setReferenceCounted(false);
                wl.acquire(4000L);
            }
        } catch (Exception ignored) {
        }
    }

    private boolean isPackageInstalled(String pkg) {
        if (appContext == null || pkg == null || pkg.isEmpty()) {
            return false;
        }
        try {
            appContext.getPackageManager().getPackageInfo(pkg, 0);
            return true;
        } catch (Exception ignored) {
            return false;
        }
    }

    private Map<String, Object> buildAndroidHealthEnv() {
        Map<String, Object> map = new HashMap<>();
        map.put("available", true);
        map.put("sdkInt", Build.VERSION.SDK_INT);
        boolean hasStepSensor = false;
        if (appContext != null) {
            SensorManager sm = (SensorManager) appContext.getSystemService(Context.SENSOR_SERVICE);
            if (sm != null && sm.getDefaultSensor(Sensor.TYPE_STEP_COUNTER) != null) {
                hasStepSensor = true;
            }
        }
        map.put("hasStepSensor", hasStepSensor);
        map.put("miFitnessInstalled", isPackageInstalled("com.mi.health"));
        map.put("zeppLifeInstalled", isPackageInstalled("com.xiaomi.hm.health"));
        map.put("healthConnectInstalled",
                Build.VERSION.SDK_INT >= 34 || isPackageInstalled("com.google.android.apps.healthdata"));
        map.put("notifyXiaomiInstalled",
                isPackageInstalled("com.mc.xiaomi1") || isPackageInstalled("com.mc.miband1"));
        map.put("gadgetbridgeInstalled", isPackageInstalled("nodomain.freeyourgadget.gadgetbridge"));
        map.put("macrodroidInstalled", isPackageInstalled("com.arlosoft.macrodroid"));
        return map;
    }

    private boolean openExternalPackage(String pkg) {
        if (appContext == null || pkg == null || pkg.isEmpty()) {
            return false;
        }
        try {
            Intent intent = null;
            if ("health_connect".equals(pkg)) {
                if (Build.VERSION.SDK_INT >= 34) {
                    intent = new Intent("android.health.connect.action.HEALTH_HOME_SETTINGS");
                } else {
                    intent = appContext.getPackageManager()
                            .getLaunchIntentForPackage("com.google.android.apps.healthdata");
                }
            } else {
                intent = appContext.getPackageManager().getLaunchIntentForPackage(pkg);
            }
            if (intent == null) {
                return false;
            }
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            appContext.startActivity(intent);
            return true;
        } catch (Exception ignored) {
            return false;
        }
    }

    private void handleReadStepCounter(MethodChannel.Result result) {
        if (appContext == null) {
            result.success(null);
            return;
        }
        if (Build.VERSION.SDK_INT >= 29
                && appContext.checkSelfPermission(Manifest.permission.ACTIVITY_RECOGNITION)
                != PackageManager.PERMISSION_GRANTED) {
            if (activity == null) {
                result.success(null);
                return;
            }
            if (pendingActivityResult != null) {
                pendingActivityResult.success(null);
            }
            pendingActivityResult = result;
            activity.requestPermissions(
                    new String[]{Manifest.permission.ACTIVITY_RECOGNITION},
                    REQ_CODE_ACTIVITY
            );
            return;
        }
        readStepCounterNow(result);
    }

    private void readStepCounterNow(final MethodChannel.Result result) {
        if (appContext == null) {
            result.success(null);
            return;
        }
        final SensorManager sm = (SensorManager) appContext.getSystemService(Context.SENSOR_SERVICE);
        if (sm == null) {
            result.success(null);
            return;
        }
        final Sensor sensor = sm.getDefaultSensor(Sensor.TYPE_STEP_COUNTER);
        if (sensor == null) {
            result.success(null);
            return;
        }
        final Handler handler = new Handler(Looper.getMainLooper());
        final boolean[] completed = new boolean[]{false};
        final SensorEventListener[] listenerRef = new SensorEventListener[1];
        listenerRef[0] = new SensorEventListener() {
            @Override
            public void onSensorChanged(SensorEvent event) {
                if (completed[0]) return;
                completed[0] = true;
                sm.unregisterListener(this);
                int steps = event.values != null && event.values.length > 0 ? Math.round(event.values[0]) : 0;
                handler.post(() -> result.success(steps));
            }

            @Override
            public void onAccuracyChanged(Sensor sensor, int accuracy) {}
        };
        boolean registered = sm.registerListener(listenerRef[0], sensor, SensorManager.SENSOR_DELAY_NORMAL);
        if (!registered) {
            result.success(null);
            return;
        }
        handler.postDelayed(() -> {
            if (completed[0]) return;
            completed[0] = true;
            sm.unregisterListener(listenerRef[0]);
            result.success(null);
        }, 2500);
    }

    @Override
    public boolean onRequestPermissionsResult(int requestCode, String[] permissions, int[] grantResults) {
        if (requestCode == REQ_CODE_NOTIFICATIONS) {
            boolean granted = grantResults.length > 0 && grantResults[0] == PackageManager.PERMISSION_GRANTED;
            if (pendingPermissionResult != null) {
                MethodChannel.Result res = pendingPermissionResult;
                pendingPermissionResult = null;
                res.success(granted);
            }
            return true;
        }
        if (requestCode == REQ_CODE_ACTIVITY) {
            boolean granted = grantResults.length > 0 && grantResults[0] == PackageManager.PERMISSION_GRANTED;
            if (pendingActivityResult != null) {
                MethodChannel.Result res = pendingActivityResult;
                pendingActivityResult = null;
                if (granted) {
                    readStepCounterNow(res);
                } else {
                    res.success(null);
                }
            }
            return true;
        }
        return false;
    }
}
