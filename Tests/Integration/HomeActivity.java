package com.nyx.launcher;

import android.app.Activity;
import android.graphics.Canvas;
import android.os.Bundle;
import android.view.View;
import android.view.MotionEvent;
import android.util.Log;

// QA launcher only: change the full screen on every guest VSync without injecting input.
public final class HomeActivity extends Activity {
    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        setContentView(new View(this) {
            private int frame;
            private float pinchSpan;

            // Keymap QA: score a northward drag and two simultaneous skill hits.
            @Override public boolean onTouchEvent(MotionEvent event) {
                int n = event.getPointerCount(), action = event.getActionMasked();
                float w = getResources().getDisplayMetrics().widthPixels;
                float h = getResources().getDisplayMetrics().heightPixels;
                boolean north = false, first = false, second = false;
                for (int i = 0; i < n; i++) {
                    float x = event.getRawX(i) / w, y = event.getRawY(i) / h;
                    north |= Math.abs(x - .16) < .01 && Math.abs(y - (.74 - .10 * Math.min(w, h) / h)) < .01;
                    first |= Math.abs(x - .86) < .01 && Math.abs(y - .78) < .01;
                    second |= Math.abs(x - .76) < .01 && Math.abs(y - .80) < .01;
                }
                if (n == 3 && action == MotionEvent.ACTION_POINTER_DOWN && north && first && second)
                    Log.i("NyxInput", w > h ? "landscape hit" : "portrait hit");
                if (n == 2 && Math.abs(event.getRawY(0) - h / 2) < h * .02 &&
                        Math.abs(event.getRawY(1) - h / 2) < h * .02) {
                    float span = Math.abs(event.getRawX(1) - event.getRawX(0));
                    if (action == MotionEvent.ACTION_POINTER_DOWN) pinchSpan = span;
                    if (action == MotionEvent.ACTION_MOVE && pinchSpan > 0) {
                        if (span > pinchSpan * 1.3) Log.i("NyxInput", "expanded");
                        if (span < pinchSpan * .7) Log.i("NyxInput", "contracted");
                    }
                    if (action == MotionEvent.ACTION_POINTER_UP) pinchSpan = 0;
                }
                if (action == MotionEvent.ACTION_UP) Log.i("NyxInput", "released");
                return true;
            }

            @Override protected void onDraw(Canvas canvas) {
                int phase = ++frame % 256;
                canvas.drawRGB(phase, 128, 255 - phase);
                postInvalidateOnAnimation();
            }
        });
    }
}
