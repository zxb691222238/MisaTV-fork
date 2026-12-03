package com.kniephos.kniephos

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class AndroidStoragePermissionTest {
    @Test
    fun qrLoginDoesNotRequireAllFilesAccess() {
        val moduleDir = locateModuleDir()
        val manifests = File(moduleDir, "src")
            .walkTopDown()
            .filter { it.isFile && it.name == "AndroidManifest.xml" }
            .toList()
        assertTrue("未找到 Android Manifest，权限回归测试无法执行", manifests.isNotEmpty())

        for (manifest in manifests) {
            assertFalse(
                "${manifest.path} 不应声明全部文件访问权限",
                manifest.readText().contains("android.permission.MANAGE_EXTERNAL_STORAGE"),
            )
        }

        val sourceText = File(moduleDir, "src/main/kotlin/com/kniephos/kniephos/MainActivity.kt").readText()
        assertFalse(sourceText.contains("Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION"))
        assertFalse(sourceText.contains("Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION"))
        assertFalse(sourceText.contains("Environment.isExternalStorageManager"))
    }

    private fun locateModuleDir(): File {
        var dir = File(System.getProperty("user.dir")).absoluteFile
        repeat(8) {
            if (File(dir, "src/main/AndroidManifest.xml").isFile) return dir
            dir = dir.parentFile ?: return@repeat
        }
        error("无法定位 android/app 模块目录")
    }
}
