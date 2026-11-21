package io.github.kosokotemilade762.lorachat

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// Asks for the Bluetooth runtime permissions for BleNodeLink (DECISIONS #55):
// channel "lorachat/ble_permissions", method "request" ->
// {"granted": Boolean, "sdk": Int}. Plain Activity APIs, no extra plugin.
class MainActivity : FlutterActivity() {
    private var pending: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method != "request") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                // Before Android 6 permissions are granted at install time.
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
                    result.success(answer(true))
                    return@setMethodCallHandler
                }
                val missing = blePermissions().filter {
                    checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED
                }
                if (missing.isEmpty()) {
                    result.success(answer(true))
                    return@setMethodCallHandler
                }
                if (pending != null) {
                    result.error("busy", "A permission request is already open", null)
                    return@setMethodCallHandler
                }
                pending = result
                requestPermissions(missing.toTypedArray(), REQUEST_CODE)
            }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQUEST_CODE) return
        val granted = grantResults.isNotEmpty() &&
            grantResults.all { it == PackageManager.PERMISSION_GRANTED }
        pending?.success(answer(granted))
        pending = null
    }

    private fun blePermissions(): List<String> =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            listOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
        } else {
            listOf(Manifest.permission.ACCESS_FINE_LOCATION)
        }

    private fun answer(granted: Boolean): Map<String, Any> =
        mapOf("granted" to granted, "sdk" to Build.VERSION.SDK_INT)

    companion object {
        private const val CHANNEL = "lorachat/ble_permissions"
        private const val REQUEST_CODE = 4041
    }
}
