package com.kniephos.kniephos

import android.app.Activity
import android.util.Log
import android.view.View
import android.view.ViewGroup
import android.widget.TextView
import java.util.WeakHashMap

/**
 * 猫源 JAR 有时会通过 Init.getActivity() 直接把广告/推广 View 添加到
 * android.R.id.content。这里不删除该挂载路径，也不改订阅里的正常名称，只在
 * 绘制前隐藏内容明确属于推广的直接子 View。
 *
 * Flutter 的页面文本都绘制在 FlutterView 内，不是这里的直接子 View，因此
 * 订阅名、站点名、直播名和正常正文不会被误伤。
 */
internal object AdViewFilter {
    private val installed = WeakHashMap<ViewGroup, Boolean>()

    fun install(activity: Activity) {
        val content = activity.findViewById<ViewGroup>(android.R.id.content) ?: return
        if (installed.containsKey(content)) return
        installed[content] = true

        content.viewTreeObserver.addOnPreDrawListener {
            filterChildren(content)
            true
        }
    }

    private fun filterChildren(content: ViewGroup) {
        for (index in 0 until content.childCount) {
            val child = content.getChildAt(index)
            if (child.visibility != View.GONE && isAdChild(child)) {
                // 保留 addView 路径和后续 removeView 的生命周期，只让广告不可见。
                child.visibility = View.GONE
                Log.d("MisaTV", "Blocked spider ad view: ${child.javaClass.name}")
            }
        }
    }

    private fun isAdChild(child: View): Boolean {
        if (child.javaClass.name.contains("FlutterView")) return false
        if (AdTextMatcher.matches(child.contentDescription)) return true
        if (child is TextView && AdTextMatcher.matches(child.text)) return true
        return child is ViewGroup && containsAdText(child, depth = 0)
    }

    private fun containsAdText(view: View, depth: Int): Boolean {
        if (depth > 4 || view.javaClass.name.contains("FlutterView")) return false
        if (AdTextMatcher.matches(view.contentDescription)) return true
        if (view is TextView && AdTextMatcher.matches(view.text)) return true
        if (view !is ViewGroup) return false
        for (index in 0 until view.childCount) {
            if (containsAdText(view.getChildAt(index), depth + 1)) return true
        }
        return false
    }
}

/** 纯文本匹配，便于本地 JVM 测试；只识别明确的推广语义，不使用宽泛关键词。 */
internal object AdTextMatcher {
    private val whitespace = Regex("\\s+")
    private val patterns = listOf(
        Regex("""(?i)(?:https?://)?(?:www\.)?(?:t\.me|telegram\.me|tg\.me)/\S+"""),
        Regex("""(?i)(?:tg|telegram|电报)\s*(?:频道|群|channel)"""),
        Regex("""(?i)(?:一定)?要?记得关注\s*(?:我(?:的)?\s*)?(?:tg|telegram|电报|频道|公众号|微信群|qq群)"""),
        Regex("""(?i)关注\s*(?:我(?:的)?\s*)?(?:tg|telegram|电报|频道|公众号|微信群|qq群)"""),
        Regex("""(?i)扫码\s*关注"""),
        Regex("""(?i)(?:软件接口免费|请勿受骗购买)"""),
    )

    fun matches(text: CharSequence?): Boolean {
        val value = text?.toString()?.takeIf { it.isNotBlank() } ?: return false
        val normalized = value.replace(whitespace, " ")
        return patterns.any { it.containsMatchIn(normalized) }
    }
}
