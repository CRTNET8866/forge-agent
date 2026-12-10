package com.forgeagent.forge

import android.Manifest
import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.PowerManager
import android.provider.DocumentsContract
import android.provider.Settings
import android.widget.Toast
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import rikka.shizuku.Shizuku
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.util.concurrent.Executors

/**
 * 原生桥：文件系统 / Shell / Shizuku / 存储权限 / 唤醒锁 / 分享
 *
 * 设计原则：所有耗时操作丢到线程池，结果回到主线程再回给 Flutter。
 */
class NativeBridge(private val activity: Activity, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler {

    private val channel = MethodChannel(messenger, "com.forgeagent/forge")
    private val pool = Executors.newCachedThreadPool()
    private var pendingPick: MethodChannel.Result? = null
    private var pendingShizuku: MethodChannel.Result? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var lastPickedUri: String = ""

    private val shizukuListener = Shizuku.OnRequestPermissionResultListener { requestCode, grantResult ->
        if (requestCode == REQ_SHIZUKU) {
            val r = pendingShizuku
            pendingShizuku = null
            r?.let { result ->
                ui { result.success(grantResult == PackageManager.PERMISSION_GRANTED) }
            }
        }
    }

    init {
        channel.setMethodCallHandler(this)
        try {
            Shizuku.addRequestPermissionResultListener(shizukuListener)
        } catch (_: Throwable) {
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        try {
            Shizuku.removeRequestPermissionResultListener(shizukuListener)
        } catch (_: Throwable) {
        }
        if (wakeLock?.isHeld == true) wakeLock?.release()
        pool.shutdown()
    }

    private fun ui(block: () -> Unit) = activity.runOnUiThread(block)

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "deviceInfo" -> result.success(deviceInfo())
            "filesDir" -> result.success(activity.filesDir.absolutePath)
            "pickDirectory" -> pickDirectory(result)
            "hasAllFilesAccess" -> result.success(hasAllFilesAccess())
            "requestAllFilesAccess" -> {
                requestAllFilesAccess()
                result.success(null)
            }
            "shizukuState" -> result.success(shizukuState())
            "shizukuDiagnose" -> {
                // 自检要真的起一次进程，别占主线程
                pool.execute {
                    val report = try {
                        ShellExec.diagnose(activity)
                    } catch (e: Throwable) {
                        mapOf("致命错误" to "${e.javaClass.simpleName}: ${e.message}")
                    }
                    ui { result.success(report) }
                }
            }
            "requestShizuku" -> requestShizuku(result)
            "hasRoot" -> result.success(hasRoot())
            "probeRunners" -> result.success(probeRunners())
            "exec" -> {
                val command = call.argument<String>("command") ?: ""
                val cwd = call.argument<String>("cwd") ?: activity.filesDir.absolutePath
                val timeout = (call.argument<Number>("timeoutMs")?.toLong()) ?: 60_000L
                val runner = call.argument<String>("runner") ?: "app"
                val maxBytes = (call.argument<Number>("maxOutputBytes")?.toInt()) ?: 65536
                pool.execute {
                    val r = ShellExec.run(activity, command, cwd, timeout, runner, maxBytes)
                    ui {
                        result.success(
                            mapOf(
                                "stdout" to r.stdout,
                                "stderr" to r.stderr,
                                "exitCode" to r.exitCode,
                                "runner" to r.runner,
                                "truncated" to r.truncated,
                                "durationMs" to r.durationMs,
                            )
                        )
                    }
                }
            }
            "readFile" -> {
                val path = call.argument<String>("path") ?: ""
                val maxBytes = (call.argument<Number>("maxBytes")?.toInt()) ?: 524288
                pool.execute {
                    val out = readFile(path, maxBytes)
                    ui { result.success(out) }
                }
            }
            "writeFile" -> {
                val path = call.argument<String>("path") ?: ""
                val content = call.argument<String>("content") ?: ""
                val append = call.argument<Boolean>("append") == true
                pool.execute {
                    val n = try {
                        writeFile(path, content, append)
                    } catch (e: Exception) {
                        -1
                    }
                    ui { result.success(n) }
                }
            }
            "listDir" -> {
                val path = call.argument<String>("path") ?: ""
                pool.execute {
                    val out = listDir(path)
                    ui { result.success(out) }
                }
            }
            "stat" -> {
                val path = call.argument<String>("path") ?: ""
                pool.execute {
                    val f = File(path)
                    ui {
                        result.success(
                            mapOf(
                                "exists" to f.exists(),
                                "isDir" to f.isDirectory,
                                "size" to (if (f.isFile) f.length() else 0L),
                                "mtime" to (if (f.exists()) f.lastModified() else 0L),
                                "canRead" to f.canRead(),
                                "canWrite" to f.canWrite(),
                            )
                        )
                    }
                }
            }
            "deletePath" -> {
                val path = call.argument<String>("path") ?: ""
                val recursive = call.argument<Boolean>("recursive") == true
                pool.execute {
                    val f = File(path)
                    val ok = try {
                        if (f.isDirectory && recursive) f.deleteRecursively() else f.delete()
                    } catch (e: Exception) {
                        false
                    }
                    ui { result.success(ok) }
                }
            }
            "makeDir" -> {
                val path = call.argument<String>("path") ?: ""
                pool.execute {
                    val f = File(path)
                    ui { result.success(f.isDirectory || f.mkdirs()) }
                }
            }
            "wakelock" -> {
                val on = call.argument<Boolean>("on") == true
                if (on) acquireWakeLock() else releaseWakeLock()
                result.success(null)
            }
            "toast" -> {
                val text = call.argument<String>("text") ?: ""
                ui { Toast.makeText(activity, text, Toast.LENGTH_SHORT).show() }
                result.success(null)
            }
            "shareText" -> {
                val text = call.argument<String>("text") ?: ""
                val subject = call.argument<String>("subject") ?: ""
                val intent = Intent(Intent.ACTION_SEND).apply {
                    type = "text/plain"
                    putExtra(Intent.EXTRA_TEXT, text)
                    if (subject.isNotEmpty()) putExtra(Intent.EXTRA_SUBJECT, subject)
                }
                ui {
                    activity.startActivity(Intent.createChooser(intent, "分享").apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    })
                }
                result.success(null)
            }
            "openUrl" -> {
                val url = call.argument<String>("url") ?: ""
                try {
                    ui {
                        activity.startActivity(
                            Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        )
                    }
                    result.success(true)
                } catch (e: Exception) {
                    result.success(false)
                }
            }
            "storageInfo" -> {
                pool.execute {
                    val out = storageInfo()
                    ui { result.success(out) }
                }
            }
            "copyToClipboard" -> {
                val text = call.argument<String>("text") ?: ""
                ui {
                    val cm = activity.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                    cm.setPrimaryClip(ClipData.newPlainText("forge", text))
                }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    // ------------------------------------------------------------------ 目录选择
    private fun pickDirectory(result: MethodChannel.Result) {
        pendingPick = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PREFIX_URI_PERMISSION
            )
        }
        try {
            activity.startActivityForResult(intent, REQ_PICK)
        } catch (e: Exception) {
            pendingPick = null
            result.error("PICK_FAILED", e.message, null)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQ_PICK) return false
        val r = pendingPick
        pendingPick = null
        if (r == null) return true
        if (resultCode != Activity.RESULT_OK || data?.data == null) {
            r.success(null)
            return true
        }
        val uri = data.data!!
        try {
            activity.contentResolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            )
        } catch (_: Exception) {
        }
        lastPickedUri = uri.toString()
        val path = treeUriToPath(uri) ?: ""
        val label = if (path.isNotEmpty()) path.substringAfterLast('/') else uri.lastPathSegment ?: ""
        r.success(mapOf("uri" to uri.toString(), "path" to path, "label" to label))
        return true
    }

    /** 把 SAF 的 tree uri 映射成真实路径（仅外部存储 provider 可映射） */
    private fun treeUriToPath(uri: Uri): String? {
        if (uri.scheme == "file") return uri.path
        val docId = try {
            DocumentsContract.getTreeDocumentId(uri)
        } catch (e: Exception) {
            return null
        }
        val parts = docId.split(":", limit = 2)
        val type = parts[0]
        val rel = if (parts.size > 1) parts[1] else ""
        val base = when {
            type.equals("primary", true) -> Environment.getExternalStorageDirectory().absolutePath
            type.equals("home", true) -> "${Environment.getExternalStorageDirectory().absolutePath}/Documents"
            Regex("[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}").matches(type) -> "/storage/$type"
            else -> return null
        }
        return if (rel.isEmpty()) base else "$base/$rel"
    }

    // ------------------------------------------------------------------ 权限
    private fun hasAllFilesAccess(): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) Environment.isExternalStorageManager() else true

    private fun requestAllFilesAccess() {
        ui {
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    val intent = Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION)
                        .setData(Uri.parse("package:${activity.packageName}"))
                    activity.startActivity(intent)
                } else {
                    activity.requestPermissions(
                        arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE, Manifest.permission.WRITE_EXTERNAL_STORAGE),
                        REQ_STORAGE
                    )
                }
            } catch (e: Exception) {
                try {
                    activity.startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun isPackageInstalled(pkg: String): Boolean = try {
        activity.packageManager.getPackageInfo(pkg, 0)
        true
    } catch (e: Exception) {
        false
    }

    private fun shizukuState(): Map<String, Any> {
        val installed = isPackageInstalled("moe.shizuku.privileged.api")
        var running = false
        var granted = false
        var version = ""
        try {
            running = Shizuku.pingBinder()
            if (running) {
                granted = Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED
                version = try {
                    Shizuku.getVersion().toString()
                } catch (_: Throwable) {
                    ""
                }
            }
        } catch (_: Throwable) {
        }
        val uid = try {
            Shizuku::class.java.getMethod("getUid").invoke(null) as Int
        } catch (_: Throwable) {
            -1
        }
        return mapOf(
            "installed" to (installed || running),
            "running" to running,
            "granted" to granted,
            "uid" to uid,
            "version" to version,
        )
    }

    private fun requestShizuku(result: MethodChannel.Result) {
        val running = try {
            Shizuku.pingBinder()
        } catch (e: Throwable) {
            false
        }
        if (!running) {
            result.success(false)
            return
        }
        if (Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED) {
            result.success(true)
            return
        }
        pendingShizuku = result
        ui {
            try {
                Shizuku.requestPermission(REQ_SHIZUKU)
            } catch (e: Throwable) {
                pendingShizuku = null
                result.success(false)
            }
        }
    }

    private fun hasRoot(): Boolean {
        for (p in arrayOf("/system/bin/su", "/system/xbin/su", "/sbin/su", "/su/bin/su")) {
            if (File(p).exists()) return true
        }
        return false
    }

    private fun probeRunners(): List<String> {
        val out = mutableListOf("app")
        try {
            if (Shizuku.pingBinder() && Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED) {
                out.add("shizuku")
            }
        } catch (_: Throwable) {
        }
        if (hasRoot()) out.add("su")
        return out
    }

    // ------------------------------------------------------------------ 文件
    private fun readFile(path: String, maxBytes: Int): Map<String, Any> {
        val f = File(path)
        if (!f.exists() || !f.isFile) {
            return mapOf("exists" to false, "content" to "", "bytes" to 0L, "truncated" to false)
        }
        return try {
            FileInputStream(f).use { input ->
                val size = f.length()
                val toRead = if (size > maxBytes) maxBytes else size.toInt()
                val buf = ByteArray(toRead)
                var read = 0
                while (read < toRead) {
                    val n = input.read(buf, read, toRead - read)
                    if (n <= 0) break
                    read += n
                }
                val content = String(buf, 0, read, Charsets.UTF_8)
                mapOf(
                    "exists" to true,
                    "content" to content,
                    "bytes" to size,
                    "truncated" to (size > maxBytes),
                )
            }
        } catch (e: Exception) {
            mapOf("exists" to false, "content" to "读取失败：${e.message}", "bytes" to 0L, "truncated" to false)
        }
    }

    private fun writeFile(path: String, content: String, append: Boolean): Int {
        val f = File(path)
        f.parentFile?.let { if (!it.exists()) it.mkdirs() }
        FileOutputStream(f, append).use { out ->
            val bytes = content.toByteArray(Charsets.UTF_8)
            out.write(bytes)
            out.flush()
            return bytes.size
        }
    }

    private fun listDir(path: String): List<Map<String, Any>> {
        val dir = if (path.isEmpty()) File("/sdcard") else File(path)
        val list = dir.listFiles() ?: return emptyList()
        return list.map { f ->
            mapOf(
                "name" to f.name,
                "path" to f.absolutePath,
                "isDir" to f.isDirectory,
                "size" to (if (f.isFile) f.length() else 0L),
                "mtime" to f.lastModified(),
            )
        }
    }

    // ------------------------------------------------------------------ 其它
    private fun deviceInfo(): Map<String, Any> = mapOf(
        "model" to (Build.MODEL ?: "unknown"),
        "manufacturer" to (Build.MANUFACTURER ?: ""),
        "sdk" to Build.VERSION.SDK_INT,
        "release" to (Build.VERSION.RELEASE ?: "?"),
        "packageName" to activity.packageName,
        "appVersion" to try {
            activity.packageManager.getPackageInfo(activity.packageName, 0).versionName ?: "1.0.0"
        } catch (e: Exception) {
            "1.0.0"
        },
        "abi" to Build.SUPPORTED_ABIS.joinToString(","),
    )

    private fun storageInfo(): Map<String, Any> {
        val out = mutableMapOf<String, Any>()
        try {
            val stat = android.os.StatFs(Environment.getDataDirectory().path)
            out["internalFree"] = stat.availableBytes
            out["internalTotal"] = stat.totalBytes
        } catch (_: Exception) {
        }
        try {
            val stat = android.os.StatFs(Environment.getExternalStorageDirectory().path)
            out["externalFree"] = stat.availableBytes
            out["externalTotal"] = stat.totalBytes
        } catch (_: Exception) {
        }
        return out
    }

    private fun acquireWakeLock() {
        if (wakeLock?.isHeld == true) return
        val pm = activity.getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "forge:agent").apply {
            setReferenceCounted(false)
            acquire(30 * 60 * 1000L)
        }
    }

    private fun releaseWakeLock() {
        try {
            if (wakeLock?.isHeld == true) wakeLock?.release()
        } catch (_: Exception) {
        }
        wakeLock = null
    }

    companion object {
        const val REQ_PICK = 1001
        const val REQ_STORAGE = 1002
        const val REQ_SHIZUKU = 1003
    }
}
