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
import android.os.Build;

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

    private MethodChannel channel;
    private Context appContext;
    private Activity activity;
    private ActivityPluginBinding activityBinding;
    private MethodChannel.Result pendingPermissionResult;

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
            boolean ok = dispatchNotification(id, title, body, channelId, channelName);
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

    private boolean dispatchNotification(int id, String title, String body, String channelId, String channelName) {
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

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                NotificationChannel ch = new NotificationChannel(
                        channelId,
                        channelName,
                        NotificationManager.IMPORTANCE_HIGH
                );
                ch.enableVibration(true);
                ch.setLockscreenVisibility(Notification.VISIBILITY_PUBLIC);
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
                builder = new Notification.Builder(appContext, channelId);
            } else {
                builder = new Notification.Builder(appContext)
                        .setPriority(Notification.PRIORITY_HIGH)
                        .setDefaults(Notification.DEFAULT_ALL);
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

    @Override
    public boolean onRequestPermissionsResult(int requestCode, String[] permissions, int[] grantResults) {
        if (requestCode != REQ_CODE_NOTIFICATIONS) {
            return false;
        }
        boolean granted = grantResults.length > 0 && grantResults[0] == PackageManager.PERMISSION_GRANTED;
        if (pendingPermissionResult != null) {
            MethodChannel.Result res = pendingPermissionResult;
            pendingPermissionResult = null;
            res.success(granted);
        }
        return true;
    }
}
