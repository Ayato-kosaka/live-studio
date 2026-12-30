package app.livecaster.core.control

import org.junit.Test
import kotlin.test.assertEquals

class OptionalLoadTest {
    private fun allowedAt(level: ThermalLevel) = OptionalLoad.entries.filter { level.allows(it) }

    @Test
    fun 熱が上がるほど止めるものが増え_危険な熱では1つも残らない() {
        assertEquals(OptionalLoad.entries, allowedAt(ThermalLevel.NORMAL))
        assertEquals(OptionalLoad.entries, allowedAt(ThermalLevel.WARM))
        assertEquals(listOf(OptionalLoad.PLAYLIST, OptionalLoad.NOISE_REDUCTION), allowedAt(ThermalLevel.HOT))
        assertEquals(emptyList(), allowedAt(ThermalLevel.CRITICAL))
    }
}
