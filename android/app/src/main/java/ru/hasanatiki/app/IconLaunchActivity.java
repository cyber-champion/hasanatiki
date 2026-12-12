package ru.hasanatiki.app;

import android.app.Activity;
import android.content.Intent;
import android.net.Uri;
import android.os.Bundle;
import com.google.androidbrowserhelper.trusted.LauncherActivity;

public final class IconLaunchActivity extends Activity {
    @Override
    protected void onCreate(Bundle savedState) {
        super.onCreate(savedState);
        open(this, IconAppearanceActivity.selectedIcon(this), null, false);
        finish();
    }

    static void open(Activity activity, String icon, String route, boolean showCatalog) {
        Uri.Builder url = Uri.parse(activity.getString(R.string.launch_url)).buildUpon()
                .appendQueryParameter("apk-icon", icon);
        if (showCatalog) url.appendQueryParameter("apk-icon-catalog", "1");
        if (route != null && route.length() <= 500 && route.startsWith("/") && !route.startsWith("//")) {
            url.encodedFragment(route);
        }
        activity.startActivity(new Intent(activity, LauncherActivity.class)
                .setAction(Intent.ACTION_VIEW)
                .setData(url.build()));
    }
}
