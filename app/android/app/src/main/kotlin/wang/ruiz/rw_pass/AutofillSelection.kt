package wang.ruiz.rw_pass

// Pure selection policy, separate from AssistStructure for host unit tests.
internal data class AutofillField<T>(val id: T, val window: Int, val domain: String?, val password: Boolean, val username: Boolean)
internal fun <T> selectAutofillPair(fields: List<AutofillField<T>>, browser: Boolean): Pair<AutofillField<T>, AutofillField<T>>? {
    // Refuse ambiguous forms instead of combining the last fields encountered.
    if(fields.size != 2) return null
    val user=fields.singleOrNull {it.username && !it.password} ?: return null
    val pass=fields.singleOrNull {it.password && !it.username} ?: return null
    if(user.window != pass.window || user.id == pass.id) return null
    if(browser && (user.domain.isNullOrBlank() || user.domain != pass.domain)) return null
    return Pair(user,pass)
}
