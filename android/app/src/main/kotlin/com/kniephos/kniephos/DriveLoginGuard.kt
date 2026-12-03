package com.kniephos.kniephos

/**
 * 加固壳的网盘登录闸门绕过，与桌面 SpiderHost.skipDriveLoginGuard 保持一致。
 *
 * WoGGGuard / Pan 一类壳会在 Cloud_quark.playerContent 里检查自己的扫码状态，
 * 即使宿主已经注入并刷新了网盘 Cookie，壳仍可能等待手机 App 扫码并返回
 * “未扫码登录无法观看”。这里只跳过壳内部的扫码闸门，不修改宿主保存的登录态。
 */
internal object DriveLoginGuard {
    private val switchClasses = listOf(
        "com.github.catvod.spider.Cloud_quark",
        "com.github.catvod.spider.Cloud_uc",
        "com.github.catvod.spider.Cloud_ucpan",
        "com.github.catvod.spider.Cloud_baidu",
        "com.github.catvod.spider.Cloud_115",
        "com.github.catvod.spider.Cloud_ali",
        "com.github.catvod.spider.Cloud_thunder",
        "com.github.catvod.spider.Cloud_guangya",
    )

    private val lineFields = listOf(
        "com.github.catvod.spider.Cloud_quark" to "N",
        "com.github.catvod.spider.merge.QB" to "G4",
        "com.github.catvod.spider.Cloud_uc" to "N",
        "com.github.catvod.spider.Cloud_ucpan" to "N",
        "com.github.catvod.spider.Cloud_baidu" to "N",
    )

    fun skip(spider: Any, flag: String, primaryLoader: ClassLoader? = null): Boolean {
        return try {
            apply(flag, candidateLoaders(spider, primaryLoader))
        } catch (_: Throwable) {
            false
        }
    }

    /** 反射失败必须静默：普通蜘蛛或字段被改名的壳仍按原路径调用。 */
    internal fun apply(flag: String, loaders: List<ClassLoader>): Boolean {
        var flipped = false
        for (className in switchClasses) {
            for (loader in loaders) {
                try {
                    val guard = Class.forName(className, true, loader)
                    val field = guard.getDeclaredField("tF")
                    if (field.type != java.lang.Boolean.TYPE) continue
                    field.isAccessible = true
                    field.setBoolean(null, true)
                    if (field.getBoolean(null)) flipped = true
                } catch (_: Throwable) {
                    // 当前加载器看不到这个壳，继续尝试其它加载器。
                }
            }
        }

        if (flag.isNotEmpty()) {
            for ((owner, fieldName) in lineFields) {
                for (loader in loaders) {
                    try {
                        val guard = Class.forName(owner, true, loader)
                        val field = guard.getDeclaredField(fieldName)
                        if (field.type != String::class.java) continue
                        field.isAccessible = true
                        field.set(null, flag)
                    } catch (_: Throwable) {
                        // 当前加载器看不到这个壳，继续尝试其它加载器。
                    }
                }
            }
        }
        return flipped
    }

    internal fun candidateLoaders(spider: Any, primaryLoader: ClassLoader?): List<ClassLoader> {
        val seen = java.util.Collections.newSetFromMap(
            java.util.IdentityHashMap<ClassLoader, Boolean>(),
        )
        val loaders = mutableListOf<ClassLoader>()

        fun addChain(loader: ClassLoader?) {
            var current = loader
            var hops = 0
            while (current != null && hops++ < 16 && seen.add(current)) {
                loaders.add(current)
                current = try {
                    current.parent
                } catch (_: Throwable) {
                    null
                }
            }
        }

        addChain(spider.javaClass.classLoader)
        addChain(Thread.currentThread().contextClassLoader)
        addChain(primaryLoader)

        // 某些加固壳把真实实现放在 DexNative 自己创建的 loader 中，宿主 loader
        // 看不到 Cloud_quark。桌面端同样需要反射这个字段，安卓这里逐 loader 探测。
        for (loader in loaders.toList()) {
            try {
                val dexNative = Class.forName("com.github.catvod.spider.DexNative", false, loader)
                val field = dexNative.getDeclaredField("loader")
                field.isAccessible = true
                val payloadLoader = field.get(null) as? ClassLoader
                if (payloadLoader != null) addChain(payloadLoader)
            } catch (_: Throwable) {
                // 普通蜘蛛没有 DexNative，或该壳没有同名字段。
            }
        }
        return loaders
    }
}
