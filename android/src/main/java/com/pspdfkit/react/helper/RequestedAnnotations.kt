package com.pspdfkit.react.helper

/**
 * The annotations that a request from JavaScript names by `uuid` or `name`.
 * Many annotations in a PDF have no name, so a missing or empty name must never count as a match.
 */
internal class RequestedAnnotations(instantJSON: List<Map<String, Any?>>) {
    private val uuids = instantJSON.nonEmptyStrings("uuid")
    private val names = instantJSON.nonEmptyStrings("name")

    fun contains(uuid: String, name: String?): Boolean = uuid in uuids || (name != null && name in names)

    private fun List<Map<String, Any?>>.nonEmptyStrings(key: String): Set<String> =
        mapNotNullTo(HashSet()) { (it[key] as? String)?.takeIf(String::isNotEmpty) }
}
