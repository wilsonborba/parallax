package com.parallax.receiver.domain.service

/** Accessed on the session service's serialized dispatcher. */
internal class OwnedStreams {
    private val ids = mutableSetOf<Int>()
    fun started(id: Int) { ids.add(id) }
    fun stopped(id: Int): Boolean { ids.remove(id); return ids.isEmpty() }
    fun fail(id: Int, stop: (Int) -> Unit, closeWhenEmpty: () -> Unit) {
        stop(id)
        if (stopped(id)) closeWhenEmpty()
    }
    fun all(): Set<Int> = ids.toSet()
    fun clear() = ids.clear()
}
