package wang.ruiz.rw_pass

import android.app.KeyguardManager
import android.content.Intent
import android.hardware.biometrics.BiometricManager
import android.provider.Settings
import android.view.autofill.AutofillManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        // Also protects the system's recent-app snapshot while Flutter is paused.
        window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE)
        super.onCreate(savedInstanceState)
    }
    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        MethodChannel(engine.dartExecutor.binaryMessenger,"wang.ruiz.rw_pass/platform").setMethodCallHandler {call,result ->
            val store=SecureStore(this)
            when(call.method) {
                "biometricStatus" -> {
                    val available=if(android.os.Build.VERSION.SDK_INT>=30) getSystemService(BiometricManager::class.java).canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG)==BiometricManager.BIOMETRIC_SUCCESS
                    else if(android.os.Build.VERSION.SDK_INT>=29) getSystemService(BiometricManager::class.java).canAuthenticate()==BiometricManager.BIOMETRIC_SUCCESS
                    else getSystemService(android.hardware.fingerprint.FingerprintManager::class.java)?.let {it.isHardwareDetected && it.hasEnrolledFingerprints()} == true
                    result.success(mapOf("available" to available,"label" to "Strong device biometrics","weak" to false))
                }
                "autofillStatus" -> {val manager=getSystemService(AutofillManager::class.java); result.success(mapOf("available" to manager.isAutofillSupported,"enabled" to manager.hasEnabledAutofillServices()))}
                "configureAutofill" -> {startActivity(Intent(Settings.ACTION_REQUEST_SET_AUTOFILL_SERVICE,android.net.Uri.parse("package:$packageName"))); result.success(true)}
                "hasUnlockSecret" -> {
                    val id=call.argument<String>("vaultId")
                    if(id==null) result.error("invalid_arguments","Missing vault",null)
                    else try { result.success(store.has("unlock.$id")) }
                    catch(error: Exception) { result.error("secure_storage_error",error.message ?: "Protected storage unavailable",null) }
                }
                "storeUnlockSecret", "readUnlockSecret" -> {
                    val id=call.argument<String>("vaultId"); val secret=if(call.method=="storeUnlockSecret") call.argument<String>("secret") else null
                    if(id==null || (call.method=="storeUnlockSecret" && secret==null)) result.error("invalid_arguments","Missing vault or secret",null)
                    else store.operate(this,"unlock.$id",secret) {value,error -> if(error!=null) result.error("biometric_error",error,null) else result.success(if(secret!=null) true else value)}
                }
                "deleteUnlockSecret" -> {val id=call.argument<String>("vaultId"); if(id==null)result.error("invalid_arguments","Missing vault",null) else {store.remove("unlock.$id"); result.success(true)}}
                "publishAutofill" -> {
                    val entries=call.argument<List<Map<String,String>>>("entries")
                    if(entries==null)result.error("invalid_arguments","Missing credentials",null)
                    else store.operate(this,"autofill",JSONArray(entries).toString()) {_,error -> if(error!=null)result.error("biometric_error",error,null) else result.success(true)}
                }
                "clearAutofill" -> {store.remove("autofill"); result.success(true)}
                else -> result.notImplemented()
            }
        }
    }
}
