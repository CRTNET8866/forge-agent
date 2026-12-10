package com.forgeagent.forge

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.ParcelFileDescriptor
import android.util.Log
import moe.shizuku.server.IRemoteProcess
import moe.shizuku.server.IShizukuService
import rikka.shizuku.Shizuku
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.lang.reflect.InvocationTargetException
import java.util.concurrent.TimeUnit

/**
 * Shell 执行器：三种身份
 *   app     —— 应用自身 UID（默认，受分区存储约束）
 *   shizuku —— Shizuku 提供的 shell(uid 2000) 身份，等同 adb shell
 *   su      —— root
 *
 * 设计原则：**能降级、不静默**。Shizuku / su 起不来时回落到 app 身份继续把命令跑完，
 * 但失败原因写进 stderr，模型和用户都能看见到底哪一步不通。
 */
object ShellExec {

    private const val TAG = "ForgeAgent"
    private const val SHIZUKU_ENV_PATH = "PATH=/sbin:/system/sbin:/system/bin:/system/xbin"

    /** shell(uid 2000) 稳定可读写的目录；app 私有目录对它不可访问。 */
    private const val SHELL_SAFE_DIR = "/data/local/tmp"

    data class Result(
        val stdout: String,
        val stderr: String,
        val exitCode: Int,
        val runner: String,
        val truncated: Boolean,
        val durationMs: Long,
    )

    /**
     * `Shizuku.newProcess` 在 api 13.1.5 里是 **private**，release 构建过 R8 时会被当成
     * 未使用私有方法直接删掉（mapping.txt 里查不到、反射必然找不到）。
     * 所以不走反射，改走公开链路：`Shizuku.getBinder()` → `IShizukuService.Stub.asInterface`
     * → `newProcess(...)`，这正是 Shizuku 自己在 onBinderReceived 里做的事。
     */
    private fun remoteProcess(cmd: Array<String>, env: Array<String>, dir: String): Process {
        val binder = Shizuku.getBinder()
            ?: throw IllegalStateException("Shizuku.getBinder() 返回 null")
        val service = IShizukuService.Stub.asInterface(binder)
            ?: throw IllegalStateException("IShizukuService 绑定失败")
        return AidlProcess(service.newProcess(cmd, env, dir))
    }

    /** 用 AIDL 拿到的 IRemoteProcess 包一层，语义对齐 java.lang.Process。 */
    private class AidlProcess(private val remote: IRemoteProcess) : Process() {
        private var stdin: OutputStream? = null
        private var stdout: InputStream? = null
        private var stderr: InputStream? = null

        @Synchronized
        override fun getOutputStream(): OutputStream =
            stdin ?: ParcelFileDescriptor.AutoCloseOutputStream(remote.outputStream).also { stdin = it }

        @Synchronized
        override fun getInputStream(): InputStream =
            stdout ?: ParcelFileDescriptor.AutoCloseInputStream(remote.inputStream).also { stdout = it }

        @Synchronized
        override fun getErrorStream(): InputStream =
            stderr ?: ParcelFileDescriptor.AutoCloseInputStream(remote.errorStream).also { stderr = it }

        override fun waitFor(): Int = try {
            remote.waitFor()
        } catch (e: Exception) {
            throw RuntimeException(e)
        }

        override fun waitFor(timeout: Long, unit: TimeUnit): Boolean = try {
            remote.waitForTimeout(unit.toMillis(timeout), unit.toString())
        } catch (_: Exception) {
            false
        }

        override fun exitValue(): Int = try {
            remote.exitValue()
        } catch (e: Exception) {
            throw RuntimeException(e)
        }

        override fun destroy() {
            runCatching { remote.destroy() }
        }
    }

    /** 把绑定层异常还原成人能读的一句话（含异常类名）。 */
    private fun describe(error: Throwable): String {
        val root = if (error is InvocationTargetException) (error.targetException ?: error) else error
        val message = root.message?.take(300) ?: ""
        return if (message.isBlank()) root.javaClass.simpleName else "${root.javaClass.simpleName}: $message"
    }

    /** 以 Shizuku(shell) 身份启动一个进程。 */
    private fun startShizuku(command: String, workDir: String): Process {
        if (!Shizuku.pingBinder()) throw IllegalStateException("Shizuku 服务未运行（binder 未就绪）")
        if (Shizuku.isPreV11()) throw IllegalStateException("Shizuku 版本过低（需要 v11+）")
        val permission = Shizuku.checkSelfPermission()
        if (permission != PackageManager.PERMISSION_GRANTED) {
            throw IllegalStateException("尚未授权 Shizuku（checkSelfPermission=$permission）")
        }
        return remoteProcess(
            arrayOf("sh", "-c", command),
            arrayOf(SHIZUKU_ENV_PATH, "HOME=/", "TMPDIR=/data/local/tmp"),
            workDir,
        )
    }

    /** 以 root 身份启动。 */
    private fun startSu(command: String, workDir: String): Process =
        ProcessBuilder("su", "-c", "cd '$workDir' 2>/dev/null; $command")
            .redirectErrorStream(false)
            .start()

    /** 以应用自身身份启动。 */
    private fun startApp(command: String, workDir: String): Process =
        ProcessBuilder("/system/bin/sh", "-c", command)
            .directory(File(workDir))
            .redirectErrorStream(false)
            .start()

    private fun startProcess(command: String, workDir: String, runner: String): Process = when (runner) {
        "shizuku" -> startShizuku(command, workDir)
        "su" -> startSu(command, workDir)
        else -> startApp(command, workDir)
    }

    fun run(
        context: Context,
        command: String,
        cwd: String,
        timeoutMs: Long,
        runner: String,
        maxBytes: Int,
    ): Result {
        val start = System.currentTimeMillis()
        val dir = File(cwd)
        val workDir = if (dir.isDirectory) cwd else context.filesDir.absolutePath

        // 身份阶梯：选定的身份失败就往下退，但把原因留在 stderr 里。
        val ladder = when (runner) {
            "shizuku" -> listOf("shizuku", "su", "app")
            "su" -> listOf("su", "app")
            else -> listOf("app")
        }
        val notes = StringBuilder()
        var process: Process? = null
        var effectiveRunner = runner
        var hardError: String? = null

        for (candidate in ladder) {
            // app 私有目录（/data/user/0/<pkg>）对 shell(uid 2000) 没有 x 权限，
            // ProcessBuilder 在服务端 chdir 时会直接 EACCES（"Cannot run program sh ... error=13"），
            // 所以特权身份先从 shell 可访问的目录起，必要时退到 /data/local/tmp。
            val dirs = when {
                candidate == "app" -> listOf(workDir)
                workDir == SHELL_SAFE_DIR -> listOf(workDir)
                workDir.startsWith("/data/user/") || workDir.startsWith("/data/data/") ->
                    listOf(SHELL_SAFE_DIR)
                else -> listOf(workDir, SHELL_SAFE_DIR)
            }.distinct()

            for (attemptDir in dirs) {
                try {
                    process = startProcess(command, attemptDir, candidate)
                    effectiveRunner = candidate
                    if (attemptDir != workDir) {
                        notes.append("[forge] 工作目录 $workDir 对 $candidate 不可访问，本次改用 $attemptDir\n")
                    }
                    if (candidate != runner) {
                        notes.append("[forge] 执行身份 $runner 不可用，本次已降级为 $candidate\n")
                    }
                    break
                } catch (e: Throwable) {
                    val detail = describe(e)
                    Log.e(TAG, "shell start failed: runner=$candidate dir=$attemptDir cmd=${command.take(120)}", e)
                    if (candidate == runner && hardError == null) hardError = detail
                    notes.append("[forge] $candidate 启动失败（cwd=$attemptDir）：$detail\n")
                }
            }
            if (process != null) break
        }

        val proc = process
            ?: return Result(
                "",
                notes.toString() + "启动失败($runner)：${hardError ?: "未知错误"}",
                127,
                runner,
                false,
                System.currentTimeMillis() - start,
            )

        var truncated = false
        val outBuf = StringBuilder()
        val errBuf = StringBuilder(notes)
        var outTrunc = false
        var errTrunc = false

        val outThread = Thread {
            try {
                proc.inputStream.use { stream ->
                    val chunk = ByteArray(8192)
                    while (true) {
                        val n = stream.read(chunk)
                        if (n <= 0) break
                        if (outBuf.length >= maxBytes) {
                            outTrunc = true
                            continue
                        }
                        val room = maxBytes - outBuf.length
                        val take = if (n > room) room else n
                        outBuf.append(String(chunk, 0, take, Charsets.UTF_8))
                        if (take < n) outTrunc = true
                    }
                }
            } catch (_: Exception) {
            }
        }
        val errThread = Thread {
            try {
                proc.errorStream.use { stream ->
                    val chunk = ByteArray(8192)
                    while (true) {
                        val n = stream.read(chunk)
                        if (n <= 0) break
                        if (errBuf.length >= maxBytes / 2) {
                            errTrunc = true
                            continue
                        }
                        val room = maxBytes / 2 - errBuf.length
                        val take = if (n > room) room else n
                        errBuf.append(String(chunk, 0, take, Charsets.UTF_8))
                        if (take < n) errTrunc = true
                    }
                }
            } catch (_: Exception) {
            }
        }
        outThread.start()
        errThread.start()

        var finished = false
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                finished = proc.waitFor(if (timeoutMs <= 0) 60_000 else timeoutMs, TimeUnit.MILLISECONDS)
            } else {
                proc.waitFor()
                finished = true
            }
        } catch (e: InterruptedException) {
            finished = false
        }
        if (!finished) {
            try {
                proc.destroy()
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) proc.destroyForcibly()
            } catch (_: Exception) {
            }
            errBuf.append("\n[forge] 命令超时（${timeoutMs}ms），已强制终止")
            truncated = true
        }

        outThread.join(1500)
        errThread.join(1500)

        val code = try {
            if (finished) proc.exitValue() else -1
        } catch (e: Exception) {
            -1
        }
        return Result(
            outBuf.toString(),
            errBuf.toString(),
            code,
            effectiveRunner,
            truncated || outTrunc || errTrunc,
            System.currentTimeMillis() - start,
        )
    }

    /**
     * Shizuku 全链路自检：每一步单独记录，最后用 `id` 实测一次。
     * 只读、无副作用，结果给设置页的「Shizuku 自检」弹窗用。
     */
    fun diagnose(context: Context): Map<String, Any> {
        val out = linkedMapOf<String, Any>()
        fun safe(label: String, block: () -> Any?) {
            out[label] = try {
                block()?.toString() ?: "null"
            } catch (e: Throwable) {
                "抛异常 → ${describe(e)}"
            }
        }

        safe("服务已安装") {
            context.packageManager.getPackageInfo("moe.shizuku.privileged.api", 0).versionName
        }
        safe("binder 可达") { Shizuku.pingBinder() }
        safe("isPreV11") { runCatching { Shizuku.isPreV11() }.getOrElse { "不可用 → ${describe(it)}" } }
        safe("API 版本") { Shizuku.getVersion() }
        safe("服务端 UID") { Shizuku.getUid() }
        safe("授权状态") {
            val permission = Shizuku.checkSelfPermission()
            if (permission == PackageManager.PERMISSION_GRANTED) "已授权" else "未授权（$permission）"
        }
        safe("AIDL 直连") {
            val binder = Shizuku.getBinder()
            if (binder == null) {
                "getBinder() = null"
            } else {
                val service = IShizukuService.Stub.asInterface(binder)
                "binder=${binder.javaClass.simpleName} service=${service?.javaClass?.simpleName ?: "null"}"
            }
        }
        safe("实测 id") {
            val started = System.currentTimeMillis()
            val proc = startShizuku("id", SHELL_SAFE_DIR)
            val done = proc.waitFor(6, TimeUnit.SECONDS)
            if (!done) {
                // 卡住的进程要先杀掉，否则读流会一直阻塞
                runCatching { proc.destroyForcibly() }
                "超时（6s 内没有退出，已强杀）；用时=${System.currentTimeMillis() - started}ms"
            } else {
                val stdout = runCatching { proc.inputStream.bufferedReader().readText().trim() }
                    .getOrElse { "读取失败: ${it.javaClass.simpleName}" }
                val stderr = runCatching { proc.errorStream.bufferedReader().readText().trim() }
                    .getOrElse { "读取失败: ${it.javaClass.simpleName}" }
                "exit=${proc.exitValue()} out=${stdout.take(200)} err=${stderr.take(200)} 用时=${System.currentTimeMillis() - started}ms"
            }
        }
        safe("整链执行（shell 工具同路径）") {
            val r = run(context, "id; echo FORGE-OK", SHELL_SAFE_DIR, 8000, "shizuku", 8192)
            "runner=${r.runner} exit=${r.exitCode} out=${r.stdout.trim().replace("\n", " | ").take(160)} err=${r.stderr.trim().replace("\n", " | ").take(200)}"
        }
        safe("su 路径") {
            val found = listOf("/system/bin/su", "/system/xbin/su", "/sbin/su", "/su/bin/su")
                .filter { File(it).exists() }
            if (found.isEmpty()) "无" else found.joinToString(",")
        }
        safe("provider authority") {
            context.packageManager.resolveContentProvider("${context.packageName}.shizuku", 0)?.authority ?: "未注册"
        }
        return out
    }
}
