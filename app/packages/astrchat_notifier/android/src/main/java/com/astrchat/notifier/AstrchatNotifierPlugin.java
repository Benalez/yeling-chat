package com.astrchat.notifier;

import android.Manifest;
import android.app.Activity;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.hardware.Sensor;
import android.hardware.SensorEvent;
import android.hardware.SensorEventListener;
import android.hardware.SensorManager;
import android.media.AudioAttributes;
import android.net.Uri;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;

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
            result.success(true);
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

            Uri customSoundUri = null;
            String resolvedChannelId = channelId;
            if (sound != null && !sound.isEmpty() && !"default".equalsIgnoreCase(sound)) {
                String rawName = sound.replaceAll("\\.[^.]+$", "").toLowerCase();
                int resId = appContext.getResources().getIdentifier(rawName, "raw", appContext.getPackageName());
                if (resId == 0 && "calypso".equals(rawName)) {
                    resId = R.raw.calypso;
                }
                if (resId != 0) {
                    customSoundUri = Uri.parse("android.resource://" + appContext.getPackageName() + "/" + resId);
                    resolvedChannelId = channelId + "_" + rawName;
                }
            }

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                NotificationChannel ch = new NotificationChannel(
                        resolvedChannelId,
                        channelName,
                        NotificationManager.IMPORTANCE_HIGH
                );
                ch.enableVibration(true);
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
                        .setPriority(Notification.PRIORITY_HIGH);
                if (customSoundUri != null) {
                    builder.setSound(customSoundUri)
                            .setDefaults(Notification.DEFAULT_VIBRATE | Notification.DEFAULT_LIGHTS);
                } else {
                    builder.setDefaults(Notification.DEFAULT_ALL);
                }
            }

            builder.setSmallIcon(smallIcon)
                    .setContentTitle(title)
                    .setContentText(body)
                    .setStyle(new Notification.BigTextStyle().bigText(body))
                    .setAutoCancel(true)
                    .setWhen(System.currentTimeMillis());

            if (contentIntent != null) {
                builder.setContentIntent(contentIntent);
            }

            nm.notify(id, builder.build());
            return true;
        } catch (Exception ignored) {
            return false;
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
