package com.kniephos.kniephos

import com.github.catvod.spider.Cloud_quark
import com.github.catvod.spider.DexNative
import com.github.catvod.spider.merge.QB
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.net.URLClassLoader

class DriveLoginGuardTest {
    @Before
    fun resetFixtures() {
        Cloud_quark.tF = false
        Cloud_quark.N = ""
        QB.G4 = ""
        DexNative.loader = null
    }

    @After
    fun clearFixtures() {
        DexNative.loader = null
    }

    @Test
    fun flipsQuarkGuardAndAlignsRememberedLine() {
        assertTrue(DriveLoginGuard.skip(Any(), "夸父原"))
        assertTrue(Cloud_quark.tF)
        assertEquals("夸父原", Cloud_quark.N)
        assertEquals("夸父原", QB.G4)
    }

    @Test
    fun emptyFlagOnlyFlipsGuard() {
        Cloud_quark.N = "旧线路"
        QB.G4 = "旧线路"

        assertTrue(DriveLoginGuard.skip(Any(), ""))

        assertTrue(Cloud_quark.tF)
        assertEquals("旧线路", Cloud_quark.N)
        assertEquals("旧线路", QB.G4)
    }

    @Test
    fun missingGuardClassesAreIgnored() {
        assertFalse(DriveLoginGuard.apply("夸父智", emptyList()))
    }

    @Test
    fun usesIsolatedPayloadLoader() {
        val classesUrl = Cloud_quark::class.java.protectionDomain.codeSource.location
        URLClassLoader(arrayOf(classesUrl), null).use { isolated ->
            val isolatedGuard = isolated.loadClass("com.github.catvod.spider.Cloud_quark")
            val isolatedQb = isolated.loadClass("com.github.catvod.spider.merge.QB")

            assertTrue(DriveLoginGuard.apply("隔离线路", listOf(isolated)))

            assertTrue(isolatedGuard.getField("tF").getBoolean(null))
            assertEquals("隔离线路", isolatedGuard.getField("N").get(null))
            assertEquals("隔离线路", isolatedQb.getField("G4").get(null))
            assertFalse(Cloud_quark.tF)
        }
    }

    @Test
    fun updatesEveryVisibleGuardCopy() {
        val classesUrl = Cloud_quark::class.java.protectionDomain.codeSource.location
        URLClassLoader(arrayOf(classesUrl), null).use { isolated ->
            val isolatedGuard = isolated.loadClass("com.github.catvod.spider.Cloud_quark")

            assertTrue(
                DriveLoginGuard.apply(
                    "多加载器",
                    listOf(Cloud_quark::class.java.classLoader, isolated),
                ),
            )

            assertTrue(Cloud_quark.tF)
            assertEquals("多加载器", Cloud_quark.N)
            assertTrue(isolatedGuard.getField("tF").getBoolean(null))
            assertEquals("多加载器", isolatedGuard.getField("N").get(null))
        }
    }

    @Test
    fun discoversDexNativePayloadLoader() {
        val classesUrl = Cloud_quark::class.java.protectionDomain.codeSource.location
        URLClassLoader(arrayOf(classesUrl), null).use { isolated ->
            val isolatedGuard = isolated.loadClass("com.github.catvod.spider.Cloud_quark")
            DexNative.loader = isolated

            assertTrue(DriveLoginGuard.candidateLoaders(Any(), null).contains(isolated))
            assertTrue(DriveLoginGuard.skip(Any(), "dex线路"))
            assertTrue(isolatedGuard.getField("tF").getBoolean(null))
            assertEquals("dex线路", isolatedGuard.getField("N").get(null))
        }
    }
}
