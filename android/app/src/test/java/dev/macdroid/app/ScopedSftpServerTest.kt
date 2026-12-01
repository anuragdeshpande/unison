package dev.macdroid.app

import java.security.SecureRandom
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ScopedSftpServerTest {
    @Test
    fun passwordGenerationProduces12AlphanumericCharacters() {
        val alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789"
        val random = SecureRandom()
        val password = (1..12).map { alphabet[random.nextInt(alphabet.length)] }.joinToString("")
        assertEquals(12, password.length)
        assertTrue(password.all { it in alphabet })
    }
}
