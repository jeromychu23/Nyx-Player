package com.nyx.launcher;

import android.app.Activity;
import android.content.ActivityNotFoundException;
import android.content.Intent;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.content.pm.ResolveInfo;
import android.graphics.Color;
import android.graphics.drawable.Drawable;
import android.os.Bundle;
import android.provider.Settings;
import android.view.Gravity;
import android.view.View;
import android.view.Window;
import android.view.WindowInsetsController;
import android.widget.FrameLayout;
import android.widget.GridLayout;
import android.widget.ImageView;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;

public final class HomeActivity extends Activity {
    private static final PinnedApp[] PINNED_APPS = {
        new PinnedApp("com.android.vending", "Google Play", false, null),
        new PinnedApp("com.android.chrome", "Chrome", false, null),
        new PinnedApp("com.android.settings", "Settings", true, Settings.ACTION_SETTINGS),
    };
    private static final int GRID_LEFT_DP = 75;
    private static final int GRID_TOP_DP = 66;
    private static final int GRID_RIGHT_DP = 40;
    private static final int GRID_BOTTOM_DP = 36;
    private static final int TILE_WIDTH_DP = 112;
    private static final int TILE_HEIGHT_DP = 112;
    private static final int ICON_SIZE_DP = 52;

    private GridLayout appGrid;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        setContentView(createDesktop());
        configureSystemBars();
    }

    @Override
    protected void onResume() {
        super.onResume();
        refreshApps();
    }

    private void configureSystemBars() {
        Window window = getWindow();
        window.setStatusBarColor(Color.TRANSPARENT);
        window.setNavigationBarColor(Color.TRANSPARENT);
        window.setNavigationBarDividerColor(Color.TRANSPARENT);
        window.setDecorFitsSystemWindows(false);

        WindowInsetsController controller = window.getInsetsController();
        if (controller != null) {
            controller.setSystemBarsAppearance(
                    0,
                    WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS
                            | WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS);
        }
    }

    private View createDesktop() {
        FrameLayout root = new FrameLayout(this);

        ImageView wallpaper = new ImageView(this);
        wallpaper.setImageResource(com.nyx.launcher.R.drawable.wallpaper);
        wallpaper.setScaleType(ImageView.ScaleType.CENTER_CROP);
        wallpaper.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        root.addView(wallpaper, new FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT));

        ScrollView scrollView = new ScrollView(this);
        scrollView.setClipToPadding(false);
        scrollView.setFillViewport(true);
        scrollView.setOverScrollMode(View.OVER_SCROLL_IF_CONTENT_SCROLLS);
        scrollView.setPadding(dp(GRID_LEFT_DP), dp(GRID_TOP_DP),
                dp(GRID_RIGHT_DP), dp(GRID_BOTTOM_DP));

        appGrid = new GridLayout(this);
        appGrid.setAlignmentMode(GridLayout.ALIGN_BOUNDS);
        appGrid.setColumnOrderPreserved(true);
        appGrid.setOrientation(GridLayout.HORIZONTAL);
        scrollView.addView(appGrid, new ScrollView.LayoutParams(
                ScrollView.LayoutParams.MATCH_PARENT,
                ScrollView.LayoutParams.WRAP_CONTENT));

        scrollView.addOnLayoutChangeListener((view, left, top, right, bottom,
                oldLeft, oldTop, oldRight, oldBottom) -> updateColumnCount(right - left));
        root.addView(scrollView, new FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT));
        return root;
    }

    private void updateColumnCount(int scrollWidth) {
        int usableWidth = scrollWidth - dp(GRID_LEFT_DP + GRID_RIGHT_DP);
        int columns = Math.max(1, usableWidth / dp(TILE_WIDTH_DP));
        int previous = appGrid.getColumnCount();
        if (previous == columns) return;
        // GridLayout validates old child spans before shrinking the column count.
        if (previous > columns) appGrid.removeAllViews();
        appGrid.setColumnCount(columns);
        if (previous > columns) refreshApps();
    }

    private void refreshApps() {
        if (appGrid == null) {
            return;
        }
        appGrid.removeAllViews();
        for (PinnedApp entry : PINNED_APPS) {
            addPinnedTile(entry);
        }
        for (LaunchableApp app : findUserApps()) {
            addTile(app.label, app.icon, app.packageName, app.launchIntent);
        }
    }

    private void addPinnedTile(PinnedApp entry) {
        PackageManager packageManager = getPackageManager();
        Intent launchIntent = packageManager.getLaunchIntentForPackage(entry.packageName);
        ResolveInfo resolved = null;
        if (launchIntent == null) {
            if (entry.fallbackAction == null) {
                return;
            }
            launchIntent = new Intent(entry.fallbackAction);
            resolved = packageManager.resolveActivity(launchIntent, 0);
            if (resolved == null) {
                return;
            }
        }
        Drawable icon = loadPinnedIcon(packageManager, entry.packageName, resolved);
        if (icon == null) {
            return;
        }
        String label = loadPinnedLabel(packageManager, entry, resolved);
        addTile(label, icon, entry.packageName, launchIntent);
    }

    private Drawable loadPinnedIcon(
            PackageManager packageManager, String packageName, ResolveInfo resolved) {
        try {
            return packageManager.getApplicationIcon(packageName);
        } catch (PackageManager.NameNotFoundException exception) {
            return resolved != null ? resolved.loadIcon(packageManager) : null;
        }
    }

    private String loadPinnedLabel(
            PackageManager packageManager, PinnedApp entry, ResolveInfo resolved) {
        if (!entry.useSystemLabel) {
            return entry.fallbackLabel;
        }
        try {
            ApplicationInfo appInfo = packageManager.getApplicationInfo(entry.packageName, 0);
            CharSequence appLabel = packageManager.getApplicationLabel(appInfo);
            if (appLabel != null) {
                String trimmed = appLabel.toString().trim();
                if (!trimmed.isEmpty()) {
                    return trimmed;
                }
            }
        } catch (PackageManager.NameNotFoundException ignored) {
        }
        if (resolved != null) {
            CharSequence resolvedLabel = resolved.loadLabel(packageManager);
            if (resolvedLabel != null) {
                String trimmed = resolvedLabel.toString().trim();
                if (!trimmed.isEmpty()) {
                    return trimmed;
                }
            }
        }
        return entry.fallbackLabel;
    }

    private static boolean isPinnedPackage(String packageName) {
        for (PinnedApp entry : PINNED_APPS) {
            if (entry.packageName.equals(packageName)) {
                return true;
            }
        }
        return false;
    }

    private List<LaunchableApp> findUserApps() {
        PackageManager packageManager = getPackageManager();
        Intent launcherIntent = new Intent(Intent.ACTION_MAIN);
        launcherIntent.addCategory(Intent.CATEGORY_LAUNCHER);
        List<ResolveInfo> candidates = packageManager.queryIntentActivities(launcherIntent, 0);
        List<LaunchableApp> apps = new ArrayList<>();
        Set<String> seenPackages = new HashSet<>();

        for (ResolveInfo candidate : candidates) {
            if (candidate.activityInfo == null || candidate.activityInfo.applicationInfo == null) {
                continue;
            }
            ApplicationInfo applicationInfo = candidate.activityInfo.applicationInfo;
            String packageName = applicationInfo.packageName;
            if (getPackageName().equals(packageName)
                    || isPinnedPackage(packageName)
                    || (applicationInfo.flags & ApplicationInfo.FLAG_SYSTEM) != 0
                    || !seenPackages.add(packageName)) {
                continue;
            }

            Intent launchIntent = packageManager.getLaunchIntentForPackage(packageName);
            if (launchIntent == null) {
                launchIntent = new Intent(Intent.ACTION_MAIN)
                        .addCategory(Intent.CATEGORY_LAUNCHER)
                        .setClassName(packageName, candidate.activityInfo.name);
            }
            apps.add(new LaunchableApp(
                    packageName,
                    candidate.loadLabel(packageManager).toString(),
                    candidate.loadIcon(packageManager),
                    launchIntent));
        }

        Collections.sort(apps, Comparator.comparing(
                app -> app.label.toLowerCase(Locale.ROOT)));
        return apps;
    }

    private void addTile(String label, Drawable icon, String packageName, Intent launchIntent) {
        FrameLayout tile = new FrameLayout(this);
        tile.setClickable(true);
        tile.setFocusable(true);
        tile.setContentDescription(label);
        tile.setBackgroundResource(android.R.drawable.list_selector_background);
        tile.setOnClickListener(view -> launchApp(label, packageName, launchIntent));

        ImageView iconView = new ImageView(this);
        iconView.setImageDrawable(icon);
        iconView.setScaleType(ImageView.ScaleType.FIT_CENTER);
        FrameLayout.LayoutParams iconParams = new FrameLayout.LayoutParams(
                dp(ICON_SIZE_DP), dp(ICON_SIZE_DP), Gravity.TOP | Gravity.CENTER_HORIZONTAL);
        iconParams.topMargin = dp(4);
        tile.addView(iconView, iconParams);

        TextView labelView = new TextView(this);
        labelView.setText(label);
        labelView.setTextColor(Color.WHITE);
        labelView.setTextSize(12);
        labelView.setGravity(Gravity.TOP | Gravity.CENTER_HORIZONTAL);
        labelView.setMaxLines(2);
        labelView.setShadowLayer(dp(1), 0, dp(1), 0xCC000000);
        FrameLayout.LayoutParams labelParams = new FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.TOP);
        labelParams.topMargin = dp(62);
        labelParams.leftMargin = dp(4);
        labelParams.rightMargin = dp(4);
        tile.addView(labelView, labelParams);

        GridLayout.LayoutParams tileParams = new GridLayout.LayoutParams();
        tileParams.width = dp(TILE_WIDTH_DP);
        tileParams.height = dp(TILE_HEIGHT_DP);
        appGrid.addView(tile, tileParams);
    }

    private void launchApp(String label, String packageName, Intent originalIntent) {
        if (originalIntent == null) {
            Toast.makeText(this, label + " is not installed", Toast.LENGTH_SHORT).show();
            return;
        }
        Intent intent = new Intent(originalIntent)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED);
        try {
            startActivity(intent);
        } catch (ActivityNotFoundException | SecurityException exception) {
            Toast.makeText(this, "Unable to open " + label, Toast.LENGTH_SHORT).show();
        } catch (RuntimeException exception) {
            Toast.makeText(this, "Unable to open " + packageName, Toast.LENGTH_SHORT).show();
        }
    }

    private int dp(int value) {
        return Math.round(value * getResources().getDisplayMetrics().density);
    }

    private static final class PinnedApp {
        private final String packageName;
        private final String fallbackLabel;
        private final boolean useSystemLabel;
        private final String fallbackAction;

        private PinnedApp(
                String packageName,
                String fallbackLabel,
                boolean useSystemLabel,
                String fallbackAction) {
            this.packageName = packageName;
            this.fallbackLabel = fallbackLabel;
            this.useSystemLabel = useSystemLabel;
            this.fallbackAction = fallbackAction;
        }
    }

    private static final class LaunchableApp {
        private final String packageName;
        private final String label;
        private final Drawable icon;
        private final Intent launchIntent;

        private LaunchableApp(String packageName, String label, Drawable icon, Intent launchIntent) {
            this.packageName = packageName;
            this.label = label;
            this.icon = icon;
            this.launchIntent = launchIntent;
        }
    }
}
