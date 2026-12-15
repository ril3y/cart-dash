package com.ril3y.cartdash.cart_dash

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.ToneGenerator
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

/**
 * `cartdash/speech`: the Messages app's Hear and its DM chime
 * (docs/specs/2026-10-27-messages-app.md §6.2, §7.2).
 *
 * - `available`: true once the TextToSpeech engine has started and has an
 *   English voice (the K706 ships Google TTS; whether its offline voice is
 *   installed is checked here, not assumed). Hear is hidden while false.
 * - `speak {line}`: speaks one utterance, replacing anything it was
 *   saying, with transient ducking audio focus so the music dips.
 * - `stop`: stops speaking.
 * - `chime`: a short two-tone on the notification stream.
 */
class SpeechChannel(context: Context, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler {

    private val app = context.applicationContext
    private val audio = app.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val main = Handler(Looper.getMainLooper())
    private var tts: TextToSpeech? = null
    private var ready: Boolean? = null
    private var disposed = false
    private val channel = MethodChannel(messenger, "cartdash/speech")
    private val waiting = mutableListOf<MethodChannel.Result>()
    private var sequence = 0L
    private var pending: Pair<String, MethodChannel.Result>? = null
    private var focus: AudioFocusRequest? = null

    private val speechAttributes = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_ASSISTANCE_NAVIGATION_GUIDANCE)
        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
        .build()

    init {
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "available" -> whenReady(result)
            "speak" -> {
                speak(call.argument<String>("line"), result)
            }
            "stop" -> {
                cancelSpeech()
                result.success(true)
            }
            "chime" -> {
                chime()
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun whenReady(result: MethodChannel.Result) {
        ready?.let { result.success(it); return }
        waiting.add(result)
        if (tts != null) return
        tts = TextToSpeech(app) { status ->
            main.post {
                if (disposed) return@post
                val engine = tts
                val ok = status == TextToSpeech.SUCCESS && engine != null &&
                    engine.isLanguageAvailable(Locale.US) >= TextToSpeech.LANG_AVAILABLE
                if (ok) {
                    engine!!.language = Locale.US
                    engine.setAudioAttributes(speechAttributes)
                    engine.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                        override fun onStart(id: String?) {}
                        override fun onDone(id: String?) {
                            main.post { finish(id, true) }
                        }
                        override fun onStop(id: String?, interrupted: Boolean) {
                            main.post { finish(id, false) }
                        }
                        @Deprecated("Deprecated in Java")
                        override fun onError(id: String?) {
                            main.post { finish(id, false) }
                        }
                    })
                }
                ready = ok
                waiting.forEach { it.success(ok) }
                waiting.clear()
            }
        }
    }

    private fun finish(id: String?, played: Boolean) {
        val current = pending ?: return
        if (id != current.first) return
        pending = null
        release()
        current.second.success(played)
    }

    private fun cancelSpeech() {
        val id = pending?.first ?: return
        tts?.stop()
        finish(id, false)
    }

    private fun speak(line: String?, result: MethodChannel.Result) {
        cancelSpeech()
        val engine = tts
        if (ready != true || engine == null || line.isNullOrEmpty()) {
            result.success(false)
            return
        }
        val id = "message-${++sequence}"
        pending = id to result
        try {
            duck()
            if (engine.speak(line, TextToSpeech.QUEUE_FLUSH, null, id) != TextToSpeech.SUCCESS) {
                finish(id, false)
            }
        } catch (e: RuntimeException) {
            finish(id, false)
        }
    }

    private fun duck() {
        val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
            .setAudioAttributes(speechAttributes)
            .build()
        focus = req
        audio.requestAudioFocus(req)
    }

    private fun release() {
        focus?.let { audio.abandonAudioFocusRequest(it) }
        focus = null
    }

    fun dispose() {
        disposed = true
        channel.setMethodCallHandler(null)
        cancelSpeech()
        waiting.forEach { it.success(false) }
        waiting.clear()
        tts?.shutdown()
        tts = null
    }

    private fun chime() {
        try {
            val tone = ToneGenerator(AudioManager.STREAM_NOTIFICATION, 70)
            tone.startTone(ToneGenerator.TONE_PROP_ACK, 260)
            main.postDelayed({ tone.release() }, 600)
        } catch (e: RuntimeException) {
            // No tone generator on this unit: the chime simply does not play.
        }
    }

}
