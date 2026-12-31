package org.chiib;

import android.app.Activity;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Intent;
import android.content.res.AssetManager;
import android.content.res.Configuration;
import android.graphics.Insets;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.util.Log;
import android.view.Choreographer;
import android.view.WindowInsets;
import android.view.WindowInsetsAnimation;
import android.view.inputmethod.InputMethodManager;
import android.window.BackEvent;
import android.window.OnBackAnimationCallback;
import android.window.OnBackInvokedDispatcher;
import java.util.List;

// Thin Android UI-thread host: owns the SurfaceView, Choreographer frame
// pacing, edge-to-edge/IME insets, predictive back, clipboard, and JNI
// lifecycle calls. All rendering and UI state live in native Odin.
public class ChiibActivity extends Activity {
    private static final String TAG = "Chiib";
    private static final String STATE_KEY = "chiib_saved_state";
    private static final int MAX_SAVED_STATE_BYTES = 64 * 1024;
    static { System.loadLibrary("chiib_app"); }

    private static native boolean nativeSurfaceTranslucent();
    private static native void nativeOnCreate(Activity activity, AssetManager assets, float density);
    private static native void nativeOnDeepLink(String uri);
    private static native byte[] nativeOnSaveState();
    private static native void nativeOnRestoreState(byte[] data);
    private static native void nativeOnFilePickResult(long reqId, int kind, boolean cancelled, String[] uris);

    private static final int REQ_FILE_PICK = 9101;
    private long pendingPickReqId = 0L;
    private int pendingPickKind = 0;
    private boolean pendingPickPersist = false;
    private static native void nativeOnMotionScale(float scale);
    private static native void nativeOnSafeInsets(float top, float right, float bottom, float left);
    private static native void nativeOnBackStarted();
    private static native void nativeOnBackProgressed(float progress);
    private static native void nativeOnBackInvoked();
    private static native void nativeOnBackCancelled();
    private static native void nativeOnFrame(long nowMs);
    private static native void nativeOnResume();
    private static native void nativeOnPause();
    private static native void nativeOnStop();
    private static native void nativeOnDestroy();
    private static native void nativeOnTrimMemory(int level);
    private static native void nativeOnConfigurationChanged();

    private ChiibView view;
    private final Handler handler = new Handler(Looper.getMainLooper());
    private boolean resumed = false;
    private boolean framePosted = false;
    private boolean wakePosted = false;
    private float lastInsetTop = -1f;
    private float lastInsetRight = -1f;
    private float lastInsetBottom = -1f;
    private float lastInsetLeft = -1f;
    private boolean insetsAnimating = false;

    private final Choreographer.FrameCallback frameCallback = new Choreographer.FrameCallback() {
        @Override
        public void doFrame(long frameTimeNanos) {
            framePosted = false;
            if (resumed) {
                nativeOnFrame(frameTimeNanos / 1000000L);
            }
        }
    };

    private final Runnable wakeRunnable = new Runnable() {
        @Override
        public void run() {
            wakePosted = false;
            postFrame();
        }
    };

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        getWindow().setDecorFitsSystemWindows(false);

        view = new ChiibView(this, nativeSurfaceTranslucent());
        setContentView(view);

        view.setOnApplyWindowInsetsListener((v, insets) -> {
            if (!insetsAnimating) {
                dispatchInsets(insets);
            }
            return insets;
        });
        view.setWindowInsetsAnimationCallback(new WindowInsetsAnimation.Callback(
                WindowInsetsAnimation.Callback.DISPATCH_MODE_STOP) {
            @Override
            public void onPrepare(WindowInsetsAnimation animation) {
                insetsAnimating = true;
            }

            @Override
            public WindowInsets onProgress(WindowInsets insets, List<WindowInsetsAnimation> running) {
                insetsAnimating = true;
                dispatchInsets(insets);
                return insets;
            }

            @Override
            public void onEnd(WindowInsetsAnimation animation) {
                insetsAnimating = false;
                WindowInsets insets = view.getRootWindowInsets();
                if (insets != null) {
                    dispatchInsets(insets);
                }
            }
        });

        OnBackAnimationCallback backCallback = new OnBackAnimationCallback() {
            @Override
            public void onBackStarted(BackEvent event) {
                nativeOnBackStarted();
            }

            @Override
            public void onBackProgressed(BackEvent event) {
                nativeOnBackProgressed(event.getProgress());
            }

            @Override
            public void onBackInvoked() {
                nativeOnBackInvoked();
            }

            @Override
            public void onBackCancelled() {
                nativeOnBackCancelled();
            }
        };
        getOnBackInvokedDispatcher().registerOnBackInvokedCallback(
                OnBackInvokedDispatcher.PRIORITY_DEFAULT, backCallback);

        float density = getResources().getDisplayMetrics().density;
        nativeOnCreate(this, getAssets(), density);
        nativeOnMotionScale(readMotionScale());
        if (savedInstanceState != null) {
            byte[] saved = savedInstanceState.getByteArray(STATE_KEY);
            if (saved != null && saved.length > 0) {
                nativeOnRestoreState(saved);
            }
        }
        dispatchIntent(getIntent());
        view.requestFocus();
        Log.i(TAG, "ChiibActivity.onCreate density=" + density);
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        setIntent(intent);
        dispatchIntent(intent);
    }

    private void dispatchIntent(Intent intent) {
        if (intent == null) {
            return;
        }
        String uri = intent.getDataString();
        if (uri != null && !uri.isEmpty()) {
            nativeOnDeepLink(uri);
        }
    }

    public boolean launchFilePicker(long reqId, int kind, boolean multi,
            String[] mimeTypes, String suggestedName, boolean persist) {
        try {
            Intent intent;
            if (kind == 1) {
                intent = new Intent(Intent.ACTION_CREATE_DOCUMENT);
                intent.addCategory(Intent.CATEGORY_OPENABLE);
                String mime = (mimeTypes != null && mimeTypes.length > 0 && mimeTypes[0] != null && !mimeTypes[0].isEmpty())
                        ? mimeTypes[0] : "application/octet-stream";
                intent.setType(mime);
                if (suggestedName != null && !suggestedName.isEmpty()) {
                    intent.putExtra(Intent.EXTRA_TITLE, suggestedName);
                }
                intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
            } else if (kind == 2) {
                intent = new Intent(Intent.ACTION_OPEN_DOCUMENT_TREE);
                intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
            } else {
                intent = new Intent(Intent.ACTION_OPEN_DOCUMENT);
                intent.addCategory(Intent.CATEGORY_OPENABLE);
                if (mimeTypes != null && mimeTypes.length == 1 && mimeTypes[0] != null && !mimeTypes[0].isEmpty()) {
                    intent.setType(mimeTypes[0]);
                } else {
                    intent.setType("*/*");
                    if (mimeTypes != null && mimeTypes.length > 1) {
                        intent.putExtra(Intent.EXTRA_MIME_TYPES, mimeTypes);
                    }
                }
                if (multi) {
                    intent.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true);
                }
                intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
            }
            if (persist) {
                intent.addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION);
            }
            pendingPickReqId = reqId;
            pendingPickKind = kind;
            pendingPickPersist = persist;
            runOnUiThread(() -> startActivityForResult(intent, REQ_FILE_PICK));
            return true;
        } catch (Throwable t) {
            return false;
        }
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (requestCode != REQ_FILE_PICK || pendingPickReqId == 0L) {
            return;
        }
        long reqId = pendingPickReqId;
        int kind = pendingPickKind;
        boolean persist = pendingPickPersist;
        pendingPickReqId = 0L;

        if (resultCode != RESULT_OK || data == null) {
            nativeOnFilePickResult(reqId, kind, true, null);
            return;
        }

        java.util.ArrayList<String> uris = new java.util.ArrayList<>();
        android.content.ClipData clip = data.getClipData();
        if (clip != null && clip.getItemCount() > 0) {
            for (int i = 0; i < clip.getItemCount(); i++) {
                android.net.Uri u = clip.getItemAt(i).getUri();
                if (u != null) {
                    if (persist) {
                        ChiibBridge.persistUriPermission(this, u.toString(), kind != 0);
                    }
                    uris.add(u.toString());
                }
            }
        } else if (data.getData() != null) {
            android.net.Uri u = data.getData();
            if (persist) {
                ChiibBridge.persistUriPermission(this, u.toString(), kind != 0);
            }
            uris.add(u.toString());
        }
        if (uris.isEmpty()) {
            nativeOnFilePickResult(reqId, kind, true, null);
        } else {
            nativeOnFilePickResult(reqId, kind, false, uris.toArray(new String[0]));
        }
    }

    @Override
    protected void onSaveInstanceState(Bundle outState) {
        super.onSaveInstanceState(outState);
        byte[] saved = nativeOnSaveState();
        if (saved != null && saved.length > 0) {
            if (saved.length <= MAX_SAVED_STATE_BYTES) {
                outState.putByteArray(STATE_KEY, saved);
            } else {
                Log.w(TAG, "ChiibActivity: saved state (" + saved.length
                        + " B) exceeds 64 KB Binder cap; dropped");
            }
        }
    }

    private float readMotionScale() {
        float scale = Settings.Global.getFloat(getContentResolver(),
                Settings.Global.ANIMATOR_DURATION_SCALE, 1.0f);
        return scale >= 0f ? scale : 0f;
    }

    private void dispatchInsets(WindowInsets insets) {
        if (insets == null) {
            return;
        }
        Insets system = insets.getInsets(
                WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout());
        Insets ime = insets.getInsets(WindowInsets.Type.ime());
        float top = Math.max(system.top, 0);
        float right = Math.max(system.right, 0);
        float bottom = Math.max(Math.max(system.bottom, 0), Math.max(ime.bottom, 0));
        float left = Math.max(system.left, 0);
        if (top == lastInsetTop && right == lastInsetRight
                && bottom == lastInsetBottom && left == lastInsetLeft) {
            return;
        }
        lastInsetTop = top;
        lastInsetRight = right;
        lastInsetBottom = bottom;
        lastInsetLeft = left;
        nativeOnSafeInsets(top, right, bottom, left);
    }

    private void postFrame() {
        if (!resumed || framePosted) {
            return;
        }
        framePosted = true;
        Choreographer.getInstance().postFrameCallback(frameCallback);
    }

    private void cancelScheduled() {
        if (wakePosted) {
            handler.removeCallbacks(wakeRunnable);
            wakePosted = false;
        }
        if (framePosted) {
            Choreographer.getInstance().removeFrameCallback(frameCallback);
            framePosted = false;
        }
    }

    // Called from native after every frame/wake decision. delayMs == 0 posts
    // at most one deduplicated Choreographer callback; > 0 arms one delayed
    // wakeup; < 0 parks completely (zero callbacks armed).
    public void scheduleFrame(long delayMs) {
        if (!resumed || delayMs < 0) {
            cancelScheduled();
            return;
        }
        if (delayMs == 0) {
            if (wakePosted) {
                handler.removeCallbacks(wakeRunnable);
                wakePosted = false;
            }
            postFrame();
            return;
        }
        if (wakePosted) {
            handler.removeCallbacks(wakeRunnable);
            wakePosted = false;
        }
        wakePosted = true;
        handler.postDelayed(wakeRunnable, delayMs);
    }

    public void setFrameRate(final float hz, final boolean fixedSource) {
        if (view != null) {
            view.applyFrameRate(hz, fixedSource);
        }
    }

    public void showKeyboard(final boolean show) {
        if (view == null) {
            return;
        }
        InputMethodManager imm = (InputMethodManager) getSystemService(INPUT_METHOD_SERVICE);
        if (imm == null) {
            return;
        }
        if (show) {
            view.setImeWanted(true);
            view.requestFocus();
            imm.restartInput(view);
            imm.showSoftInput(view, InputMethodManager.SHOW_IMPLICIT);
        } else {
            view.setImeWanted(false);
            imm.hideSoftInputFromWindow(view.getWindowToken(), 0);
            imm.restartInput(view);
        }
    }

    public void updateImeState(final String text, final int selStart, final int selEnd) {
        if (view != null) {
            view.setImeMirror(text, selStart, selEnd);
        }
    }

    public void setClipboardText(final String text) {
        ClipboardManager cm = (ClipboardManager) getSystemService(CLIPBOARD_SERVICE);
        if (cm == null) {
            return;
        }
        cm.setPrimaryClip(ClipData.newPlainText("chiib", text == null ? "" : text));
    }

    public String getClipboardText() {
        ClipboardManager cm = (ClipboardManager) getSystemService(CLIPBOARD_SERVICE);
        if (cm == null || !cm.hasPrimaryClip()) {
            return "";
        }
        ClipData clip = cm.getPrimaryClip();
        if (clip == null || clip.getItemCount() == 0) {
            return "";
        }
        CharSequence text = clip.getItemAt(0).coerceToText(this);
        return text == null ? "" : text.toString();
    }

    @Override
    protected void onResume() {
        super.onResume();
        resumed = true;
        nativeOnResume();
        nativeOnMotionScale(readMotionScale());
    }

    @Override
    protected void onPause() {
        resumed = false;
        cancelScheduled();
        setFrameRate(0f, false);
        nativeOnPause();
        super.onPause();
    }

    @Override
    protected void onStop() {
        nativeOnStop();
        super.onStop();
    }

    @Override
    protected void onDestroy() {
        cancelScheduled();
        nativeOnDestroy();
        super.onDestroy();
    }

    @Override
    public void onTrimMemory(int level) {
        super.onTrimMemory(level);
        nativeOnTrimMemory(level);
    }

    @Override
    public void onConfigurationChanged(Configuration newConfig) {
        super.onConfigurationChanged(newConfig);
        nativeOnConfigurationChanged();
    }
}
