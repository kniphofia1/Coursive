package io.github.walkerkiller.coursive

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Handler
import android.os.Looper
import android.view.View.MeasureSpec
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream

/** A single ephemeral, network-disabled surface. Never expose native JS interfaces. */
@SuppressLint("SetJavaScriptEnabled")
internal fun registerCovers(context: Context, messenger: BinaryMessenger) {
    MethodChannel(messenger, "coursive/widget-cover").setMethodCallHandler { call, result ->
        val width = call.argument<Int>("width") ?: 0
        val page = call.argument<String>("page")
        if (call.method != "capture" || page == null || width !in 280..1280) {
            result.success(null)
            return@setMethodCallHandler
        }
        val view = try { WebView(context) } catch (_: Exception) {
            result.success(null)
            return@setMethodCallHandler
        }
        val main = Handler(Looper.getMainLooper())
        val density = context.resources.displayMetrics.density
        val w = (width * density).toInt()
        var done = false
        fun finish(png: ByteArray?) {
            if (done) return
            done = true
            main.removeCallbacksAndMessages(null)
            view.stopLoading()
            view.destroy()
            result.success(png)
        }
        fun layout(height: Int) {
            view.measure(MeasureSpec.makeMeasureSpec(w, MeasureSpec.EXACTLY),
                MeasureSpec.makeMeasureSpec(height, MeasureSpec.EXACTLY))
            view.layout(0, 0, w, height)
        }
        main.postDelayed({ finish(null) }, 5000)
        with(view.settings) {
            allowFileAccess = false
            allowContentAccess = false
            blockNetworkLoads = true
            javaScriptCanOpenWindowsAutomatically = false
            javaScriptEnabled = true
        }
        view.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(v: WebView, request: WebResourceRequest) =
                request.url.scheme != "about"
            override fun onPageFinished(v: WebView, url: String) {
                if (done) return
                main.postDelayed({
                    if (!done) v.evaluateJavascript("document.querySelector('iframe').offsetHeight") { value ->
                        if (!done) try {
                            val h = (value.toIntOrNull() ?: 960).coerceIn(96, 1800)
                            layout((h * density).toInt())
                            val bitmap = Bitmap.createBitmap(width * 2, h * 2, Bitmap.Config.ARGB_8888)
                            val canvas = Canvas(bitmap)
                            canvas.scale(2 / density, 2 / density)
                            v.draw(canvas)
                            val data = ByteArrayOutputStream()
                            bitmap.compress(Bitmap.CompressFormat.PNG, 100, data)
                            bitmap.recycle()
                            finish(data.toByteArray())
                        } catch (_: Exception) { finish(null) }
                    }
                }, 350)
            }
        }
        layout((960 * density).toInt())
        view.loadDataWithBaseURL(null, page, "text/html", "UTF-8", null)
    }
}
