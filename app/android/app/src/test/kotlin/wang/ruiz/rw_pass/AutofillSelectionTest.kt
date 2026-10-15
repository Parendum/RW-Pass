package wang.ruiz.rw_pass
import org.junit.Assert.*
import org.junit.Test

class AutofillSelectionTest {
    private fun user(domain: String?="example.com",window: Int=0)=AutofillField(1,window,domain,false,true)
    private fun password(domain: String?="example.com",window: Int=0)=AutofillField(2,window,domain,true,false)
    @Test fun exactSameDomainPairAccepted() {assertNotNull(selectAutofillPair(listOf(user(),password()),true))}
    @Test fun crossFrameDomainsRejected() {assertNull(selectAutofillPair(listOf(user(),password("attacker.example")),true))}
    @Test fun separateWindowsRejected() {assertNull(selectAutofillPair(listOf(user(),password(window=1)),true))}
    @Test fun unknownBrowserOriginRejected() {assertNull(selectAutofillPair(listOf(user(null),password(null)),true))}
    @Test fun duplicateFormsRejected() {assertNull(selectAutofillPair(listOf(user(),password(),user()),true))}
    @Test fun conflictingHintsRejected() {assertNull(selectAutofillPair(listOf(user().copy(password=true),password()),true))}
    @Test fun nativeAppPairWithoutDomainAccepted() {assertNotNull(selectAutofillPair(listOf(user(null),password(null)),false))}
}
