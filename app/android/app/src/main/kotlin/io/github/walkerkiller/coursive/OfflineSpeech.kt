package io.github.walkerkiller.coursive

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

// Initialize lazily and only use an installed voice which declares offline support.
class OfflineSpeech(private val context: Context, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "coursive/speech")
    private val main = Handler(Looper.getMainLooper())
    private var engine: TextToSpeech? = null
    private var request: MethodChannel.Result? = null
    private var generation = 0

    init {
        channel.setMethodCallHandler { call, reply ->
            val text = call.argument<String>("text")
            if (call.method != "speak" || text.isNullOrBlank() || text.length > 1000) {
                reply.success(false)
                return@setMethodCallHandler
            }
            stop()
            val ticket = (++generation).toString()
            request = reply
            val language = call.argument<String>("language").orEmpty()
            val locale = if (language.isEmpty()) Locale.getDefault() else Locale.forLanguageTag(language)
            fun finish(id: String?, ok: Boolean) {
                main.post { if (id == generation.toString()) stop(ok) }
            }
            main.postDelayed({ finish(ticket, false) }, 60000)
            engine = TextToSpeech(context.applicationContext) { status ->
                main.post {
                    if (ticket != generation.toString()) return@post
                    val e = engine
                    if (status != TextToSpeech.SUCCESS || e == null) {
                        stop()
                        return@post
                    }
                    val voice = e.voices.orEmpty().filter {
                        !it.isNetworkConnectionRequired && it.locale.language == locale.language &&
                            "notInstalled" !in it.features.orEmpty()
                    }.maxByOrNull { if (it.locale == locale) 1 else 0 }
                    if (voice == null || e.setVoice(voice) != TextToSpeech.SUCCESS) {
                        stop()
                        return@post
                    }
                    e.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                        override fun onStart(id: String?) {}
                        override fun onDone(id: String?) = finish(id, true)
                        @Deprecated("Legacy TTS error")
                        override fun onError(id: String?) = finish(id, false)
                    })
                    if (e.speak(text, TextToSpeech.QUEUE_FLUSH, null, ticket) != TextToSpeech.SUCCESS) stop()
                }
            }
        }
    }

    private fun stop(ok: Boolean = false) {
        generation++
        engine?.stop()
        engine?.shutdown()
        engine = null
        request?.success(ok)
        request = null
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        stop()
    }
}
