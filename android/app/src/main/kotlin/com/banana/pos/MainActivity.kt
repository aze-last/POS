package com.banana.pos

import android.Manifest
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.os.Environment
import android.os.ParcelFileDescriptor
import android.print.PageRange
import android.print.PrintAttributes
import android.print.PrintDocumentAdapter
import android.print.PrintDocumentInfo
import android.print.PrintManager
import android.print.pdf.PrintedPdfDocument
import android.provider.MediaStore
import android.provider.Settings
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream

class MainActivity : FlutterActivity() {
    private val CHANNEL = "com.banana.pos/app_installer"
    private val RECEIPT_CHANNEL = "com.banana.pos/receipt_export"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "canRequestPackageInstalls" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        result.success(packageManager.canRequestPackageInstalls())
                    } else {
                        result.success(true)
                    }
                }
                "openInstallPermissionSettings" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        val intent = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES).apply {
                            data = Uri.parse("package:$packageName")
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    } else {
                        result.success(true)
                    }
                }
                "installApk" -> {
                    val filePath = call.argument<String>("filePath")
                    if (filePath == null) {
                        result.error("INVALID_PATH", "File path cannot be null", null)
                        return@setMethodCallHandler
                    }
                    val file = File(filePath)
                    if (!file.exists()) {
                        result.error("FILE_NOT_FOUND", "File does not exist: $filePath", null)
                        return@setMethodCallHandler
                    }

                    try {
                        val contentUri = FileProvider.getUriForFile(
                            this,
                            "$packageName.fileprovider",
                            file
                        )
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(contentUri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }

                        // Explicitly grant read URI permission to all potential package installers
                        val resInfoList = packageManager.queryIntentActivities(
                            intent,
                            android.content.pm.PackageManager.MATCH_DEFAULT_ONLY
                        )
                        for (resolveInfo in resInfoList) {
                            val pkg = resolveInfo.activityInfo.packageName
                            grantUriPermission(pkg, contentUri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }

                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("INSTALL_FAILED", e.localizedMessage, null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, RECEIPT_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "saveReceiptPhoto" -> {
                    val pngBytes = call.argument<ByteArray>("pngBytes")
                    val rawFileName = call.argument<String>("fileName") ?: "banana_pos_receipt.png"
                    if (pngBytes == null || pngBytes.isEmpty()) {
                        result.error("INVALID_BYTES", "Receipt image bytes cannot be empty", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val savedLocation = saveReceiptPngToDevice(pngBytes, rawFileName)
                        result.success(savedLocation)
                    } catch (e: Exception) {
                        result.error("SAVE_FAILED", e.localizedMessage ?: "Failed to save photo", null)
                    }
                }
                "printReceipt" -> {
                    val pngBytes = call.argument<ByteArray>("pngBytes")
                    val jobName = call.argument<String>("jobName") ?: "Banana POS Receipt"
                    if (pngBytes == null || pngBytes.isEmpty()) {
                        result.error("INVALID_BYTES", "Receipt image bytes cannot be empty", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val started = launchLivePrint(pngBytes, jobName)
                        result.success(started)
                    } catch (e: Exception) {
                        result.error("PRINT_FAILED", e.localizedMessage ?: "Failed to open print preview", null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun sanitizeReceiptFileName(rawName: String): String {
        val base = File(rawName).name.replace(Regex("[^A-Za-z0-9._-]"), "_")
        val nonEmpty = if (base.isBlank()) "banana_pos_receipt.png" else base
        return if (nonEmpty.endsWith(".png", ignoreCase = true)) nonEmpty else "$nonEmpty.png"
    }

    private fun saveReceiptPngToDevice(pngBytes: ByteArray, rawFileName: String): String {
        val fileName = sanitizeReceiptFileName(rawFileName)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Images.Media.DISPLAY_NAME, fileName)
                put(MediaStore.Images.Media.MIME_TYPE, "image/png")
                put(MediaStore.Images.Media.RELATIVE_PATH, "${Environment.DIRECTORY_PICTURES}/Banana POS")
                put(MediaStore.Images.Media.IS_PENDING, 1)
            }
            val resolver = contentResolver
            val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
                ?: throw IllegalStateException("Could not create MediaStore entry")

            try {
                resolver.openOutputStream(uri)?.use { out ->
                    out.write(pngBytes)
                    out.flush()
                } ?: throw IllegalStateException("Could not open output stream for receipt")

                values.clear()
                values.put(MediaStore.Images.Media.IS_PENDING, 0)
                resolver.update(uri, values, null, null)
                return "Pictures/Banana POS/$fileName"
            } catch (e: Exception) {
                resolver.delete(uri, null, null)
                throw e
            }
        } else {
            val hasLegacyWrite = ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.WRITE_EXTERNAL_STORAGE
            ) == PackageManager.PERMISSION_GRANTED
            @Suppress("DEPRECATION")
            val picturesRoot = if (hasLegacyWrite) {
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES)
            } else {
                getExternalFilesDir(Environment.DIRECTORY_PICTURES) ?: filesDir
            }
            val targetDir = File(picturesRoot, "Banana POS")
            if (!targetDir.exists()) {
                targetDir.mkdirs()
            }
            val outFile = File(targetDir, fileName)
            FileOutputStream(outFile).use { out ->
                out.write(pngBytes)
                out.flush()
            }
            MediaScannerConnection.scanFile(
                this,
                arrayOf(outFile.absolutePath),
                arrayOf("image/png"),
                null
            )
            return outFile.absolutePath
        }
    }

    private fun launchLivePrint(pngBytes: ByteArray, jobName: String): Boolean {
        val bitmap = BitmapFactory.decodeByteArray(pngBytes, 0, pngBytes.size)
            ?: throw IllegalArgumentException("Could not decode receipt PNG")

        val printManager = getSystemService(Context.PRINT_SERVICE) as? PrintManager
            ?: throw IllegalStateException("Print service unavailable on this device")

        val adapter = object : PrintDocumentAdapter() {
            private var attributes: PrintAttributes? = null

            override fun onLayout(
                oldAttributes: PrintAttributes?,
                newAttributes: PrintAttributes,
                cancellationSignal: CancellationSignal?,
                callback: LayoutResultCallback,
                extras: Bundle?
            ) {
                attributes = newAttributes
                if (cancellationSignal?.isCanceled == true) {
                    callback.onLayoutCancelled()
                    return
                }
                val info = PrintDocumentInfo.Builder(jobName)
                    .setContentType(PrintDocumentInfo.CONTENT_TYPE_PHOTO)
                    .setPageCount(1)
                    .build()
                callback.onLayoutFinished(info, true)
            }

            override fun onWrite(
                pages: Array<out PageRange>,
                destination: ParcelFileDescriptor,
                cancellationSignal: CancellationSignal?,
                callback: WriteResultCallback
            ) {
                val attrs = attributes ?: PrintAttributes.Builder().build()
                val pdfDoc = PrintedPdfDocument(this@MainActivity, attrs)
                try {
                    val page = pdfDoc.startPage(0)
                    if (cancellationSignal?.isCanceled == true) {
                        pdfDoc.close()
                        callback.onWriteCancelled()
                        return
                    }
                    val canvas = page.canvas
                    canvas.drawColor(Color.WHITE)

                    val margin = 16f
                    val availW = (canvas.width - margin * 2f).coerceAtLeast(1f)
                    val availH = (canvas.height - margin * 2f).coerceAtLeast(1f)
                    val scale = minOf(availW / bitmap.width.toFloat(), availH / bitmap.height.toFloat())
                    val drawW = bitmap.width.toFloat() * scale
                    val drawH = bitmap.height.toFloat() * scale
                    val left = (canvas.width - drawW) / 2f
                    val dest = RectF(left, margin, left + drawW, margin + drawH)
                    val paint = Paint(Paint.FILTER_BITMAP_FLAG)
                    canvas.drawBitmap(bitmap, null, dest, paint)

                    pdfDoc.finishPage(page)
                    FileOutputStream(destination.fileDescriptor).use { out ->
                        pdfDoc.writeTo(out)
                    }
                    callback.onWriteFinished(arrayOf(PageRange.ALL_PAGES))
                } catch (e: Exception) {
                    callback.onWriteFailed(e.localizedMessage)
                } finally {
                    pdfDoc.close()
                }
            }

            override fun onFinish() {
                if (!bitmap.isRecycled) {
                    bitmap.recycle()
                }
            }
        }

        printManager.print(jobName, adapter, PrintAttributes.Builder().build())
        return true
    }
}
