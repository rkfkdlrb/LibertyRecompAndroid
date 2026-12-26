package com.libertyrecomp;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;

/**
 * Starts the game at once, without showing the launcher. For front ends
 * such as ES-DE: launch com.libertyrecomp/.PlayActivity and the launcher
 * presses Play by itself (the same as "--ez play true").
 */
public class PlayActivity extends Activity {
    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        Intent intent = new Intent(this, LauncherActivity.class);
        intent.putExtra("play", true);
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_CLEAR_TOP);
        startActivity(intent);
        finish();
    }
}
