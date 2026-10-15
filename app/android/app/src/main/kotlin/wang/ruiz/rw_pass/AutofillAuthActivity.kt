package wang.ruiz.rw_pass

import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.os.Bundle
import android.service.autofill.Dataset
import android.service.autofill.FillResponse
import android.view.autofill.AutofillId
import android.view.autofill.AutofillManager
import android.view.autofill.AutofillValue
import android.widget.RemoteViews
import org.json.JSONArray

class AutofillAuthActivity: Activity() {
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE)
        val user=intent.getParcelableExtra<AutofillId>("usernameId"); val pass=intent.getParcelableExtra<AutofillId>("passwordId"); val origin=intent.getStringExtra("origin")
        val targetPackage=intent.getStringExtra("targetPackage") ?: "unknown app"
        if(user==null || pass==null || origin==null) {finish();return}
        SecureStore(this).operate(this,"autofill",null) {text,error ->
            if(error!=null || text==null) {finish();return@operate}
            try {
                val all=JSONArray(text); val matches=(0 until all.length()).map {all.getJSONObject(it)}.filter {
                    val url=it.optString("url")
                    if(origin.startsWith("androidapp://")) url==origin
                    else try { android.net.Uri.parse(url).host?.lowercase()?.trimEnd('.')==origin } catch(error: Exception) {false}
                }
                if(matches.isEmpty()) {AlertDialog.Builder(this).setMessage("No credentials match $origin. Publish this site's entries from RW Pass.").setPositiveButton("Close") {_,_->finish()}.setOnCancelListener {finish()}.show();return@operate}
                AlertDialog.Builder(this).setTitle("Share with $targetPackage\nClaimed service: $origin").setItems(matches.map {it.optString("title")+" — "+it.optString("username")}.toTypedArray()) {_,index ->
                    val entry=matches[index]
                    AlertDialog.Builder(this).setTitle("Confirm credential sharing").setMessage("Send ${entry.optString("username")} to $targetPackage for $origin?").setNegativeButton("Cancel") {_,_->finish()}.setPositiveButton("Fill") {_,_ ->
                    val view=RemoteViews(packageName,android.R.layout.simple_list_item_1).apply {setTextViewText(android.R.id.text1,entry.optString("title"))}
                    val dataset=Dataset.Builder(view).setValue(user,AutofillValue.forText(entry.getString("username"))).setValue(pass,AutofillValue.forText(entry.getString("password"))).build()
                    setResult(RESULT_OK,Intent().putExtra(AutofillManager.EXTRA_AUTHENTICATION_RESULT,FillResponse.Builder().addDataset(dataset).build()));finish()
                    }.setOnCancelListener {finish()}.show()
                }.setOnCancelListener {finish()}.show()
            } catch(error: Exception) {finish()}
        }
    }
}
