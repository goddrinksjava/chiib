package org.chiib;

import android.content.Context;
import android.graphics.PixelFormat;
import android.graphics.Rect;
import android.os.Build;
import android.os.Bundle;
import android.text.Editable;
import android.text.InputType;
import android.text.Selection;
import android.text.SpannableStringBuilder;
import android.text.Spanned;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.Surface;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import android.view.accessibility.AccessibilityEvent;
import android.view.accessibility.AccessibilityManager;
import android.view.accessibility.AccessibilityNodeInfo;
import android.view.accessibility.AccessibilityNodeProvider;
import android.view.inputmethod.BaseInputConnection;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputConnection;
import android.view.inputmethod.InputMethodManager;
import android.view.inputmethod.TextAttribute;
import java.nio.charset.StandardCharsets;

// Surface owner + input bridge. SurfaceDestroyed synchronously detaches the
// native Vulkan swapchain/surface before returning, per SurfaceHolder's
// contract; native preserves the VkDevice, ui.Context, and app state.
public class ChiibView extends SurfaceView implements SurfaceHolder.Callback2 {
    private static native void nativeOnSurfaceCreated(Surface surface);
    private static native void nativeOnSurfaceChanged(Surface surface, int width, int height, float density);
    private static native void nativeOnSurfaceRedrawNeeded();
    private static native void nativeOnSurfaceDestroyed();
    private static native void nativeOnTouch(int action, int pointerId, int toolType,
            float x, float y, float pressure, float tiltX, float tiltY, long timeNs,
            float[] historyData, long[] historyTimes);
    private static native void nativeOnTouchPointers(float[] data);
    private static native void nativeOnCommitText(String text);
    private static native void nativeOnPreedit(String text, int cursorByte);
    private static native void nativeOnDeleteSurrounding(int beforeBytes, int afterBytes);
    private static native void nativeOnImeAction(int action);
    private static native void nativeOnKeyEvent(int keyCode, int action, int unicodeChar);
    private static native int nativeA11yNodeCount();
    private static native int[] nativeA11yChildren(int parentId);
    private static native int[] nativeA11yNodeMeta(int virtualViewId);
    private static native String[] nativeA11yNodeStrings(int virtualViewId);
    private static native int nativeA11yHitTest(float x, float y);
    private static native boolean nativeA11yPerformAction(int virtualViewId, int action, String arg);

    private ChiibA11yProvider a11yProvider;
    private int hoveredVirtualId = AccessibilityNodeProvider.HOST_VIEW_ID;

    private static final Object COMPOSING_SPAN = new Object();

    private boolean imeWanted = false;
    private final SpannableStringBuilder imeBuffer = new SpannableStringBuilder();
    private int imeComposingStart = -1;
    private int imeComposingEnd = -1;
    private float frameRateHz = 0f;
    private boolean frameRateFixed = false;
    private boolean frameRateSet = false;

    public ChiibView(Context context) {
        this(context, true);
    }

    public ChiibView(Context context, boolean translucent) {
        super(context);
        // Translucent is the default so the compositor honors PRE_MULTIPLIED
        // alpha for hole-punched underlays (.Underlay subsurfaces); apps
        // registered with opaque_surface = true get an opaque surface.
        getHolder().setFormat(translucent ? PixelFormat.TRANSLUCENT : PixelFormat.OPAQUE);
        getHolder().addCallback(this);
        setFocusable(true);
        setFocusableInTouchMode(true);
    }

    public void setImeWanted(boolean wanted) {
        imeWanted = wanted;
    }

    private float displayRefreshRate() {
        android.view.Display d = getDisplay();
        if (d != null) {
            float r = d.getRefreshRate();
            if (r > 0f && Float.isFinite(r)) {
                return r;
            }
        }
        return 60f;
    }

    private void pushFrameRateToSurface(Surface s) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R || s == null || !s.isValid()) {
            return;
        }
        float targetHz = frameRateHz < 0f ? displayRefreshRate() : frameRateHz;
        int compat = frameRateFixed
                ? Surface.FRAME_RATE_COMPATIBILITY_FIXED_SOURCE
                : Surface.FRAME_RATE_COMPATIBILITY_DEFAULT;
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            s.setFrameRate(targetHz, compat, Surface.CHANGE_FRAME_RATE_ONLY_IF_SEAMLESS);
        } else {
            s.setFrameRate(targetHz, compat);
        }
    }

    // applyFrameRate votes a desired surface cadence on Android 11+ (LTPO/VRR):
    // hz < 0 -> active display refresh rate; hz == 0 -> no preference (idle drop);
    // hz > 0 -> explicit rate (e.g. fixedSource=true for video playback).
    public void applyFrameRate(float hz, boolean fixedSource) {
        if (frameRateSet && hz == frameRateHz && fixedSource == frameRateFixed) {
            return;
        }
        frameRateHz = hz;
        frameRateFixed = fixedSource;
        frameRateSet = true;
        pushFrameRateToSurface(getHolder().getSurface());
    }

    public void setImeMirror(String text, int selStart, int selEnd) {
        imeBuffer.clear();
        if (text != null && !text.isEmpty()) {
            imeBuffer.append(text);
        }
        int len = imeBuffer.length();
        int s = Math.max(0, Math.min(selStart, len));
        int e = Math.max(0, Math.min(selEnd, len));
        Selection.setSelection(imeBuffer, s, e);
        clearComposing();
    }

    private void clearComposing() {
        if (imeBuffer.getSpanStart(COMPOSING_SPAN) >= 0) {
            imeBuffer.removeSpan(COMPOSING_SPAN);
        }
        imeComposingStart = -1;
        imeComposingEnd = -1;
    }

    private void markComposing(int start, int end) {
        if (start < 0 || end <= start || end > imeBuffer.length()) {
            clearComposing();
            return;
        }
        if (imeBuffer.getSpanStart(COMPOSING_SPAN) >= 0) {
            imeBuffer.removeSpan(COMPOSING_SPAN);
        }
        imeComposingStart = start;
        imeComposingEnd = end;
        imeBuffer.setSpan(COMPOSING_SPAN, start, end,
                Spanned.SPAN_EXCLUSIVE_EXCLUSIVE | Spanned.SPAN_COMPOSING);
    }

    private void notifySelection() {
        InputMethodManager imm = (InputMethodManager) getContext().getSystemService(Context.INPUT_METHOD_SERVICE);
        if (imm != null) {
            imm.updateSelection(this, selectionStart(), selectionEnd(),
                    imeComposingStart, imeComposingEnd);
        }
    }

    private int selectionStart() {
        int s = Selection.getSelectionStart(imeBuffer);
        if (s < 0 || s > imeBuffer.length()) {
            return imeBuffer.length();
        }
        return s;
    }

    private int selectionEnd() {
        int e = Selection.getSelectionEnd(imeBuffer);
        if (e < 0 || e > imeBuffer.length()) {
            return imeBuffer.length();
        }
        return e;
    }

    private void replaceSelection(String text) {
        int start = selectionStart();
        int end = selectionEnd();
        if (start > end) {
            int tmp = start;
            start = end;
            end = tmp;
        }
        imeBuffer.replace(start, end, text);
        int cursor = start + text.length();
        Selection.setSelection(imeBuffer, cursor, cursor);
    }

    @Override
    public void surfaceCreated(SurfaceHolder holder) {
        Surface surf = holder.getSurface();
        if (frameRateSet) {
            pushFrameRateToSurface(surf);
        }
        nativeOnSurfaceCreated(surf);
    }

    @Override
    public void surfaceChanged(SurfaceHolder holder, int format, int width, int height) {
        float density = getResources().getDisplayMetrics().density;
        nativeOnSurfaceChanged(holder.getSurface(), width, height, density);
    }

    @Override
    public void surfaceRedrawNeeded(SurfaceHolder holder) {
        nativeOnSurfaceRedrawNeeded();
    }

    @Override
    public void surfaceDestroyed(SurfaceHolder holder) {
        nativeOnSurfaceDestroyed();
    }

    @Override
    public boolean onTouchEvent(MotionEvent event) {
        requestFocus();
        final int action = event.getActionMasked();
        if (action == MotionEvent.ACTION_MOVE && event.getPointerCount() > 1) {
            // Multi-pointer move: one packed JNI call with every active
            // pointer (id, toolType, x, y, pressure), no per-pointer calls.
            final int count = event.getPointerCount();
            float[] data = new float[count * 5];
            for (int i = 0; i < count; i++) {
                int off = i * 5;
                data[off] = event.getPointerId(i);
                data[off + 1] = event.getToolType(i);
                data[off + 2] = event.getX(i);
                data[off + 3] = event.getY(i);
                data[off + 4] = event.getPressure(i);
            }
            nativeOnTouchPointers(data);
            return true;
        }
        int idx = 0;
        if (action == MotionEvent.ACTION_POINTER_DOWN || action == MotionEvent.ACTION_POINTER_UP) {
            idx = event.getActionIndex();
        }
        if (idx < 0 || idx >= event.getPointerCount()) {
            idx = 0;
        }
        final int pointerId = event.getPointerId(idx);
        final int toolType = event.getToolType(idx);
        final float x = event.getX(idx);
        final float y = event.getY(idx);
        final float pressure = event.getPressure(idx);
        float tiltX = 0f;
        float tiltY = 0f;
        if (toolType == MotionEvent.TOOL_TYPE_STYLUS || toolType == MotionEvent.TOOL_TYPE_ERASER) {
            float tilt = event.getAxisValue(MotionEvent.AXIS_TILT, idx);
            float orient = event.getAxisValue(MotionEvent.AXIS_ORIENTATION, idx);
            tiltX = tilt * (float) Math.cos(orient);
            tiltY = tilt * (float) Math.sin(orient);
        }
        final long timeNs = event.getEventTime() * 1000000L;
        final int historySize = event.getHistorySize();
        float[] historyData = null;
        long[] historyTimes = null;
        if (historySize > 0) {
            historyData = new float[historySize * 5];
            historyTimes = new long[historySize];
            for (int i = 0; i < historySize; i++) {
                int off = i * 5;
                historyData[off] = event.getHistoricalX(0, i);
                historyData[off + 1] = event.getHistoricalY(0, i);
                historyData[off + 2] = event.getHistoricalPressure(0, i);
                historyData[off + 3] = tiltX;
                historyData[off + 4] = tiltY;
                historyTimes[i] = event.getHistoricalEventTime(i) * 1000000L;
            }
        }
        nativeOnTouch(action, pointerId, toolType, x, y, pressure, tiltX, tiltY,
                timeNs, historyData, historyTimes);
        return true;
    }

    @Override
    public boolean onCheckIsTextEditor() {
        return imeWanted;
    }

    @Override
    public InputConnection onCreateInputConnection(EditorInfo outAttrs) {
        outAttrs.inputType = InputType.TYPE_CLASS_TEXT;
        outAttrs.imeOptions = EditorInfo.IME_ACTION_DONE;
        outAttrs.initialSelStart = selectionStart();
        outAttrs.initialSelEnd = selectionEnd();
        return new BaseInputConnection(this, true) {
            @Override
            public Editable getEditable() {
                return imeBuffer;
            }

            @Override
            public boolean commitText(CharSequence text, int newCursorPosition) {
                String s = text == null ? "" : text.toString();
                if (imeComposingStart >= 0 && imeComposingEnd >= imeComposingStart
                        && imeComposingEnd <= imeBuffer.length()) {
                    imeBuffer.replace(imeComposingStart, imeComposingEnd, s);
                    Selection.setSelection(imeBuffer,
                            imeComposingStart + s.length(), imeComposingStart + s.length());
                    clearComposing();
                } else {
                    replaceSelection(s);
                }
                nativeOnPreedit("", -1);
                if (!s.isEmpty()) {
                    nativeOnCommitText(s);
                }
                notifySelection();
                return true;
            }

            @Override
            public boolean setComposingText(CharSequence text, int newCursorPosition) {
                String s = text == null ? "" : text.toString();
                int start;
                int end;
                if (imeComposingStart >= 0 && imeComposingEnd >= imeComposingStart
                        && imeComposingEnd <= imeBuffer.length()) {
                    start = imeComposingStart;
                    end = imeComposingEnd;
                } else {
                    start = selectionStart();
                    end = selectionEnd();
                    if (start > end) {
                        int tmp = start;
                        start = end;
                        end = tmp;
                    }
                }
                imeBuffer.replace(start, end, s);
                int cursor = start + s.length();
                Selection.setSelection(imeBuffer, cursor, cursor);
                if (s.isEmpty()) {
                    clearComposing();
                    nativeOnPreedit("", -1);
                } else {
                    markComposing(start, cursor);
                    nativeOnPreedit(s, utf8Length(s));
                }
                notifySelection();
                return true;
            }

            @Override
            public boolean finishComposingText() {
                if (imeComposingStart >= 0 && imeComposingEnd > imeComposingStart
                        && imeComposingEnd <= imeBuffer.length()) {
                    String s = imeBuffer.subSequence(imeComposingStart, imeComposingEnd).toString();
                    clearComposing();
                    nativeOnPreedit("", -1);
                    if (!s.isEmpty()) {
                        nativeOnCommitText(s);
                    }
                } else {
                    clearComposing();
                    nativeOnPreedit("", -1);
                }
                notifySelection();
                return true;
            }

            @Override
            public boolean deleteSurroundingText(int beforeLength, int afterLength) {
                if (beforeLength <= 0 && afterLength <= 0) {
                    nativeOnKeyEvent(KeyEvent.KEYCODE_DEL, KeyEvent.ACTION_DOWN, 0);
                    return true;
                }
                int len = imeBuffer.length();
                if (len == 0) {
                    nativeOnDeleteSurrounding(beforeLength, afterLength);
                    return true;
                }
                int s = Math.min(selectionStart(), selectionEnd());
                int e = Math.max(selectionStart(), selectionEnd());
                int bStart = Math.max(0, s - Math.max(beforeLength, 0));
                if (bStart > 0 && bStart < len && Character.isLowSurrogate(imeBuffer.charAt(bStart))) {
                    bStart--;
                }
                int aEnd = Math.min(len, e + Math.max(afterLength, 0));
                if (aEnd > 0 && aEnd < len && Character.isLowSurrogate(imeBuffer.charAt(aEnd))) {
                    aEnd++;
                }
                String beforeStr = imeBuffer.subSequence(bStart, s).toString();
                String afterStr = imeBuffer.subSequence(e, aEnd).toString();
                int beforeBytes = beforeStr.getBytes(StandardCharsets.UTF_8).length;
                int afterBytes = afterStr.getBytes(StandardCharsets.UTF_8).length;
                if (aEnd > bStart) {
                    imeBuffer.delete(bStart, aEnd);
                }
                int cursor = Math.min(bStart, imeBuffer.length());
                Selection.setSelection(imeBuffer, cursor, cursor);
                clearComposing();
                nativeOnDeleteSurrounding(beforeBytes, afterBytes);
                notifySelection();
                return true;
            }

            @Override
            public boolean performEditorAction(int actionCode) {
                nativeOnImeAction(actionCode);
                return true;
            }

            @Override
            public boolean sendKeyEvent(KeyEvent event) {
                if (event != null) {
                    updateMirrorForKey(event);
                    notifySelection();
                    nativeOnKeyEvent(event.getKeyCode(), event.getAction(), event.getUnicodeChar());
                }
                return true;
            }

            @Override
            public boolean setSelection(int start, int end) {
                int len = imeBuffer.length();
                int s = Math.max(0, Math.min(start, len));
                int e = Math.max(0, Math.min(end, len));
                Selection.setSelection(imeBuffer, s, e);
                notifySelection();
                return true;
            }

            @Override
            public boolean setComposingRegion(int start, int end) {
                int len = imeBuffer.length();
                int s = Math.max(0, Math.min(start, len));
                int e = Math.max(0, Math.min(end, len));
                if (s > e) {
                    int tmp = s;
                    s = e;
                    e = tmp;
                }
                if (s == e) {
                    clearComposing();
                    nativeOnPreedit("", -1);
                } else {
                    markComposing(s, e);
                    String sub = imeBuffer.subSequence(s, e).toString();
                    nativeOnPreedit(sub, utf8Length(sub));
                }
                notifySelection();
                return true;
            }

            @Override
            public boolean replaceText(int start, int end, CharSequence text,
                    int newCursorPosition, TextAttribute textAttribute) {
                int len = imeBuffer.length();
                int s = Math.max(0, Math.min(start, len));
                int e = Math.max(s, Math.min(end, len));
                String replacement = text == null ? "" : text.toString();
                String removed = imeBuffer.subSequence(s, e).toString();
                int selStartBefore = selectionStart();
                int selEndBefore = selectionEnd();
                imeBuffer.replace(s, e, replacement);
                int cursor = Math.min(s + replacement.length(), imeBuffer.length());
                Selection.setSelection(imeBuffer, cursor, cursor);
                clearComposing();
                if (s == selStartBefore && e == selEndBefore) {
                    // Replacing the selection: Text replaces the app selection.
                    if (!replacement.isEmpty()) {
                        nativeOnPreedit("", -1);
                        nativeOnCommitText(replacement);
                    }
                } else if (e == selStartBefore && s <= selStartBefore) {
                    int beforeBytes = removed.getBytes(StandardCharsets.UTF_8).length;
                    if (beforeBytes > 0) {
                        nativeOnDeleteSurrounding(beforeBytes, 0);
                    }
                    if (!replacement.isEmpty()) {
                        nativeOnPreedit("", -1);
                        nativeOnCommitText(replacement);
                    }
                } else if (s == selEndBefore && e >= selEndBefore) {
                    int afterBytes = removed.getBytes(StandardCharsets.UTF_8).length;
                    if (afterBytes > 0) {
                        nativeOnDeleteSurrounding(0, afterBytes);
                    }
                    if (!replacement.isEmpty()) {
                        nativeOnPreedit("", -1);
                        nativeOnCommitText(replacement);
                    }
                } else if (!replacement.isEmpty()) {
                    nativeOnPreedit("", -1);
                    nativeOnCommitText(replacement);
                }
                notifySelection();
                return true;
            }

            @Override
            public CharSequence getTextBeforeCursor(int length, int flags) {
                int end = Math.min(selectionStart(), imeBuffer.length());
                int start = Math.max(0, end - Math.max(length, 0));
                if (start >= end) {
                    return "";
                }
                return imeBuffer.subSequence(start, end).toString();
            }

            @Override
            public CharSequence getTextAfterCursor(int length, int flags) {
                int start = Math.min(selectionEnd(), imeBuffer.length());
                int end = Math.min(imeBuffer.length(), start + Math.max(length, 0));
                if (start >= end) {
                    return "";
                }
                return imeBuffer.subSequence(start, end).toString();
            }

            @Override
            public CharSequence getSelectedText(int flags) {
                int s = Math.min(selectionStart(), selectionEnd());
                int e = Math.max(selectionStart(), selectionEnd());
                if (s >= e) {
                    return null;
                }
                return imeBuffer.subSequence(s, e).toString();
            }

            @Override
            public int getCursorCapsMode(int reqModes) {
                return 0;
            }
        };
    }

    private static boolean isVolumeKey(int keyCode) {
        return keyCode == KeyEvent.KEYCODE_VOLUME_UP
                || keyCode == KeyEvent.KEYCODE_VOLUME_DOWN
                || keyCode == KeyEvent.KEYCODE_VOLUME_MUTE;
    }

    private void updateMirrorForKey(KeyEvent event) {
        if (event.getAction() != KeyEvent.ACTION_DOWN) {
            return;
        }
        int keyCode = event.getKeyCode();
        if (isVolumeKey(keyCode)) {
            return;
        }
        if (keyCode == KeyEvent.KEYCODE_DEL) {
            int s = Math.min(selectionStart(), selectionEnd());
            int e = Math.max(selectionStart(), selectionEnd());
            if (e > s) {
                imeBuffer.delete(s, e);
                Selection.setSelection(imeBuffer, s, s);
            } else if (s > 0) {
                int start = s - 1;
                if (start > 0 && Character.isLowSurrogate(imeBuffer.charAt(start))) {
                    start--;
                }
                imeBuffer.delete(start, s);
                Selection.setSelection(imeBuffer, start, start);
            }
            clearComposing();
        } else if (keyCode == KeyEvent.KEYCODE_FORWARD_DEL) {
            int s = Math.min(selectionStart(), selectionEnd());
            int e = Math.max(selectionStart(), selectionEnd());
            if (e > s) {
                imeBuffer.delete(s, e);
                Selection.setSelection(imeBuffer, s, s);
            } else if (e < imeBuffer.length()) {
                int end = e + 1;
                if (end < imeBuffer.length() && Character.isLowSurrogate(imeBuffer.charAt(end))) {
                    end++;
                }
                imeBuffer.delete(e, end);
            }
            clearComposing();
        } else {
            int unicode = event.getUnicodeChar();
            if (unicode >= 0x20 && unicode != 0x7F) {
                String ch = new String(Character.toChars(unicode));
                replaceSelection(ch);
                clearComposing();
            }
        }
    }

    @Override
    public boolean onKeyDown(int keyCode, KeyEvent event) {
        // Never consume hardware volume keys: they belong to the system
        // volume UI/stream controller, not the chiib key event stream.
        if (isVolumeKey(keyCode)) {
            return super.onKeyDown(keyCode, event);
        }
        if (event != null) {
            updateMirrorForKey(event);
            notifySelection();
            nativeOnKeyEvent(keyCode, event.getAction(), event.getUnicodeChar());
            return true;
        }
        return super.onKeyDown(keyCode, event);
    }

    @Override
    protected void onFocusChanged(boolean gainFocus, int direction, Rect previouslyFocusedRect) {
        super.onFocusChanged(gainFocus, direction, previouslyFocusedRect);
        if (!gainFocus) {
            imeWanted = false;
            clearComposing();
        }
    }

    private static int utf8Length(String s) {
        int n = 0;
        for (int i = 0; i < s.length();) {
            int cp = s.codePointAt(i);
            i += Character.charCount(cp);
            n += cp < 0x80 ? 1 : cp < 0x800 ? 2 : cp < 0x10000 ? 3 : 4;
        }
        return n;
    }

    @Override
    public AccessibilityNodeProvider getAccessibilityNodeProvider() {
        if (a11yProvider == null) {
            a11yProvider = new ChiibA11yProvider();
        }
        return a11yProvider;
    }

    @Override
    protected boolean dispatchHoverEvent(MotionEvent event) {
        AccessibilityManager am = (AccessibilityManager) getContext().getSystemService(Context.ACCESSIBILITY_SERVICE);
        if (am == null || !am.isTouchExplorationEnabled()) {
            return super.dispatchHoverEvent(event);
        }
        int action = event.getActionMasked();
        if (action == MotionEvent.ACTION_HOVER_ENTER || action == MotionEvent.ACTION_HOVER_MOVE) {
            int hit = nativeA11yHitTest(event.getX(), event.getY());
            updateHoveredVirtualView(hit);
            return true;
        } else if (action == MotionEvent.ACTION_HOVER_EXIT) {
            updateHoveredVirtualView(AccessibilityNodeProvider.HOST_VIEW_ID);
            return true;
        }
        return super.dispatchHoverEvent(event);
    }

    private void updateHoveredVirtualView(int nextId) {
        if (hoveredVirtualId == nextId) {
            return;
        }
        int prevId = hoveredVirtualId;
        hoveredVirtualId = nextId;
        if (nextId != AccessibilityNodeProvider.HOST_VIEW_ID) {
            sendVirtualA11yEvent(nextId, AccessibilityEvent.TYPE_VIEW_HOVER_ENTER);
        }
        if (prevId != AccessibilityNodeProvider.HOST_VIEW_ID) {
            sendVirtualA11yEvent(prevId, AccessibilityEvent.TYPE_VIEW_HOVER_EXIT);
        }
    }

    private void sendVirtualA11yEvent(int virtualViewId, int eventType) {
        if (getParent() == null) {
            return;
        }
        AccessibilityEvent ev = AccessibilityEvent.obtain(eventType);
        ev.setPackageName(getContext().getPackageName());
        ev.setSource(this, virtualViewId);
        getParent().requestSendAccessibilityEvent(this, ev);
    }

    private final class ChiibA11yProvider extends AccessibilityNodeProvider {
        private int a11yFocusedId = AccessibilityNodeProvider.HOST_VIEW_ID;

        @Override
        public AccessibilityNodeInfo createAccessibilityNodeInfo(int virtualViewId) {
            if (virtualViewId == HOST_VIEW_ID) {
                AccessibilityNodeInfo info = AccessibilityNodeInfo.obtain(ChiibView.this);
                onInitializeAccessibilityNodeInfo(info);
                int[] roots = nativeA11yChildren(HOST_VIEW_ID);
                if (roots != null) {
                    for (int id : roots) {
                        info.addChild(ChiibView.this, id);
                    }
                }
                return info;
            }
            int[] meta = nativeA11yNodeMeta(virtualViewId);
            if (meta == null || meta.length < 7) {
                return null;
            }
            String[] strs = nativeA11yNodeStrings(virtualViewId);
            String label = (strs != null && strs.length > 0) ? strs[0] : null;
            String value = (strs != null && strs.length > 1) ? strs[1] : null;
            String desc  = (strs != null && strs.length > 2) ? strs[2] : null;

            int parentIdx = meta[0];
            int role      = meta[1];
            int states    = meta[2];
            int left      = meta[3];
            int top       = meta[4];
            int right     = meta[5];
            int bottom    = meta[6];

            boolean focused  = (states & (1 << 0)) != 0;
            boolean disabled = (states & (1 << 1)) != 0;
            boolean checked  = (states & (1 << 2)) != 0;
            boolean selected = (states & (1 << 4)) != 0;
            boolean readOnly = (states & (1 << 6)) != 0;

            AccessibilityNodeInfo info = AccessibilityNodeInfo.obtain(ChiibView.this, virtualViewId);
            info.setPackageName(getContext().getPackageName());
            info.setClassName(roleToClassName(role));
            info.setParent(ChiibView.this, parentIdx >= 0 ? parentIdx : HOST_VIEW_ID);
            info.setEnabled(!disabled);
            info.setFocusable(!disabled);
            info.setFocused(focused);
            info.setSelected(selected);
            info.setVisibleToUser(right > left && bottom > top);

            Rect parentRect = new Rect(left, top, right, bottom);
            info.setBoundsInParent(parentRect);
            int[] loc = new int[2];
            getLocationOnScreen(loc);
            info.setBoundsInScreen(new Rect(
                    left + loc[0], top + loc[1], right + loc[0], bottom + loc[1]));

            boolean editable = (role == 6 || role == 7); // Text_Input, Text_Area
            info.setEditable(editable && !readOnly);
            if (editable) {
                if (value != null) info.setText(value);
                if (label != null) info.setHintText(label);
                if (desc != null) info.setContentDescription(desc);
                if (!disabled && !readOnly) {
                    info.addAction(AccessibilityNodeInfo.ACTION_SET_TEXT);
                }
            } else {
                if (label != null && !label.isEmpty()) {
                    info.setText(label);
                } else if (value != null && !value.isEmpty()) {
                    info.setText(value);
                }
                if (desc != null && !desc.isEmpty()) {
                    info.setContentDescription(desc);
                }
            }

            boolean checkable = (role == 4 || role == 5); // Check_Box, Radio
            info.setCheckable(checkable);
            if (checkable) {
                info.setChecked(checked);
            }

            boolean clickable = !disabled && (role == 3 || role == 4 || role == 5
                    || role == 6 || role == 7 || role == 10 || role == 12
                    || role == 16 || role == 21);
            info.setClickable(clickable);
            if (clickable) {
                info.addAction(AccessibilityNodeInfo.ACTION_CLICK);
            }

            boolean scrollable = !disabled && (role == 9 || role == 18 || role == 19 || role == 20);
            info.setScrollable(scrollable);
            if (scrollable) {
                info.addAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD);
                info.addAction(AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD);
            }

            if (a11yFocusedId == virtualViewId) {
                info.setAccessibilityFocused(true);
                info.addAction(AccessibilityNodeInfo.ACTION_CLEAR_ACCESSIBILITY_FOCUS);
            } else {
                info.setAccessibilityFocused(false);
                info.addAction(AccessibilityNodeInfo.ACTION_ACCESSIBILITY_FOCUS);
            }

            int[] kids = nativeA11yChildren(virtualViewId);
            if (kids != null) {
                for (int cid : kids) {
                    info.addChild(ChiibView.this, cid);
                }
            }
            return info;
        }

        @Override
        public boolean performAction(int virtualViewId, int action, Bundle arguments) {
            if (virtualViewId == HOST_VIEW_ID) {
                return ChiibView.this.performAccessibilityAction(action, arguments);
            }
            if (action == AccessibilityNodeInfo.ACTION_ACCESSIBILITY_FOCUS) {
                if (a11yFocusedId != virtualViewId) {
                    a11yFocusedId = virtualViewId;
                    sendVirtualA11yEvent(virtualViewId, AccessibilityEvent.TYPE_VIEW_ACCESSIBILITY_FOCUSED);
                    return true;
                }
                return false;
            }
            if (action == AccessibilityNodeInfo.ACTION_CLEAR_ACCESSIBILITY_FOCUS) {
                if (a11yFocusedId == virtualViewId) {
                    a11yFocusedId = HOST_VIEW_ID;
                    sendVirtualA11yEvent(virtualViewId, AccessibilityEvent.TYPE_VIEW_ACCESSIBILITY_FOCUS_CLEARED);
                    return true;
                }
                return false;
            }
            String arg = null;
            if (action == AccessibilityNodeInfo.ACTION_SET_TEXT && arguments != null) {
                CharSequence cs = arguments.getCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE);
                if (cs != null) arg = cs.toString();
            }
            boolean ok = nativeA11yPerformAction(virtualViewId, action, arg);
            if (ok && action == AccessibilityNodeInfo.ACTION_CLICK) {
                sendVirtualA11yEvent(virtualViewId, AccessibilityEvent.TYPE_VIEW_CLICKED);
            }
            return ok;
        }

        private String roleToClassName(int role) {
            switch (role) {
                case 3:  return "android.widget.Button";
                case 4:  return "android.widget.CheckBox";
                case 5:  return "android.widget.RadioButton";
                case 6:
                case 7:  return "android.widget.EditText";
                case 8:  return "android.widget.TextView";
                case 9:  return "android.widget.ListView";
                case 14: return "android.widget.SeekBar";
                case 15: return "android.widget.ProgressBar";
                case 20: return "android.widget.ScrollView";
                default: return "android.view.View";
            }
        }
    }
}
