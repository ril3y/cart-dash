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
 * - `speak {lines}`: speaks the lines in order, replacing anything it was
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
    private val waiting = mutableListOf<MethodChannel.Result>()
    private var focus: AudioFocusRequest? = null

    private val speechAttributes = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_ASSISTANCE_NAVIGATION_GUIDANCE)
        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
        .build()

    init {
        MethodChannel(messenger, "cartdash/speech").setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "available" -> whenReady(result)
            "speak" -> {
                val lines = call.argument<List<String>>("lines") ?: emptyList()
                result.success(speak(lines))
            }
            "stop" -> {
                tts?.stop()
                release()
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
                val engine = tts
                val ok = status == TextToSpeech.SUCCESS && engine != null &&
                    engine.isLanguageAvailable(Locale.US) >= TextToSpeech.LANG_AVAILABLE
                if (ok) {
                    engine!!.language = Locale.US
                    engine.setAudioAttributes(speechAttributes)
                    engine.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                        override fun onStart(id: String?) {}
                        override fun onDone(id: String?) {
                            if (id == LAST) main.post { release() }
                        }
                        @Deprecated("Deprecated in Java")
                        override fun onError(id: String?) {
                            main.post { release() }
                        }
                    })
                }
                ready = ok
                waiting.forEach { it.success(ok) }
                waiting.clear()
            }
        }
    }

    private fun speak(lines: List<String>): Boolean {
        val engine = tts ?: return false
        if (ready != true || lines.isEmpty()) return false
        duck()
        lines.forEachIndexed { i, line ->
            val mode = if (i == 0) TextToSpeech.QUEUE_FLUSH else TextToSpeech.QUEUE_ADD
            engine.speak(line, mode, null, if (i == lines.lastIndex) LAST else "line$i")
        }
        return true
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

    private fun chime() {
        try {
            val tone = ToneGenerator(AudioManager.STREAM_NOTIFICATION, 70)
            tone.startTone(ToneGenerator.TONE_PROP_ACK, 260)
            main.postDelayed({ tone.release() }, 600)
        } catch (e: RuntimeException) {
            // No tone generator on this unit: the chime simply does not play.
        }
    }

    private companion object {
        const val LAST = "last"
    }
}
