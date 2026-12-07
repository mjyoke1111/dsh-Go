package io.github.mjyoke1111.dsh_feather.runtime

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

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
    private var appContext: Context? = null
    private var methodChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null
    private var controller: FeatherRuntimeController? = null
    private var statusListener: FeatherRuntimeController.StatusListener? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private var cryptoWorker: ExecutorService? = null
    @Volatile private var activeSink: EventChannel.EventSink? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val app = binding.applicationContext
        appContext = app
        controller = FeatherRuntimeController.get(app)
        cryptoWorker = Executors.newSingleThreadExecutor { r ->
            Thread(r, "feather-runtime-crypto").apply { isDaemon = true }
        }
        methodChannel = MethodChannel(binding.binaryMessenger, METHOD_CHANNEL).also {
            it.setMethodCallHandler(this)
        }
        eventChannel = EventChannel(binding.binaryMessenger, EVENT_CHANNEL).also {
            it.setStreamHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        activeSink = null
        unregisterNetworkCallback()
        statusListener?.let { controller?.removeStatusListener(it) }
        statusListener = null
        controller?.setTurnRunning(false)
        cryptoWorker?.shutdown()
        cryptoWorker = null
        methodChannel?.setMethodCallHandler(null)
        methodChannel = null
        eventChannel?.setStreamHandler(null)
        eventChannel = null
        controller = null
        appContext = null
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
                    postMain { result.success(snapshot) }
                }
            }
            "diagnostics" -> {
                ctrl.diagnosticsAsync(
                    onSuccess = { snapshot -> postMain { result.success(snapshot) } },
                    onError = { err ->
                        postMain {
                            result.error("diagnostics_error", err.message ?: err.javaClass.simpleName, null)
                        }
                    },
                )
            }
            "clearCompileCache" -> {
                ctrl.clearCompileCacheAsync(
                    onSuccess = { freedBytes -> postMain { result.success(freedBytes) } },
                    onError = { err ->
                        postMain {
                            result.error("clear_cache_error", err.message ?: err.javaClass.simpleName, null)
                        }
                    },
                )
            }
            "encryptSecret" -> {
                val plaintext = extractStringArg(call, "plaintext", "value", "secret")
                if (plaintext == null) {
                    result.error("invalid_args", "Missing plaintext string for encryptSecret", null)
                } else {
                    val executor = cryptoWorker
                    if (executor == null || executor.isShutdown) {
                        result.error("not_attached", "Runtime plugin is not attached", null)
                    } else {
                        executor.execute {
                            try {
                                val encrypted = FeatherSecureStore.encrypt(plaintext)
                                postMain { result.success(encrypted) }
                            } catch (t: Throwable) {
                                postMain {
                                    result.error(
                                        "KEYSTORE_ERROR",
                                        t.message ?: t.javaClass.simpleName,
                                        null,
                                    )
                                }
                            }
                        }
                    }
                }
            }
            "decryptSecret" -> {
                val ciphertext = extractStringArg(call, "ciphertext", "value", "secret")
                if (ciphertext == null) {
                    result.error("invalid_args", "Missing ciphertext string for decryptSecret", null)
                } else {
                    val executor = cryptoWorker
                    if (executor == null || executor.isShutdown) {
                        result.error("not_attached", "Runtime plugin is not attached", null)
                    } else {
                        executor.execute {
                            try {
                                val decrypted = FeatherSecureStore.decrypt(ciphertext)
                                postMain { result.success(decrypted) }
                            } catch (t: Throwable) {
                                postMain {
                                    result.error(
                                        "KEYSTORE_ERROR",
                                        t.message ?: t.javaClass.simpleName,
                                        null,
                                    )
                                }
                            }
                        }
                    }
                }
            }
            else -> result.notImplemented()
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        val ctrl = controller ?: return
        statusListener?.let { ctrl.removeStatusListener(it) }
        unregisterNetworkCallback()
        activeSink = events
        val listener = FeatherRuntimeController.StatusListener { snapshot ->
            postMain {
                if (activeSink === events) {
                    events.success(snapshot)
                }
            }
        }
        statusListener = listener
        ctrl.addStatusListener(listener)
        val initial = ctrl.status()
        postMain {
            if (activeSink === events) {
                events.success(initial)
            }
        }
        registerNetworkCallback(events)
    }

    override fun onCancel(arguments: Any?) {
        activeSink = null
        unregisterNetworkCallback()
        statusListener?.let { controller?.removeStatusListener(it) }
        statusListener = null
    }

    private fun registerNetworkCallback(events: EventChannel.EventSink) {
        val ctx = appContext ?: return
        val cm = runCatching {
            ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        }.getOrNull() ?: return

        val callback = object : ConnectivityManager.NetworkCallback() {
            private val internetNetworks = ConcurrentHashMap.newKeySet<Network>()
            private var lastAvailable: Boolean? = null

            private fun emit(available: Boolean) {
                postMain {
                    if (activeSink !== events) return@postMain
                    if (lastAvailable == available) return@postMain
                    lastAvailable = available
                    events.success(
                        mapOf(
                            "type" to "networkChanged",
                            "available" to available,
                        ),
                    )
                }
            }

            override fun onAvailable(network: Network) {
                val hasInternet = runCatching {
                    cm.getNetworkCapabilities(network)
                        ?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true
                }.getOrDefault(false)
                if (hasInternet) {
                    internetNetworks.add(network)
                } else {
                    internetNetworks.remove(network)
                }
                emit(internetNetworks.isNotEmpty())
            }

            override fun onCapabilitiesChanged(network: Network, networkCapabilities: NetworkCapabilities) {
                val hasInternet = networkCapabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                if (hasInternet) {
                    internetNetworks.add(network)
                } else {
                    internetNetworks.remove(network)
                }
                emit(internetNetworks.isNotEmpty())
            }

            override fun onLost(network: Network) {
                internetNetworks.remove(network)
                emit(internetNetworks.isNotEmpty())
            }

            override fun onUnavailable() {
                internetNetworks.clear()
                emit(false)
            }
        }
        if (runCatching { cm.registerDefaultNetworkCallback(callback) }.isSuccess) {
            networkCallback = callback
        }
    }

    private fun unregisterNetworkCallback() {
        val callback = networkCallback ?: return
        networkCallback = null
        val ctx = appContext ?: return
        runCatching {
            val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            cm.unregisterNetworkCallback(callback)
        }
    }

    private fun postMain(action: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            action()
        } else {
            mainHandler.post(action)
        }
    }

    private fun extractStringArg(call: MethodCall, vararg keys: String): String? {
        val args = call.arguments
        if (args is String) return args
        if (args is Map<*, *>) {
            for (key in keys) {
                val value = args[key]
                if (value is String) return value
            }
        }
        return null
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
