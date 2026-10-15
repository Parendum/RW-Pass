package wang.ruiz.rw_pass

import android.app.PendingIntent
import android.app.assist.AssistStructure
import android.content.Intent
import android.os.CancellationSignal
import android.service.autofill.*
import android.view.View
import android.view.autofill.AutofillId
import android.widget.RemoteViews

class RWAutofillService: AutofillService() {
    override fun onFillRequest(request: FillRequest, signal: CancellationSignal, callback: FillCallback) {
        val structure=request.fillContexts.lastOrNull()?.structure ?: run {callback.onSuccess(null);return}
        val packageName=structure.activityComponent.packageName
        val browsers=setOf("com.android.chrome","org.mozilla.firefox","com.microsoft.emmx","com.brave.browser","com.sec.android.app.sbrowser")
        val browser=packageName in browsers
        val fields=mutableListOf<AutofillField<AutofillId>>()
        fun visit(node: AssistStructure.ViewNode, window: Int, inheritedDomain: String?) {
            val domain=node.webDomain?.lowercase()?.trimEnd('.') ?: inheritedDomain
            val hints=node.autofillHints?.map {it.lowercase()} ?: emptyList()
            val html=node.htmlInfo?.attributes?.associate {it.first to it.second} ?: emptyMap()
            val kind=html["type"]?.lowercase()
            if(node.autofillId!=null) {
                val input=node.inputType and 0xfff
                val password=hints.any {it==View.AUTOFILL_HINT_PASSWORD.lowercase() || it=="current-password"} || kind=="password" || input in setOf(0x81,0xe1,0x12)
                val username=hints.any {it=="username" || it=="emailaddress" || it=="email"} || kind=="email"
                if(password || username) fields.add(AutofillField(node.autofillId!!,window,domain,password,username))
            }
            for(i in 0 until node.childCount) visit(node.getChildAt(i),window,domain)
        }
        for(i in 0 until structure.windowNodeCount) visit(structure.getWindowNodeAt(i).rootViewNode,i,null)
        val pair=selectAutofillPair(fields,browser) ?: run {callback.onSuccess(null);return}
        val user=pair.first.id; val password=pair.second.id
        val origin=if(browser) pair.first.domain!! else "androidapp://$packageName"
        val intent=Intent(this,AutofillAuthActivity::class.java).putExtra("usernameId",user).putExtra("passwordId",password).putExtra("origin",origin).putExtra("targetPackage",packageName)
        val pending=PendingIntent.getActivity(this, request.id, intent, PendingIntent.FLAG_CANCEL_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val presentation=RemoteViews(this.packageName,android.R.layout.simple_list_item_1).apply {setTextViewText(android.R.id.text1,"Unlock RW Pass for $packageName ($origin)")}
        callback.onSuccess(FillResponse.Builder().setAuthentication(arrayOf(user,password),pending.intentSender,presentation).build())
    }
    override fun onSaveRequest(request: SaveRequest, callback: SaveCallback) {callback.onFailure("Save passwords in RW Pass")}
}
