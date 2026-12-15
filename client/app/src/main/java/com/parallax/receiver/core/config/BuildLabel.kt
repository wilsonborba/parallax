package com.parallax.receiver.core.config

import java.time.OffsetDateTime
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter

internal fun buildLabel(version: String, deployedAt: String): String {
    val date = runCatching {
        OffsetDateTime.parse(deployedAt).withOffsetSameInstant(ZoneOffset.ofHours(7))
            .format(DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss"))
    }.getOrNull()
    return if (date == null) "v$version · Development" else "v$version · $date ICT"
}
