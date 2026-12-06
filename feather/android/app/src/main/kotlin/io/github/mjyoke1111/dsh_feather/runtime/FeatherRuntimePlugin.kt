package io.github.mjyoke1111.dsh_feather.runtime

import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Flutter platform bridge implementing the exact contract in
 * `feather/lib/core/runtime_contract.dart`:
 * - MethodChannel: `io.github.mjyoke1111.dsh_feather/runtime`
 * - EventChannel:  `io.github.mjyoke1111.dsh_feather/runtime_events`
 */
class FeatherRuntimePlugin :
    FlutterPlugin,
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler {

    private val mainHandler = Handler(Looper.getMainLooper())
    private var methodChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null
    private var controller: FeatherRuntimeController? = null
    private var statusListener: FeatherRuntimeController.StatusListener? = null
    @Volatile private var activeSink: EventChannel.EventSink? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val ctrl = FeatherRuntimeController.get(binding.applicationContext)
        controller = ctrl
        methodChannel = MethodChannel(binding.binaryMessenger, METHOD_CHANNEL).also {
            it.setMethodCallHandler(this)
        }
        eventChannel = EventChannel(binding.binaryMessenger, EVENT_CHANNEL).also {
            it.setStreamHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        activeSink = null
        statusListener?.let { controller?.removeStatusListener(it) }
        statusListener = null
        controller?.setTurnRunning(false)
        methodChannel?.setMethodCallHandler(null)
        methodChannel = null
        eventChannel?.setStreamHandler(null)
        eventChannel = null
        controller = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val ctrl = controller
        if (ctrl == null) {
            result.error("not_attached", "Runtime plugin is not attached", null)
            return
        }
        when (call.method) {
            "status" -> result.success(ctrl.status())
            "installAndStart" -> {
                ctrl.installAndStart(extractEnv(call))
                result.success(ctrl.status())
            }
            "start" -> {
                val started = ctrl.start(extractEnv(call))
                if (started) {
                    result.success(ctrl.status())
                } else {
                    result.error("not_installed", "Local runtime is not installed", null)
                }
            }
            "stop" -> {
                ctrl.stop()
                result.success(ctrl.status())
            }
            "setTurnRunning" -> {
                val running = when (val args = call.arguments) {
                    is Boolean -> args
                    is Map<*, *> -> args["running"] == true
                    else -> false
                }
                ctrl.setTurnRunning(running)
                result.success(null)
            }
            "logs" -> {
                val limit = when (val args = call.arguments) {
                    is Number -> args.toInt()
                    is Map<*, *> -> (args["lines"] as? Number)?.toInt()
                        ?: (args["limit"] as? Number)?.toInt()
                        ?: FeatherDshProcess.MAX_LOG_LINES
                    else -> FeatherDshProcess.MAX_LOG_LINES
                }
                result.success(ctrl.logs(limit))
            }
            "uninstall" -> {
                ctrl.uninstall { snapshot ->
                    mainHandler.post { result.success(snapshot) }
                }
            }
            else -> result.notImplemented()
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        val ctrl = controller ?: return
        statusListener?.let { ctrl.removeStatusListener(it) }
        activeSink = events
        val listener = FeatherRuntimeController.StatusListener { snapshot ->
            mainHandler.post {
                if (activeSink === events) {
                    events.success(snapshot)
                }
            }
        }
        statusListener = listener
        ctrl.addStatusListener(listener)
        val initial = ctrl.status()
        mainHandler.post {
            if (activeSink === events) {
                events.success(initial)
            }
        }
    }

    override fun onCancel(arguments: Any?) {
        activeSink = null
        statusListener?.let { controller?.removeStatusListener(it) }
        statusListener = null
    }

    private fun extractEnv(call: MethodCall): Map<String, String> {
        val args = call.arguments as? Map<*, *> ?: return emptyMap()
        val raw = (args["env"] as? Map<*, *>) ?: args
        val out = LinkedHashMap<String, String>()
        for ((k, v) in raw) {
            if (k is String && k != "env" && v != null) {
                out[k] = v.toString()
            }
        }
        return out
    }

    companion object {
        const val METHOD_CHANNEL = "io.github.mjyoke1111.dsh_feather/runtime"
        const val EVENT_CHANNEL = "io.github.mjyoke1111.dsh_feather/runtime_events"
    }
}
