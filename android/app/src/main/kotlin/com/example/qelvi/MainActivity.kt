package com.solyomnorbert.qelvi

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val app = applicationContext
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "qelvi/native_android_tracking")
            .setMethodCallHandler { call, result ->
                // Service creation must happen during the foreground user action.
                when (call.method) {
                    "resume" -> {
                        try {
                            val id = requireNotNull(call.argument<String>("id"))
                            check(QelviRuntime.fine(app) && QelviRuntime.gpsEnabled(app)) { "Precise GPS required" }
                            QelviTrackingService.launch(app, QelviTrackingService.RESUME, id)
                            result.success(null)
                        } catch (e: Exception) { result.error("QELVI_ANDROID_TRACKING", e.message, null) }
                    }
                    "running" -> result.success(QelviTrackingService.runningId() != null)
                    "runningId" -> result.success(QelviTrackingService.runningId())
                    "configure", "stop" -> QelviRuntime.worker.post {
                        try {
                            if (call.method == "configure") {
                                QelviRuntime.configure(app, requireNotNull(call.argument<String>("path")),
                                    requireNotNull(call.argument<String>("metadata")), call.argument<String>("language") ?: "en")
                                QelviWidgetProvider.refresh(app)
                            } else {
                                QelviRuntime.finish(app, requireNotNull(call.argument<String>("id")))
                            }
                            QelviRuntime.main.post { result.success(null) }
                        } catch (e: Exception) {
                            QelviRuntime.main.post { result.error("QELVI_ANDROID_TRACKING", e.message, null) }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }
}
