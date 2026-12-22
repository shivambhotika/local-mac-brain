package com.dowsemac.companion

import android.Manifest
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.pdf.PdfDocument
import android.graphics.pdf.PdfRenderer
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.os.Build
import android.os.ParcelFileDescriptor
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.MultiFormatReader
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.common.HybridBinarizer
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.util.UUID

@Composable
fun PairingCameraDialog(open: Boolean, close: () -> Unit) {
    val context = LocalContext.current
    var feedback by rememberSaveable { mutableStateOf("") }
    val capture = rememberLauncherForActivityResult(ActivityResultContracts.TakePicturePreview()) { bitmap ->
        if (bitmap == null) return@rememberLauncherForActivityResult
        val pixels = IntArray(bitmap.width * bitmap.height)
        bitmap.getPixels(pixels, 0, bitmap.width, 0, 0, bitmap.width, bitmap.height)
        val source = RGBLuminanceSource(bitmap.width, bitmap.height, pixels)
        val result = runCatching {
            MultiFormatReader().decode(BinaryBitmap(HybridBinarizer(source)),
                mapOf(DecodeHintType.POSSIBLE_FORMATS to listOf(BarcodeFormat.QR_CODE), DecodeHintType.TRY_HARDER to true))
        }.getOrNull()
        feedback = if (result == null) "No QR code was detected. Try holding the camera closer."
        else "Pairing was not completed. This build can open the sample library."
    }
    if (open) {
        AlertDialog(onDismissRequest = { feedback = ""; close() },
            title = { Text("Scan QR Code") },
            text = { Text(feedback.ifEmpty { "Point your camera at the QR code in Dowse → Settings → Phone." }) },
            confirmButton = { TextButton(onClick = {
                runCatching { capture.launch(null) }.onFailure {
                    Toast.makeText(context, "Camera unavailable. Enter a code instead.", Toast.LENGTH_SHORT).show()
                }
            }) { Text("Open camera") } },
            dismissButton = { TextButton(onClick = { feedback = ""; close() }) { Text("Cancel") } })
    }
}

@Composable
fun InboxScreen(activity: MainActivity, entries: List<Intake>, modifier: Modifier) {
    var noteOpen by rememberSaveable { mutableStateOf(false) }
    var voiceOpen by rememberSaveable { mutableStateOf(false) }
    var note by rememberSaveable { mutableStateOf("") }
    val photo = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        if (uri != null) {
            val mime = activity.contentResolver.getType(uri)
            val ext = android.webkit.MimeTypeMap.getSingleton().getExtensionFromMimeType(mime) ?: "img"
            activity.enqueueUri(uri, "Photo.$ext")
        }
    }
    val import = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) activity.enqueueUri(uri)
    }
    val scan = rememberLauncherForActivityResult(ActivityResultContracts.TakePicturePreview()) { bitmap ->
        if (bitmap != null) activity.addToQueue("Scanned document", "pdf") { file ->
            val document = PdfDocument()
            try {
                val page = document.startPage(PdfDocument.PageInfo.Builder(bitmap.width, bitmap.height, 1).create())
                page.canvas.drawBitmap(bitmap, 0f, 0f, null)
                document.finishPage(page)
                file.outputStream().use(document::writeTo)
            } finally {
                document.close()
            }
        }
    }
    Column(modifier.verticalScroll(rememberScrollState()).padding(horizontal = 18.dp).padding(bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(15.dp)) {
        Text("Items are saved on this device until a Mac is paired.", style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant)
        Text("Add to Inbox", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
        Surface(shape = RoundedCornerShape(16.dp), color = MaterialTheme.colorScheme.surfaceContainerLow) {
            Column {
                ActionRow("Scan Document / Receipt", "Use the camera", Icons.Default.AccountBox) {
                    runCatching { scan.launch(null) }.onFailure { activity.showNotice("Camera unavailable. You can choose a PDF from Files.") }
                }
                HorizontalDivider(Modifier.padding(start = 52.dp))
                ActionRow("Send Photo", "Choose from the photo picker", Icons.Default.Favorite) {
                    photo.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
                }
                HorizontalDivider(Modifier.padding(start = 52.dp))
                ActionRow("Paste Link / Note", "Add text to the queue", Icons.Default.Edit) { note = ""; noteOpen = true }
                HorizontalDivider(Modifier.padding(start = 52.dp))
                ActionRow("Voice Memo", "Record on this device", Icons.Default.PlayArrow) { voiceOpen = true }
                HorizontalDivider(Modifier.padding(start = 52.dp))
                ActionRow("Choose from Files", null, Icons.Default.List) {
                    import.launch(arrayOf("image/*", "application/pdf", "audio/*", "text/plain"))
                }
            }
        }
        Text("Sync queue", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
        if (entries.isEmpty()) {
            EmptyMessage("Nothing waiting to send", "Add a file here or use Share → Dowse in another app.")
        } else Surface(shape = RoundedCornerShape(16.dp), color = MaterialTheme.colorScheme.surfaceContainerLow) {
            Column {
                entries.forEach { entry ->
                    ListItem(
                        headlineContent = { Text(entry.title) },
                        supportingContent = { Text("Queued until connected") },
                        leadingContent = { Icon(Icons.Default.Info, null, tint = MaterialTheme.colorScheme.primary) }
                    )
                }
            }
        }
    }
    if (noteOpen) {
        AlertDialog(onDismissRequest = { noteOpen = false },
            title = { Text("Link or note") },
            text = {
                OutlinedTextField(note, { note = it }, modifier = Modifier.fillMaxWidth(),
                    label = { Text("Paste a link or write a note") }, minLines = 3, maxLines = 7)
            },
            confirmButton = {
                TextButton(enabled = note.isNotBlank(), onClick = {
                    val text = note.trim()
                    activity.addToQueue(text.lineSequence().first().take(65), "txt") { it.writeText(text) }
                    noteOpen = false
                }) { Text("Add to queue") }
            },
            dismissButton = { TextButton(onClick = { noteOpen = false }) { Text("Cancel") } })
    }
    if (voiceOpen) VoiceMemoDialog(activity) { voiceOpen = false }
}

@Composable
private fun ActionRow(title: String, subtitle: String?, icon: androidx.compose.ui.graphics.vector.ImageVector, action: () -> Unit) {
    Surface(onClick = action, color = MaterialTheme.colorScheme.surfaceContainerLow) {
        ListItem(headlineContent = { Text(title) },
            supportingContent = subtitle?.let { { Text(it) } },
            leadingContent = { Icon(icon, null, tint = MaterialTheme.colorScheme.primary) },
            colors = ListItemDefaults.colors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow))
    }
}

@Composable
private fun VoiceMemoDialog(activity: MainActivity, close: () -> Unit) {
    var recording by remember { mutableStateOf<MediaRecorder?>(null) }
    var filename by remember { mutableStateOf<File?>(null) }
    var error by rememberSaveable { mutableStateOf("") }
    DisposableEffect(Unit) {
        onDispose {
            recording?.let { recorder -> runCatching { recorder.stop() }; recorder.release() }
            filename?.delete()
        }
    }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { allowed ->
        if (!allowed) {
            error = "Enable microphone access to record a memo."
            return@rememberLauncherForActivityResult
        }
        val file = File(activity.cacheDir, "memo-" + UUID.randomUUID() + ".m4a")
        @Suppress("DEPRECATION")
        val recorder = if (Build.VERSION.SDK_INT >= 31) MediaRecorder(activity) else MediaRecorder()
        runCatching {
            recorder.setAudioSource(MediaRecorder.AudioSource.MIC)
            recorder.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            recorder.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            recorder.setOutputFile(file.absolutePath)
            recorder.prepare()
            recorder.start()
            recording = recorder
            filename = file
        }.onFailure {
            recorder.release()
            file.delete()
            error = "Recording couldn’t start."
        }
    }
    AlertDialog(onDismissRequest = close,
        title = { Text(if (recording == null) "Voice Memo" else "Recording…") },
        text = { Text(error.ifEmpty { "Your recording is saved locally in the Inbox queue." }) },
        confirmButton = {
            TextButton(onClick = {
                val recorder = recording
                if (recorder == null) permission.launch(Manifest.permission.RECORD_AUDIO)
                else {
                    val stopped = runCatching { recorder.stop() }.isSuccess
                    recorder.release()
                    recording = null
                    val file = filename
                    if (stopped && file != null) activity.addToQueue("Voice memo", "m4a") { file.copyTo(it) }
                    else activity.showNotice("The recording was too short to save.")
                    close()
                }
            }) { Text(if (recording == null) "Start recording" else "Stop and queue") }
        },
        dismissButton = { TextButton(onClick = close) { Text("Cancel") } })
}

@Composable
fun SettingsScreen(offline: Boolean, cache: Boolean, modifier: Modifier, changeOffline: (Boolean) -> Unit,
                   changeCache: (Boolean) -> Unit, leave: () -> Unit) {
    var confirm by rememberSaveable { mutableStateOf(false) }
    Column(modifier.verticalScroll(rememberScrollState()).padding(horizontal = 18.dp).padding(bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text("Connection", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
        Surface(shape = RoundedCornerShape(16.dp), color = MaterialTheme.colorScheme.surfaceContainerLow) {
            Column {
                SettingRow("MacBook Pro", if (offline) "Offline preview" else "Sample library", Icons.Default.AccountBox)
                HorizontalDivider(Modifier.padding(horizontal = 12.dp))
                SettingRow("Connection type", "Demo")
                SettingRow("Certificate fingerprint", "Unavailable")
                SettingSwitch("Preview offline state", offline, changeOffline)
            }
        }
        Text("Privacy & Trust", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
        Surface(shape = RoundedCornerShape(16.dp), color = MaterialTheme.colorScheme.surfaceContainerLow) {
            SettingRow("No network requests", "A paired Mac’s Network off setting will appear here when connected.", Icons.Default.Lock)
        }
        Text("Storage", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
        Surface(shape = RoundedCornerShape(16.dp), color = MaterialTheme.colorScheme.surfaceContainerLow) {
            SettingSwitch("Keep recent previews offline", cache, changeCache, "Preference preview. Sample files are on this device.")
        }
        TextButton(onClick = { confirm = true }) {
            Text("Leave sample library", color = MaterialTheme.colorScheme.error)
        }
    }
    if (confirm) AlertDialog(onDismissRequest = { confirm = false },
        title = { Text("Leave the sample library?") },
        text = { Text("Your queued items stay on this device.") },
        confirmButton = { TextButton(onClick = { leave() }) { Text("Leave") } },
        dismissButton = { TextButton(onClick = { confirm = false }) { Text("Cancel") } })
}

@Composable
private fun SettingRow(title: String, subtitle: String, icon: androidx.compose.ui.graphics.vector.ImageVector? = null) {
    ListItem(headlineContent = { Text(title) }, supportingContent = { Text(subtitle) },
        leadingContent = icon?.let { { Icon(it, null, tint = MaterialTheme.colorScheme.primary) } },
        colors = ListItemDefaults.colors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow))
}

@Composable
private fun SettingSwitch(title: String, checked: Boolean, change: (Boolean) -> Unit, subtitle: String? = null) {
    ListItem(headlineContent = { Text(title) }, supportingContent = subtitle?.let { { Text(it) } },
        trailingContent = { Switch(checked, change) },
        colors = ListItemDefaults.colors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow))
}

@Composable
fun PreviewScreen(file: IndexedFile, close: () -> Unit) {
    val context = LocalContext.current
    val clipboard = LocalClipboardManager.current
    val haptic = LocalHapticFeedback.current
    var menu by remember { mutableStateOf(false) }
    var confirm by remember { mutableStateOf(false) }
    var page by rememberSaveable(file.id) { mutableIntStateOf(file.page) }
    val assetPath by produceState<File?>(null, file.id) {
        value = withContext(Dispatchers.IO) {
            runCatching {
                val dir = File(context.cacheDir, "exports").apply { mkdirs() }
                File(dir, file.asset).also { out ->
                    context.assets.open(file.asset).use { input -> out.outputStream().use { input.copyTo(it) } }
                }
            }.getOrNull()
        }
    }
    val mime = when (file.kind) {
        "PDFs" -> "application/pdf"
        "Screenshots" -> "image/png"
        "Docs" -> "text/plain"
        else -> "audio/mp4"
    }
    val save = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument(mime)) { out ->
        val source = assetPath
        if (out != null && source != null) {
            val ok = runCatching {
                requireNotNull(context.contentResolver.openOutputStream(out)).use { output ->
                    source.inputStream().use { it.copyTo(output) }
                }
            }.isSuccess
            Toast.makeText(context, if (ok) "Copy saved" else "Couldn’t save a copy", Toast.LENGTH_SHORT).show()
        }
    }
    fun copy(value: String) {
        clipboard.setText(AnnotatedString(value))
        haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
        Toast.makeText(context, "Copied", Toast.LENGTH_SHORT).show()
    }
    Scaffold(topBar = {
        DowseBar(file.title, back = close) {
            IconButton(onClick = { menu = true }) { Icon(Icons.Default.MoreVert, "File actions") }
            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                DropdownMenuItem(text = { Text("Copy Snippet") }, onClick = { menu = false; copy(file.snippet) })
                DropdownMenuItem(text = { Text("Copy Extracted Text") }, onClick = {
                    menu = false
                    copy(if (file.kind == "Docs") assetPath?.readText() ?: file.snippet else file.snippet)
                })
                DropdownMenuItem(text = { Text("Save Copy to Files") }, enabled = assetPath != null, onClick = {
                    menu = false
                    save.launch(file.title)
                })
                DropdownMenuItem(text = { Text("Share") }, enabled = assetPath != null, onClick = {
                    menu = false
                    assetPath?.let { source ->
                        val uri = FileProvider.getUriForFile(context, context.packageName + ".files", source)
                        val intent = Intent(Intent.ACTION_SEND).setType(mime).putExtra(Intent.EXTRA_STREAM, uri)
                            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        context.startActivity(Intent.createChooser(intent, "Share file"))
                    }
                })
                DropdownMenuItem(text = { Text("Move or Trash") }, onClick = { menu = false; confirm = true })
            }
        }
    }) { padding ->
        Column(Modifier.padding(padding).fillMaxSize()) {
            Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                val local = assetPath
                if (local == null) {
                    Text("Preparing preview…", color = MaterialTheme.colorScheme.onSurfaceVariant)
                } else when (file.kind) {
                    "PDFs", "Screenshots" -> ImagePreview(local, file.kind == "PDFs", page)
                    "Docs" -> SelectionContainer {
                        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(22.dp)) {
                            Text(local.readText(), style = MaterialTheme.typography.bodyLarge)
                        }
                    }
                    else -> AudioPreview(local)
                }
            }
            if (file.total > 1) {
                Row(Modifier.fillMaxWidth().padding(horizontal = 10.dp), horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically) {
                    TextButton(onClick = { page-- }, enabled = page > 1) { Text("Previous") }
                    Text("$page / " + file.total, fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.labelMedium)
                    TextButton(onClick = { page++ }, enabled = page < file.total) { Text("Next") }
                }
            }
            HorizontalDivider()
            Surface(color = MaterialTheme.colorScheme.surfaceContainerLow) {
                Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(7.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("Matched text", Modifier.weight(1f), style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant)
                        Location(file.locator)
                    }
                    SelectionContainer { Text(file.snippet, style = MaterialTheme.typography.bodyMedium) }
                }
            }
        }
    }
    if (confirm) AlertDialog(onDismissRequest = { confirm = false }, title = { Text("Confirm on your Mac") },
        text = { Text("To move or Trash a file, open Dowse on your Mac.") },
        confirmButton = { TextButton(onClick = { confirm = false }) { Text("OK") } })
}

@Composable
private fun ImagePreview(local: File, pdf: Boolean, page: Int) {
    val bitmap by produceState<Bitmap?>(null, local, page) {
        value = withContext(Dispatchers.IO) {
            runCatching {
                if (!pdf) BitmapFactory.decodeFile(local.absolutePath)
                else {
                    val fd = ParcelFileDescriptor.open(local, ParcelFileDescriptor.MODE_READ_ONLY)
                    PdfRenderer(fd).use { renderer ->
                        renderer.openPage(page - 1).use { current ->
                            Bitmap.createBitmap(current.width * 2, current.height * 2, Bitmap.Config.ARGB_8888).also { image ->
                                image.eraseColor(android.graphics.Color.WHITE)
                                current.render(image, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                            }
                        }
                    }
                }
            }.getOrNull()
        }
    }
    var scale by remember(page) { mutableFloatStateOf(1f) }
    var x by remember(page) { mutableFloatStateOf(0f) }
    var y by remember(page) { mutableFloatStateOf(0f) }
    bitmap?.let {
        Image(it.asImageBitmap(), if (pdf) "Document page $page" else "Screenshot",
            Modifier.fillMaxWidth().padding(14.dp).pointerInput(page) {
                detectTransformGestures { _, pan, zoom, _ ->
                    scale = (scale * zoom).coerceIn(1f, 3f)
                    x = if (scale == 1f) 0f else (x + pan.x).coerceIn(-size.width.toFloat(), size.width.toFloat())
                    y = if (scale == 1f) 0f else (y + pan.y).coerceIn(-size.height.toFloat(), size.height.toFloat())
                }
            }.graphicsLayer { scaleX = scale; scaleY = scale; translationX = x; translationY = y })
    } ?: EmptyMessage("Preparing preview", "Dowse is opening the requested page.")
}

@Composable
private fun AudioPreview(local: File) {
    val context = LocalContext.current
    val player = remember(local) { MediaPlayer.create(context, android.net.Uri.fromFile(local)) }
    var playing by remember { mutableStateOf(false) }
    var position by remember { mutableFloatStateOf(3000f) }
    DisposableEffect(player) {
        player?.seekTo(3000)
        player?.setOnCompletionListener { playing = false; position = player.duration.toFloat() }
        onDispose { player?.release() }
    }
    LaunchedEffect(playing) {
        while (playing && player != null) {
            position = player.currentPosition.toFloat()
            kotlinx.coroutines.delay(200)
        }
    }
    Column(Modifier.fillMaxWidth().padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Icon(Icons.Default.PlayArrow, null, Modifier.size(42.dp), tint = MaterialTheme.colorScheme.primary)
        Text("Audio recording", style = MaterialTheme.typography.titleMedium, textAlign = TextAlign.Center)
        if (player != null) {
            Slider(position.coerceIn(0f, player.duration.toFloat()), {
                position = it
                player.seekTo(it.toInt())
            }, valueRange = 0f..player.duration.toFloat())
            Button(onClick = {
                if (playing) player.pause()
                else {
                    if (position >= player.duration) player.seekTo(3000)
                    player.start()
                }
                playing = !playing
            }) { Text(if (playing) "Pause" else "Play") }
        }
    }
}
