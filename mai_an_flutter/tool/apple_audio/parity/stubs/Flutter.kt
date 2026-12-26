package io.flutter.plugin.common

open class MethodCall(@JvmField val method: String, @JvmField val arguments: Any?) {
    fun <T> argument(key: String): T? { @Suppress("UNCHECKED_CAST") return (arguments as? Map<*, *>)?.get(key) as T? }
}
class MethodChannel { interface Result { fun success(r: Any?); fun error(c: String, m: String?, d: Any?); fun notImplemented() } }
