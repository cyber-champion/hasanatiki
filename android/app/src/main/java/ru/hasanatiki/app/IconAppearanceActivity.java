package ru.hasanatiki.app;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.ComponentName;
import android.content.Context;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.widget.Toast;
import java.util.ArrayList;
import java.util.List;

public final class IconAppearanceActivity extends Activity {
    private enum Choice {
        DEFAULT("default", "LauncherDefault", "Сабур и Асаль", R.mipmap.ic_launcher),
        NIGHT("night", "LauncherNight", "Полумесяц", R.mipmap.ic_night),
        BOOK("book", "LauncherBook", "Книга", R.mipmap.ic_book),
        PATTERN("pattern", "LauncherPattern", "Орнамент", R.mipmap.ic_pattern),
        ASAL("asal", "LauncherAsal", "Асаль", R.mipmap.ic_asal),
        SABUR("sabur", "LauncherSabur", "Сабур", R.mipmap.ic_sabur),
        DUO("duo", "LauncherDuo", "Сабур и Асаль в сказке", R.mipmap.ic_duo),
        HONEY("honey", "LauncherHoney", "Соты Асаль", R.mipmap.ic_honey),
        DESERT("desert", "LauncherDesert", "Сабур в пустыне", R.mipmap.ic_desert),
        GARDEN("garden", "LauncherGarden", "Асаль в саду", R.mipmap.ic_garden),
        STAR("star", "LauncherStar", "Звезда Хасанатиков", R.mipmap.ic_star),
        BADGE("badge", "LauncherBadge", "Значок Сабура", R.mipmap.ic_badge);

        final String key;
        final String alias;
        final String label;
        final int icon;

        Choice(String key, String alias, String label, int icon) {
            this.key = key;
            this.alias = alias;
            this.label = label;
            this.icon = icon;
        }
    }

    @Override
    protected void onCreate(Bundle savedState) {
        super.onCreate(savedState);
        Uri uri = getIntent().getData();
        if (uri == null || !"hasanatiki".equals(uri.getScheme()) || !"icon".equals(uri.getHost())
                || uri.getPathSegments().size() != 1) {
            finish();
            return;
        }
        String key = uri.getPathSegments().get(0);
        for (Choice choice : Choice.values()) {
            if (choice.key.equals(key)) {
                showChoice(choice, uri.getQueryParameter("route"));
                return;
            }
        }
        finish();
    }

    private void showChoice(Choice choice, String route) {
        // Менять значок можно только из диалога, даже если ссылку открыла другая программа.
        new AlertDialog.Builder(this)
                .setTitle(choice.label)
                .setIcon(choice.icon)
                .setMessage("Поставить этот значок «Хасанатиков» на экран телефона?")
                .setPositiveButton("Поставить", (dialog, which) -> applyChoice(choice, route))
                .setNegativeButton("Отмена", (dialog, which) -> finish())
                .setOnCancelListener(dialog -> finish())
                .show();
    }

    private void applyChoice(Choice selected, String route) {
        PackageManager packages = getPackageManager();
        int flags = PackageManager.DONT_KILL_APP;
        try {
            if (Build.VERSION.SDK_INT >= 33) {
                List<PackageManager.ComponentEnabledSetting> updates = new ArrayList<>();
                for (Choice choice : Choice.values()) {
                    int state = choice == selected ? PackageManager.COMPONENT_ENABLED_STATE_ENABLED
                            : PackageManager.COMPONENT_ENABLED_STATE_DISABLED;
                    updates.add(new PackageManager.ComponentEnabledSetting(component(this, choice), state, flags));
                }
                packages.setComponentEnabledSettings(updates);
            } else {
                // Сначала включаем новый значок, чтобы в списке приложений всегда оставался вход.
                packages.setComponentEnabledSetting(component(this, selected), PackageManager.COMPONENT_ENABLED_STATE_ENABLED, flags);
                for (Choice choice : Choice.values()) {
                    if (choice != selected)
                        packages.setComponentEnabledSetting(component(this, choice), PackageManager.COMPONENT_ENABLED_STATE_DISABLED, flags);
                }
            }
            Toast.makeText(this, "Значок выбран", Toast.LENGTH_SHORT).show();
            IconLaunchActivity.open(this, selected.key, route, true);
        } catch (IllegalArgumentException | SecurityException error) {
            Toast.makeText(this, "Не удалось сменить значок", Toast.LENGTH_SHORT).show();
        }
        finish();
    }

    static String selectedIcon(Context context) {
        PackageManager packages = context.getPackageManager();
        for (Choice choice : Choice.values()) {
            if (packages.getComponentEnabledSetting(component(context, choice))
                    == PackageManager.COMPONENT_ENABLED_STATE_ENABLED) {
                return choice.key;
            }
        }
        return Choice.DEFAULT.key;
    }

    private static ComponentName component(Context context, Choice choice) {
        return new ComponentName(context, context.getPackageName() + "." + choice.alias);
    }
}
