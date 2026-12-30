package app.livecaster

import android.content.pm.ActivityInfo
import android.graphics.Color
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import app.livecaster.core.scene.Orientation
import app.livecaster.ui.AppRoot
import app.livecaster.ui.AppViewModel
import app.livecaster.ui.LiveCasterTheme
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    private val model: AppViewModel by viewModels {
        viewModelFactory { initializer { AppViewModel((application as LiveCasterApp).graph) } }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge(SystemBarStyle.dark(Color.TRANSPARENT), SystemBarStyle.dark(Color.TRANSPARENT))
        lifecycleScope.launch {
            // 画面の向きは、端末の傾きではなく、選んだ配信の向きに合わせる（歩きながらでも勝手に回らないように）。
            model.settings.filterNotNull().map { it.orientation }.distinctUntilChanged().collect {
                requestedOrientation = when (it) {
                    Orientation.PORTRAIT -> ActivityInfo.SCREEN_ORIENTATION_USER_PORTRAIT
                    Orientation.LANDSCAPE -> ActivityInfo.SCREEN_ORIENTATION_USER_LANDSCAPE
                }
            }
        }
        lifecycleScope.launch {
            model.status.map { it.isOnAir }.distinctUntilChanged().collect { onAir ->
                val keepOn = WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                if (onAir) window.addFlags(keepOn) else window.clearFlags(keepOn)
            }
        }
        setContent {
            LiveCasterTheme {
                AppRoot(model)
            }
        }
    }
}
