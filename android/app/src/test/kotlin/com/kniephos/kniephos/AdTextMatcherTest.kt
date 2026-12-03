package com.kniephos.kniephos

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AdTextMatcherTest {
    @Test
    fun blocksTelegramPromotion() {
        assertTrue(AdTextMatcher.matches("一定要记得关注我的TG频道 https://t.me/example"))
        assertTrue(AdTextMatcher.matches("Telegram 频道推广"))
        assertTrue(AdTextMatcher.matches("电报群：123456"))
    }

    @Test
    fun blocksFollowAndScanPromotion() {
        assertTrue(AdTextMatcher.matches("记得关注我的公众号"))
        assertTrue(AdTextMatcher.matches("扫码关注微信群"))
        assertTrue(AdTextMatcher.matches("软件接口免费，请勿受骗购买！"))
    }

    @Test
    fun keepsNormalSubscriptionAndLiveNames() {
        assertFalse(AdTextMatcher.matches("裤佬片单"))
        assertFalse(AdTextMatcher.matches("豆瓣电影"))
        assertFalse(AdTextMatcher.matches("CCTV-1 新闻"))
        assertFalse(AdTextMatcher.matches("CCTV-1 新闻频道"))
        assertFalse(AdTextMatcher.matches("Telegram"))
        assertFalse(AdTextMatcher.matches("正常站点：高清影视"))
    }

    @Test
    fun handlesWhitespaceAndEmptyText() {
        assertTrue(AdTextMatcher.matches("一定要\n记得关注\t我的 TG 频道"))
        assertFalse(AdTextMatcher.matches(""))
        assertFalse(AdTextMatcher.matches(null))
    }
}
