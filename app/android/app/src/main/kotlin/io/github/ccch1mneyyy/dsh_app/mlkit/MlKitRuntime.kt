package io.github.ccch1mneyyy.dsh_app.mlkit

import android.content.Context
import java.lang.reflect.InvocationTargetException

/** Called only when opening the pairing scanner (mobile_scanner). */
internal object MlKitRuntime {
    private val initialization = MlKitInitialization()

    fun initialize(context: Context) {
        initialization.ensureInitialized {
            try {
                val mlKitClass = Class.forName("com.google.mlkit.common.MlKit")
                val method = mlKitClass.getMethod("initialize", Context::class.java)
                method.invoke(null, context.applicationContext)
            } catch (error: InvocationTargetException) {
                throw error.targetException ?: error
            }
        }
    }
}
