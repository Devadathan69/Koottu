package `in`.koottu.koottu

import android.content.Intent
import android.os.Bundle
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.Locale
import java.util.UUID

class MainActivity : FlutterActivity() {
    private var tts: TextToSpeech? = null
    private var ready = false
    private var pending: MethodChannel.Result? = null
    private var utterance: String? = null

    private fun invitation(source: Intent): String? {
        if (source.action != Intent.ACTION_VIEW) return null
        return InvitationLink.route(
            source.dataString,
            getString(R.string.koottu_invite_host),
            getString(R.string.koottu_alternate_invite_host)
        )
    }

    override fun getInitialRoute(): String = invitation(intent) ?: "/"

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        val route = invitation(intent) ?: return
        setIntent(intent)
        flutterEngine?.navigationChannel?.pushRouteInformation(route)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        tts = TextToSpeech(this) { status -> ready = status == TextToSpeech.SUCCESS }
        tts?.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(id: String?) {}
            override fun onDone(id: String?) { finishSpeech(id, true) }
            @Deprecated("Required callback")
            override fun onError(id: String?) { finishSpeech(id, false) }
        })
    }

    private fun finishSpeech(id: String?, done: Boolean) {
        runOnUiThread {
            if (id == utterance) {
                pending?.success(done)
                pending = null
                utterance = null
            }
        }
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        MethodChannel(engine.dartExecutor.binaryMessenger, "in.koottu/device_voice").setMethodCallHandler { call, result ->
            when (call.method) {
                "stop" -> {
                    tts?.stop()
                    finishSpeech(utterance, true)
                    result.success(null)
                }
                "speak" -> {
                    val lang = call.argument<String>("language")
                    val text = call.argument<String>("text") ?: ""
                    val voice = tts?.voices?.firstOrNull { it.locale.language == lang && !it.isNetworkConnectionRequired }
                    if (!ready || voice == null || text.isBlank()) {
                        result.success(false)
                    } else {
                        pending?.success(false)
                        pending = result
                        utterance = UUID.randomUUID().toString()
                        tts?.voice = voice
                        if (tts?.speak(text, TextToSpeech.QUEUE_FLUSH, null, utterance) == TextToSpeech.ERROR) {
                            finishSpeech(utterance, false)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        tts?.stop()
        tts?.shutdown()
        super.onDestroy()
    }
}

