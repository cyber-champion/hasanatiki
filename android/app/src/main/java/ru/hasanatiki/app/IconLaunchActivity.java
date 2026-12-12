package ru.hasanatiki.app;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;
import com.google.androidbrowserhelper.trusted.LauncherActivity;

public final class IconLaunchActivity extends Activity {
    @Override
    protected void onCreate(Bundle savedState) {
        super.onCreate(savedState);
        // Ярлык открывает основной TWA-компонент, в котором объявлены настройки сайта.
        startActivity(new Intent(this, LauncherActivity.class).setAction(Intent.ACTION_MAIN));
        finish();
    }
}
