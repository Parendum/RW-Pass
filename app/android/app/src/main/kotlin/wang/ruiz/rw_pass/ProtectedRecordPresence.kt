package wang.ruiz.rw_pass

// These callbacks query record/alias metadata only; no secret bytes or cipher.
// Missing records are distinct from exceptions (locked/damaged storage).
internal fun protectedRecordPresent(ciphertextExists: () -> Boolean, keyExists: () -> Boolean): Boolean =
    ciphertextExists() && keyExists()
