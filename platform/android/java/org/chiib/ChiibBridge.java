package org.chiib;

import android.app.Activity;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.job.JobInfo;
import android.app.job.JobScheduler;
import android.content.ComponentName;
import android.content.ContentResolver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.database.Cursor;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.Uri;
import android.os.BatteryManager;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.ParcelFileDescriptor;
import android.os.PersistableBundle;
import android.os.VibrationEffect;
import android.os.Vibrator;
import android.os.VibratorManager;
import android.provider.DocumentsContract;
import android.provider.OpenableColumns;
import android.provider.Settings;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.Base64;
import java.nio.charset.StandardCharsets;
import java.security.KeyStore;
import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

// Zero-AndroidX Android bridge for `chiib:capabilities`. Called via JNI from native
// Odin hosts to implement intents, share, haptics, runtime permissions,
// notifications, device/connectivity queries, and Android KeyStore-backed
// secure storage (API 34+).
public final class ChiibBridge {
    private static final String KEY_ALIAS = "chiib_secure_aes_key";
    private static final String PREFS_PREFIX = "chiib_secure_";
    private static final String DEFAULT_NOTIF_CHANNEL = "chiib_default";

    private ChiibBridge() {}

    public static boolean openUrl(Activity act, String url) {
        if (act == null || url == null || url.isEmpty()) return false;
        try {
            Intent intent = new Intent(Intent.ACTION_VIEW, Uri.parse(url));
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            act.startActivity(intent);
            return true;
        } catch (Throwable t) {
            return false;
        }
    }

    public static boolean openAppSettings(Activity act) {
        if (act == null) return false;
        try {
            Intent intent = new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.fromParts("package", act.getPackageName(), null));
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            act.startActivity(intent);
            return true;
        } catch (Throwable t) {
            return false;
        }
    }

    public static boolean startActivity(
            Activity act, String action, String uri, String pkg, String component, String mime) {
        if (act == null) return false;
        try {
            Intent intent = new Intent();
            if (action != null && !action.isEmpty()) intent.setAction(action);
            if (uri != null && !uri.isEmpty()) {
                if (mime != null && !mime.isEmpty()) {
                    intent.setDataAndType(Uri.parse(uri), mime);
                } else {
                    intent.setData(Uri.parse(uri));
                }
            } else if (mime != null && !mime.isEmpty()) {
                intent.setType(mime);
            }
            if (pkg != null && !pkg.isEmpty()) {
                if (component != null && !component.isEmpty()) {
                    intent.setComponent(new ComponentName(pkg, component));
                } else {
                    intent.setPackage(pkg);
                }
            }
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            act.startActivity(intent);
            return true;
        } catch (Throwable t) {
            return false;
        }
    }

    public static boolean shareText(Activity act, String text, String title) {
        if (act == null || text == null) return false;
        try {
            Intent send = new Intent(Intent.ACTION_SEND);
            send.setType("text/plain");
            send.putExtra(Intent.EXTRA_TEXT, text);
            Intent chooser = Intent.createChooser(send, (title != null && !title.isEmpty()) ? title : null);
            chooser.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            act.startActivity(chooser);
            return true;
        } catch (Throwable t) {
            return false;
        }
    }

    public static void hapticImpact(Activity act, int kind) {
        if (act == null) return;
        VibratorManager vm = (VibratorManager) act.getSystemService(Context.VIBRATOR_MANAGER_SERVICE);
        if (vm == null) return;
        Vibrator vib = vm.getDefaultVibrator();
        if (vib == null || !vib.hasVibrator()) return;
        int effect = VibrationEffect.EFFECT_TICK;
        switch (kind) {
            case 1: effect = VibrationEffect.EFFECT_CLICK; break;       // Medium
            case 2: effect = VibrationEffect.EFFECT_HEAVY_CLICK; break; // Heavy
            case 3: effect = VibrationEffect.EFFECT_TICK; break;        // Selection
            case 4: effect = VibrationEffect.EFFECT_DOUBLE_CLICK; break;// Success
            default: effect = VibrationEffect.EFFECT_TICK; break;
        }
        vib.vibrate(VibrationEffect.createPredefined(effect));
    }

    public static void hapticVibrate(Activity act, int ms) {
        if (act == null || ms <= 0) return;
        VibratorManager vm = (VibratorManager) act.getSystemService(Context.VIBRATOR_MANAGER_SERVICE);
        if (vm == null) return;
        Vibrator vib = vm.getDefaultVibrator();
        if (vib != null && vib.hasVibrator()) {
            vib.vibrate(VibrationEffect.createOneShot(ms, VibrationEffect.DEFAULT_AMPLITUDE));
        }
    }

    // Returns 0 = Granted, 1 = Denied, 2 = Permanently_Denied.
    public static int checkPermission(Activity act, String androidPerm) {
        if (act == null || androidPerm == null || androidPerm.isEmpty()) return 1;
        if (act.checkSelfPermission(androidPerm) == PackageManager.PERMISSION_GRANTED) {
            return 0;
        }
        return 1;
    }

    public static void requestPermission(Activity act, String androidPerm, int reqCode) {
        if (act == null || androidPerm == null || androidPerm.isEmpty()) return;
        act.runOnUiThread(() -> act.requestPermissions(new String[]{androidPerm}, reqCode));
    }

    public static boolean showNotification(
            Activity act, int id, String title, String body, String channelId) {
        return showNotification(act, id, title, body, channelId, null, 0, null, null, 0L);
    }

    public static boolean showNotification(
            Activity act, int id, String title, String body,
            String channelId, String channelName, int importance,
            String deepLinkUri, String groupKey, long delayMs) {
        if (act == null) return false;
        final Context appCtx = act.getApplicationContext();
        final Class<?> actCls = act.getClass();
        final String chId = (channelId != null && !channelId.isEmpty()) ? channelId : DEFAULT_NOTIF_CHANNEL;
        final String chName = (channelName != null && !channelName.isEmpty()) ? channelName : "General";
        final int androidImp;
        switch (importance) {
            case 1: androidImp = NotificationManager.IMPORTANCE_MIN; break;
            case 2: androidImp = NotificationManager.IMPORTANCE_LOW; break;
            case 3: androidImp = NotificationManager.IMPORTANCE_HIGH; break;
            default: androidImp = NotificationManager.IMPORTANCE_DEFAULT; break;
        }
        Runnable post = () -> {
            NotificationManager nm = (NotificationManager) appCtx.getSystemService(Context.NOTIFICATION_SERVICE);
            if (nm == null) return;
            if (nm.getNotificationChannel(chId) == null) {
                NotificationChannel ch = new NotificationChannel(chId, chName, androidImp);
                nm.createNotificationChannel(ch);
            }
            Intent tap = (deepLinkUri != null && !deepLinkUri.isEmpty())
                    ? new Intent(Intent.ACTION_VIEW, Uri.parse(deepLinkUri), appCtx, actCls)
                    : new Intent(appCtx, actCls);
            tap.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_CLEAR_TOP);
            PendingIntent pi = PendingIntent.getActivity(
                    appCtx, id, tap, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);

            int smallIcon = appCtx.getResources().getIdentifier(
                    "ic_notification", "drawable", appCtx.getPackageName());
            if (smallIcon == 0) {
                smallIcon = android.R.drawable.ic_dialog_info;
            }
            Notification.Builder b = new Notification.Builder(appCtx, chId)
                    .setSmallIcon(smallIcon)
                    .setContentTitle(title != null ? title : "")
                    .setContentText(body != null ? body : "")
                    .setContentIntent(pi)
                    .setAutoCancel(true);
            if (groupKey != null && !groupKey.isEmpty()) {
                b.setGroup(groupKey);
            }
            nm.notify(id, b.build());
        };
        if (delayMs > 0L) {
            new Handler(Looper.getMainLooper()).postDelayed(post, delayMs);
        } else {
            post.run();
        }
        return true;
    }

    public static void cancelNotification(Activity act, int id) {
        if (act == null) return;
        NotificationManager nm = (NotificationManager) act.getSystemService(Context.NOTIFICATION_SERVICE);
        if (nm != null) nm.cancel(id);
    }

    public static String getDeviceModel() {
        return Build.MANUFACTURER + " " + Build.MODEL;
    }

    public static String getOsVersion() {
        return "Android " + Build.VERSION.RELEASE + " (API " + Build.VERSION.SDK_INT + ")";
    }

    // Returns the Material You dynamic accent color (0xAARRGGBB) on Android 12+
    // (API 31+), or 0 if unavailable.
    public static int getDynamicAccentColor(Activity act) {
        if (act == null || Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return 0;
        try {
            return act.getResources().getColor(android.R.color.system_accent1_500, act.getTheme());
        } catch (Throwable t) {
            return 0;
        }
    }

    public static int getBatteryPercent(Activity act) {
        if (act == null) return -1;
        Intent st = act.registerReceiver(null, new IntentFilter(Intent.ACTION_BATTERY_CHANGED));
        if (st == null) return -1;
        int level = st.getIntExtra(BatteryManager.EXTRA_LEVEL, -1);
        int scale = st.getIntExtra(BatteryManager.EXTRA_SCALE, -1);
        if (level < 0 || scale <= 0) return -1;
        return (level * 100) / scale;
    }

    public static boolean isCharging(Activity act) {
        if (act == null) return false;
        Intent st = act.registerReceiver(null, new IntentFilter(Intent.ACTION_BATTERY_CHANGED));
        if (st == null) return false;
        int status = st.getIntExtra(BatteryManager.EXTRA_STATUS, -1);
        return status == BatteryManager.BATTERY_STATUS_CHARGING
                || status == BatteryManager.BATTERY_STATUS_FULL;
    }

    // Returns: 0=unknown, 1=none, 2=wifi, 3=cellular, 4=ethernet
    public static int getNetworkType(Activity act) {
        if (act == null) return 0;
        ConnectivityManager cm = (ConnectivityManager) act.getSystemService(Context.CONNECTIVITY_SERVICE);
        if (cm == null) return 0;
        Network active = cm.getActiveNetwork();
        if (active == null) return 1;
        NetworkCapabilities caps = cm.getNetworkCapabilities(active);
        if (caps == null) return 1;
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) return 2;
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) return 3;
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) return 4;
        return 0;
    }

    private static SecretKey getOrCreateKey() throws Exception {
        KeyStore ks = KeyStore.getInstance("AndroidKeyStore");
        ks.load(null);
        if (ks.containsAlias(KEY_ALIAS)) {
            return ((KeyStore.SecretKeyEntry) ks.getEntry(KEY_ALIAS, null)).getSecretKey();
        }
        KeyGenerator gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore");
        gen.init(new KeyGenParameterSpec.Builder(
                KEY_ALIAS, KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build());
        return gen.generateKey();
    }

    public static boolean secureSet(Activity act, String ns, String key, String value) {
        if (act == null || key == null || value == null) return false;
        try {
            Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(Cipher.ENCRYPT_MODE, getOrCreateKey());
            byte[] iv = cipher.getIV();
            byte[] ct = cipher.doFinal(value.getBytes(StandardCharsets.UTF_8));
            String packed = Base64.encodeToString(iv, Base64.NO_WRAP) + ":"
                    + Base64.encodeToString(ct, Base64.NO_WRAP);
            SharedPreferences sp = act.getSharedPreferences(PREFS_PREFIX + (ns != null ? ns : "default"), Context.MODE_PRIVATE);
            return sp.edit().putString(key, packed).commit();
        } catch (Throwable t) {
            return false;
        }
    }

    public static String secureGet(Activity act, String ns, String key) {
        if (act == null || key == null) return null;
        try {
            SharedPreferences sp = act.getSharedPreferences(PREFS_PREFIX + (ns != null ? ns : "default"), Context.MODE_PRIVATE);
            String packed = sp.getString(key, null);
            if (packed == null) return null;
            int sep = packed.indexOf(':');
            if (sep <= 0) return null;
            byte[] iv = Base64.decode(packed.substring(0, sep), Base64.NO_WRAP);
            byte[] ct = Base64.decode(packed.substring(sep + 1), Base64.NO_WRAP);
            Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(Cipher.DECRYPT_MODE, getOrCreateKey(), new GCMParameterSpec(128, iv));
            return new String(cipher.doFinal(ct), StandardCharsets.UTF_8);
        } catch (Throwable t) {
            return null;
        }
    }

    public static boolean secureDelete(Activity act, String ns, String key) {
        if (act == null || key == null) return false;
        SharedPreferences sp = act.getSharedPreferences(PREFS_PREFIX + (ns != null ? ns : "default"), Context.MODE_PRIVATE);
        return sp.edit().remove(key).commit();
    }

    // --- Android SAF (`content://`) document & tree helpers ---

    public static int openContentFd(Activity act, String uriStr, String mode) {
        if (act == null || uriStr == null || uriStr.isEmpty()) return -1;
        try {
            ContentResolver cr = act.getApplicationContext().getContentResolver();
            ParcelFileDescriptor pfd = cr.openFileDescriptor(Uri.parse(uriStr),
                    (mode != null && !mode.isEmpty()) ? mode : "r");
            if (pfd == null) return -1;
            return pfd.detachFd();
        } catch (Throwable t) {
            return -1;
        }
    }

    // Returns String[4]: [displayName, mimeType, sizeStr, isDirStr("1"|"0")].
    public static String[] statUri(Activity act, String uriStr) {
        if (act == null || uriStr == null || uriStr.isEmpty()) return null;
        try {
            ContentResolver cr = act.getApplicationContext().getContentResolver();
            Uri uri = Uri.parse(uriStr);
            String name = "";
            String mime = cr.getType(uri);
            if (mime == null) mime = "";
            long size = -1L;
            boolean isDir = DocumentsContract.Document.MIME_TYPE_DIR.equals(mime);

            String[] proj = new String[] {
                OpenableColumns.DISPLAY_NAME,
                OpenableColumns.SIZE,
                DocumentsContract.Document.COLUMN_MIME_TYPE
            };
            try (Cursor c = cr.query(uri, proj, null, null, null)) {
                if (c != null && c.moveToFirst()) {
                    int iName = c.getColumnIndex(OpenableColumns.DISPLAY_NAME);
                    if (iName >= 0 && !c.isNull(iName)) name = c.getString(iName);
                    int iSize = c.getColumnIndex(OpenableColumns.SIZE);
                    if (iSize >= 0 && !c.isNull(iSize)) size = c.getLong(iSize);
                    int iMime = c.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE);
                    if (iMime >= 0 && !c.isNull(iMime)) {
                        String m = c.getString(iMime);
                        if (m != null && !m.isEmpty()) mime = m;
                    }
                    isDir = DocumentsContract.Document.MIME_TYPE_DIR.equals(mime);
                }
            } catch (Throwable ignored) {}
            return new String[] { name, mime, Long.toString(size), isDir ? "1" : "0" };
        } catch (Throwable t) {
            return null;
        }
    }

    private static Uri resolveTreeDocumentUri(Uri treeOrDocUri) {
        if (DocumentsContract.isDocumentUri(null, treeOrDocUri)) {
            return treeOrDocUri;
        }
        String docId = DocumentsContract.getTreeDocumentId(treeOrDocUri);
        return DocumentsContract.buildDocumentUriUsingTree(treeOrDocUri, docId);
    }

    // Returns flat String[5*N]: [childUri, displayName, mimeType, sizeStr, isDirStr].
    public static String[] listTree(Activity act, String treeUriStr) {
        if (act == null || treeUriStr == null || treeUriStr.isEmpty()) return null;
        try {
            ContentResolver cr = act.getApplicationContext().getContentResolver();
            Uri treeUri = Uri.parse(treeUriStr);
            String parentDocId = DocumentsContract.isDocumentUri(act, treeUri)
                    ? DocumentsContract.getDocumentId(treeUri)
                    : DocumentsContract.getTreeDocumentId(treeUri);
            Uri childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentDocId);
            String[] proj = new String[] {
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                DocumentsContract.Document.COLUMN_MIME_TYPE,
                DocumentsContract.Document.COLUMN_SIZE
            };
            java.util.ArrayList<String> out = new java.util.ArrayList<>();
            try (Cursor c = cr.query(childrenUri, proj, null, null, null)) {
                if (c == null) return new String[0];
                int iId = c.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID);
                int iName = c.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME);
                int iMime = c.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE);
                int iSize = c.getColumnIndex(DocumentsContract.Document.COLUMN_SIZE);
                while (c.moveToNext()) {
                    if (iId < 0 || c.isNull(iId)) continue;
                    String docId = c.getString(iId);
                    Uri childUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId);
                    String name = (iName >= 0 && !c.isNull(iName)) ? c.getString(iName) : "";
                    String mime = (iMime >= 0 && !c.isNull(iMime)) ? c.getString(iMime) : "";
                    long size = (iSize >= 0 && !c.isNull(iSize)) ? c.getLong(iSize) : -1L;
                    boolean isDir = DocumentsContract.Document.MIME_TYPE_DIR.equals(mime);
                    out.add(childUri.toString());
                    out.add(name);
                    out.add(mime);
                    out.add(Long.toString(size));
                    out.add(isDir ? "1" : "0");
                }
            }
            return out.toArray(new String[0]);
        } catch (Throwable t) {
            return null;
        }
    }

    public static String createDocument(Activity act, String treeUriStr, String name, String mimeType) {
        if (act == null || treeUriStr == null || name == null || name.isEmpty()) return null;
        try {
            ContentResolver cr = act.getApplicationContext().getContentResolver();
            Uri treeUri = Uri.parse(treeUriStr);
            Uri parentDocUri = DocumentsContract.isDocumentUri(act, treeUri)
                    ? treeUri
                    : DocumentsContract.buildDocumentUriUsingTree(
                            treeUri, DocumentsContract.getTreeDocumentId(treeUri));
            String mime = (mimeType != null && !mimeType.isEmpty()) ? mimeType : "application/octet-stream";
            Uri created = DocumentsContract.createDocument(cr, parentDocUri, mime, name);
            return created != null ? created.toString() : null;
        } catch (Throwable t) {
            return null;
        }
    }

    public static boolean deleteDocument(Activity act, String uriStr) {
        if (act == null || uriStr == null || uriStr.isEmpty()) return false;
        try {
            ContentResolver cr = act.getApplicationContext().getContentResolver();
            return DocumentsContract.deleteDocument(cr, Uri.parse(uriStr));
        } catch (Throwable t) {
            return false;
        }
    }

    public static boolean persistUriPermission(Activity act, String uriStr, boolean write) {
        if (act == null || uriStr == null || uriStr.isEmpty()) return false;
        try {
            ContentResolver cr = act.getApplicationContext().getContentResolver();
            int flags = Intent.FLAG_GRANT_READ_URI_PERMISSION;
            if (write) flags |= Intent.FLAG_GRANT_WRITE_URI_PERMISSION;
            cr.takePersistableUriPermission(Uri.parse(uriStr), flags);
            return true;
        } catch (Throwable t) {
            return false;
        }
    }

    // --- Live connectivity (lazy NetworkCallback) ---

    private static native void nativeOnConnectivityChanged(int packed);
    private static ConnectivityManager.NetworkCallback sNetCallback = null;

    // Bit-packed: bits 0..3 = network type (0=unknown,1=none,2=wifi,3=cellular,4=ethernet),
    // bit 4 = metered, bit 5 = validated.
    private static int packCapabilities(NetworkCapabilities caps) {
        if (caps == null) return 1; // None
        int net = 0;
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) net = 2;
        else if (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) net = 3;
        else if (caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) net = 4;
        boolean metered = !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED);
        boolean validated = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED);
        return net | (metered ? 16 : 0) | (validated ? 32 : 0);
    }

    public static int queryConnectivity(Activity act) {
        if (act == null) return 0;
        ConnectivityManager cm = (ConnectivityManager) act.getSystemService(Context.CONNECTIVITY_SERVICE);
        if (cm == null) return 0;
        Network active = cm.getActiveNetwork();
        if (active == null) return 1;
        return packCapabilities(cm.getNetworkCapabilities(active));
    }

    public static synchronized boolean startConnectivityWatcher(Activity act) {
        if (act == null) return false;
        if (sNetCallback != null) return true;
        final ConnectivityManager cm = (ConnectivityManager) act.getApplicationContext()
                .getSystemService(Context.CONNECTIVITY_SERVICE);
        if (cm == null) return false;
        ConnectivityManager.NetworkCallback cb = new ConnectivityManager.NetworkCallback() {
            @Override
            public void onAvailable(Network network) {
                nativeOnConnectivityChanged(packCapabilities(cm.getNetworkCapabilities(network)));
            }

            @Override
            public void onCapabilitiesChanged(Network network, NetworkCapabilities caps) {
                nativeOnConnectivityChanged(packCapabilities(caps));
            }

            @Override
            public void onLost(Network network) {
                Network active = cm.getActiveNetwork();
                nativeOnConnectivityChanged(active != null ? packCapabilities(cm.getNetworkCapabilities(active)) : 1);
            }
        };
        try {
            cm.registerDefaultNetworkCallback(cb);
            sNetCallback = cb;
            // Push initial snapshot immediately.
            nativeOnConnectivityChanged(queryConnectivity(act));
            return true;
        } catch (Throwable t) {
            return false;
        }
    }

    public static synchronized void stopConnectivityWatcher(Activity act) {
        if (sNetCallback == null) return;
        ConnectivityManager.NetworkCallback cb = sNetCallback;
        sNetCallback = null;
        if (act == null) return;
        ConnectivityManager cm = (ConnectivityManager) act.getApplicationContext()
                .getSystemService(Context.CONNECTIVITY_SERVICE);
        if (cm == null) return;
        try {
            cm.unregisterNetworkCallback(cb);
        } catch (Throwable ignored) {}
    }

    // --- Persistent background jobs (JobScheduler + ChiibJobService) ---

    public static boolean scheduleJob(
            Activity act, int jobId, String id, String payload,
            long periodicMs, long initialDelayMs, int network,
            boolean charging, boolean batteryNotLow, boolean expedited,
            boolean persisted, boolean replace, int backoffPolicy, long backoffMs) {
        if (act == null || id == null || id.isEmpty()) return false;
        try {
            Context appCtx = act.getApplicationContext();
            JobScheduler js = (JobScheduler) appCtx.getSystemService(Context.JOB_SCHEDULER_SERVICE);
            if (js == null) return false;

            if (!replace && js.getPendingJob(jobId) != null) {
                return true; // Job_Policy.Keep
            }

            PersistableBundle extras = new PersistableBundle();
            extras.putString(ChiibJobService.EXTRA_JOB_ID, id);
            extras.putString(ChiibJobService.EXTRA_PAYLOAD, payload != null ? payload : "");

            ComponentName comp = new ComponentName(appCtx, ChiibJobService.class);
            JobInfo.Builder b = new JobInfo.Builder(jobId, comp)
                    .setExtras(extras)
                    .setRequiresCharging(charging)
                    .setRequiresBatteryNotLow(batteryNotLow)
                    .setPersisted(persisted);

            switch (network) {
                case 1: b.setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY); break;
                case 2: b.setRequiredNetworkType(JobInfo.NETWORK_TYPE_UNMETERED); break;
                default: b.setRequiredNetworkType(JobInfo.NETWORK_TYPE_NONE); break;
            }

            if (periodicMs > 0L) {
                long minPeriod = JobInfo.getMinPeriodMillis();
                b.setPeriodic(Math.max(periodicMs, minPeriod));
            } else {
                if (expedited && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    b.setExpedited(true);
                } else if (initialDelayMs > 0L) {
                    b.setMinimumLatency(initialDelayMs);
                }
            }

            if (backoffMs > 0L) {
                int policy = (backoffPolicy == 1)
                        ? JobInfo.BACKOFF_POLICY_LINEAR
                        : JobInfo.BACKOFF_POLICY_EXPONENTIAL;
                b.setBackoffCriteria(backoffMs, policy);
            }

            return js.schedule(b.build()) == JobScheduler.RESULT_SUCCESS;
        } catch (Throwable t) {
            return false;
        }
    }

    public static boolean cancelJob(Activity act, int jobId) {
        if (act == null) return false;
        JobScheduler js = (JobScheduler) act.getApplicationContext().getSystemService(Context.JOB_SCHEDULER_SERVICE);
        if (js == null) return false;
        js.cancel(jobId);
        return true;
    }

    public static boolean cancelAllJobs(Activity act) {
        if (act == null) return false;
        JobScheduler js = (JobScheduler) act.getApplicationContext().getSystemService(Context.JOB_SCHEDULER_SERVICE);
        if (js == null) return false;
        js.cancelAll();
        return true;
    }

    public static boolean isJobScheduled(Activity act, int jobId) {
        if (act == null) return false;
        JobScheduler js = (JobScheduler) act.getApplicationContext().getSystemService(Context.JOB_SCHEDULER_SERVICE);
        if (js == null) return false;
        return js.getPendingJob(jobId) != null;
    }
}
