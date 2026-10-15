package wang.ruiz.rw_pass

import android.app.Activity
import android.content.Context
import android.hardware.biometrics.BiometricPrompt
import android.os.CancellationSignal
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

// Preferences contain authenticated ciphertext only; keys never leave Android Keystore.
class SecureStore(private val context: Context) {
    private val prefs = context.getSharedPreferences("rw.encrypted", Context.MODE_PRIVATE)
    private fun alias(id: String) = "rw.pass." + id
    fun has(id: String): Boolean = protectedRecordPresent(
        { prefs.contains(id) },
        { KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.containsAlias(alias(id)) }
    )
    fun remove(id: String) { prefs.edit().remove(id).commit(); val ks=KeyStore.getInstance("AndroidKeyStore"); ks.load(null); if(ks.containsAlias(alias(id))) ks.deleteEntry(alias(id)) }
    private fun key(id: String, create: Boolean): SecretKey? {
        val ks=KeyStore.getInstance("AndroidKeyStore"); ks.load(null)
        val existing=ks.getKey(alias(id), null) as? SecretKey
        if(existing!=null || !create) return existing
        val builder=KeyGenParameterSpec.Builder(alias(id), KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setUserAuthenticationRequired(true).setInvalidatedByBiometricEnrollment(true)
        if(android.os.Build.VERSION.SDK_INT>=30) builder.setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
        else builder.setUserAuthenticationValidityDurationSeconds(-1)
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES,"AndroidKeyStore").apply {init(builder.build())}.generateKey()
    }
    fun operate(activity: Activity, id: String, plaintext: String?, done: (String?, String?) -> Unit) {
        try {
            val encrypt=plaintext!=null
            val stored=if(encrypt) null else prefs.getString(id,null)
            if(!encrypt && stored==null) {done(null,null); return}
            val key=key(id,encrypt) ?: run {if(!encrypt) done(null,null) else done(null,"Protected key is missing"); return}
            val cipher=Cipher.getInstance("AES/GCM/NoPadding")
            if(encrypt) cipher.init(Cipher.ENCRYPT_MODE,key)
            else { val parts=stored!!.split(":"); cipher.init(Cipher.DECRYPT_MODE,key,GCMParameterSpec(128,Base64.decode(parts[0],Base64.NO_WRAP))) }
            val prompt=BiometricPrompt.Builder(activity).setTitle("Unlock RW Pass")
                .setDescription("Authenticate to access protected credentials")
                .setNegativeButton("Cancel", activity.mainExecutor) {_,_->done(null,"Authentication cancelled")}.build()
            prompt.authenticate(BiometricPrompt.CryptoObject(cipher),CancellationSignal(),activity.mainExecutor,object: BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationError(code: Int, message: CharSequence) {done(null,message.toString())}
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    try {
                        val authenticated=result.cryptoObject?.cipher ?: throw IllegalStateException("Missing authenticated cipher")
                        if(encrypt) {
                            val encrypted=authenticated.doFinal(plaintext!!.toByteArray(Charsets.UTF_8))
                            val value=Base64.encodeToString(authenticated.iv,Base64.NO_WRAP)+":"+Base64.encodeToString(encrypted,Base64.NO_WRAP)
                            check(prefs.edit().putString(id,value).commit()) {"Cannot save encrypted credentials"}; done("",null)
                        } else {done(String(authenticated.doFinal(Base64.decode(stored!!.split(":")[1],Base64.NO_WRAP)),Charsets.UTF_8),null)}
                    } catch(error: Exception) {done(null,error.message ?: "Secure storage failed")}
                }
            })
        } catch(error: Exception) {done(null,error.message ?: "Secure storage unavailable")}
    }
}
