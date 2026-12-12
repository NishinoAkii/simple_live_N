package com.xycz.simple_live

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * 从外部打开直播间（通道 simple_live/open_link，Dart 端是 lib/services/open_link_service.dart）。
 * 原生 -> Dart：open(text)；Dart -> 原生：ready，返回 Dart 就绪前收到的文字并开始直接转交。
 * 链接和分享先到 [OpenLinkActivity]，再交给已有的 [MainActivity]
 */
object OpenLink {
    const val CHANNEL = "simple_live/open_link"
    const val ACTION_OPEN = "com.xycz.simple_live.OPEN_LINK"
    const val EXTRA_TEXT = "text"
    private const val MAX_LENGTH = 8192

    private var channel: MethodChannel? = null
    private var ready = false
    private val pending = mutableListOf<String>()

    fun attach(messenger: BinaryMessenger) {
        ready = false
        val methodChannel = MethodChannel(messenger, CHANNEL)
        methodChannel.setMethodCallHandler { call, result ->
            if (call.method != "ready") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            ready = true
            result.success(pending.toList())
            pending.clear()
        }
        channel = methodChannel
    }

    fun detach() {
        channel?.setMethodCallHandler(null)
        channel = null
        ready = false
    }

    /** 收到的链接交给 Dart，Dart 还没准备好时先存着 */
    fun receive(intent: Intent?) {
        val text = textOf(intent) ?: return
        val methodChannel = channel
        if (methodChannel != null && ready) {
            methodChannel.invokeMethod("open", text)
        } else {
            pending.add(text)
            while (pending.size > 3) {
                pending.removeAt(0)
            }
        }
    }

    /** 本 App 的链接、分享的文字、[OpenLinkActivity] 转来的文字；从最近任务重新打开的不算 */
    fun textOf(intent: Intent?): String? {
        if (intent == null || (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0) {
            return null
        }
        val text = when (intent.action) {
            Intent.ACTION_VIEW -> intent.dataString
            Intent.ACTION_SEND -> intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
                ?: intent.getStringExtra(Intent.EXTRA_SUBJECT)
            ACTION_OPEN -> intent.getStringExtra(EXTRA_TEXT)
            else -> null
        }?.trim()
        if (text.isNullOrEmpty()) {
            return null
        }
        return if (text.length > MAX_LENGTH) text.substring(0, MAX_LENGTH) else text
    }
}

/**
 * 接本 App 的链接和“分享”的文字，转给 [MainActivity] 后关闭。
 * 分享时系统把它放在分享方的任务里；这里用 NEW_TASK、CLEAR_TOP、SINGLE_TOP 回到 App 自己的任务，
 * 已经开着时由已有的 MainActivity 在 onNewIntent 收下，不会再开一个（两个 Flutter 引擎同时读写数据不安全）
 */
class OpenLinkActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val text = OpenLink.textOf(intent)
        if (text != null) {
            val open = Intent(this, MainActivity::class.java)
                .setAction(OpenLink.ACTION_OPEN)
                .putExtra(OpenLink.EXTRA_TEXT, text)
                .addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or
                        Intent.FLAG_ACTIVITY_SINGLE_TOP,
                )
            startActivity(open)
        }
        finish()
    }
}
