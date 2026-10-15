package wang.ruiz.rw_pass
import org.junit.Assert.*
import org.junit.Test

class ProtectedRecordPresenceTest {
    @Test fun missingCiphertextDoesNotEvenQueryKey() {
        assertFalse(protectedRecordPresent({false}, {error("Must not query a key for a missing record")}))
    }
    @Test fun ciphertextWithoutAliasIsAbsent() {
        assertFalse(protectedRecordPresent({true}, {false}))
    }
    @Test fun presentEncryptedEmptySecretDoesNotDependOnPlaintextLength() {
        var queries=0
        assertTrue(protectedRecordPresent({queries++;true}, {queries++;true}))
        assertEquals(2,queries)
    }
    @Test(expected=IllegalStateException::class) fun unavailableStorageIsNotMisreportedAsAbsent() {
        protectedRecordPresent({true}, {throw IllegalStateException("Key metadata unavailable")})
    }
}
